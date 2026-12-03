-- =====================================================================
-- Fase B.2.7.2A: RPC transacional dedicada `public.add_colo_passenger`
-- para inclusão segura de um único passageiro COLO em passagem existente.
--
-- Garantias:
-- 1. SECURITY DEFINER + SET search_path = '' + schemas explicitamente
--    qualificados + REVOKE ALL FROM PUBLIC, anon + GRANT EXECUTE apenas
--    para authenticated e service_role.
-- 2. Autorização canônica no backend via is_event_coordinator e
--    has_event_permission ('edit_passages' / 'manage_passages').
-- 3. Evento derivado exclusivamente da passagem (sem p_event_id separado).
-- 4. Aceita exclusivamente categoria COLO com validação completa de nome,
--    documento, data de nascimento, dias válidos deduplicados e vínculo
--    com responsável ativo, pagante, não-COLO, da mesma passagem e com
--    cobertura integral dos dias do COLO.
-- 5. Locks transacionais (passages FOR UPDATE, events FOR SHARE,
--    event_passengers/passenger_days do responsável FOR SHARE e
--    pg_advisory_xact_lock por identidade no evento) garantem atomicidade
--    e evitam corrida ou erro SQL bruto 23505.
-- 6. Identidade segura em public.people: nunca reutiliza pessoa apenas
--    por coincidência de normalized_name nem pessoa já vinculada ao evento.
-- 7. Nunca cria ou altera payments, rateios, comprovantes ou demais
--    passageiros da passagem; não expõe valores financeiros no retorno.
-- =====================================================================

CREATE OR REPLACE FUNCTION public.add_colo_passenger(
    p_passage_id UUID,
    p_name TEXT,
    p_document_type TEXT,
    p_document_number TEXT,
    p_birth_date DATE,
    p_responsible_passenger_id UUID,
    p_day_ids UUID[]
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_passage public.passages%ROWTYPE;
    v_event_id UUID;
    v_congregation_id UUID;
    v_event_start DATE;
    v_min_age INTEGER;
    v_event_status public.event_status;
    v_name TEXT;
    v_normalized_name TEXT;
    v_doc_type TEXT;
    v_doc_number TEXT;
    v_doc_number_norm TEXT;
    v_day_uuid UUID;
    v_unique_day_ids UUID[] := ARRAY[]::UUID[];
    v_resp_pax public.event_passengers%ROWTYPE;
    v_person_id UUID;
    v_event_pax_id UUID;
    v_is_paying BOOLEAN;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_passage_id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    -- Lock exclusivo na passagem serializa edições e inclusões concorrentes
    -- na mesma passagem.
    SELECT *
    INTO v_passage
    FROM public.passages
    WHERE id = p_passage_id
    FOR UPDATE;

    IF v_passage.id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    v_event_id := v_passage.event_id;

    -- Autorização canônica antes de qualquer validação de dados ou gravação.
    IF NOT public.is_event_coordinator(v_event_id)
       AND NOT public.has_event_permission(v_event_id, 'edit_passages')
       AND NOT public.has_event_permission(v_event_id, 'manage_passages') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF v_passage.status <> 'ACTIVE'::public.passage_status THEN
        RAISE EXCEPTION 'PASSAGE_NOT_ACTIVE';
    END IF;

    -- Lock compartilhado no evento garante start_date, minimum_paying_age e
    -- status estáveis durante toda a transação.
    SELECT e.congregation_id, e.start_date, e.minimum_paying_age, e.status
    INTO v_congregation_id, v_event_start, v_min_age, v_event_status
    FROM public.events e
    WHERE e.id = v_event_id
    FOR SHARE;

    IF v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    IF v_event_status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- Validação obrigatória dos campos de COLO.
    v_name := pg_catalog.btrim(COALESCE(p_name, ''));
    IF v_name = '' THEN
        RAISE EXCEPTION 'PASSENGER_NAME_REQUIRED';
    END IF;
    v_normalized_name := public.normalize_text(v_name);

    IF p_birth_date IS NULL THEN
        RAISE EXCEPTION 'COLO_REQUIRES_BIRTH_DATE';
    END IF;

    v_doc_type := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_document_type, '')));
    v_doc_number := pg_catalog.btrim(COALESCE(p_document_number, ''));
    IF v_doc_type = '' OR v_doc_number = '' THEN
        RAISE EXCEPTION 'COLO_REQUIRES_DOCUMENT';
    END IF;

    IF v_doc_type NOT IN ('RG', 'CPF', 'CERTIDAO', 'OTHER') THEN
        RAISE EXCEPTION 'INVALID_DOCUMENT_TYPE';
    END IF;

    v_doc_number_norm := pg_catalog.regexp_replace(
        pg_catalog.upper(v_doc_number),
        '[^A-Z0-9]',
        '',
        'g'
    );
    IF v_doc_number_norm = '' THEN
        RAISE EXCEPTION 'COLO_REQUIRES_DOCUMENT';
    END IF;

    -- Validação e deduplicação explícita dos dias do evento.
    IF p_day_ids IS NOT NULL THEN
        FOREACH v_day_uuid IN ARRAY p_day_ids LOOP
            IF v_day_uuid IS NULL THEN
                RAISE EXCEPTION 'DAY_DOES_NOT_BELONG_TO_EVENT';
            END IF;

            IF NOT EXISTS (
                SELECT 1
                FROM public.event_days ed
                WHERE ed.id = v_day_uuid
                  AND ed.event_id = v_event_id
            ) THEN
                RAISE EXCEPTION 'DAY_DOES_NOT_BELONG_TO_EVENT';
            END IF;

            IF NOT (v_day_uuid = ANY(v_unique_day_ids)) THEN
                v_unique_day_ids := pg_catalog.array_append(v_unique_day_ids, v_day_uuid);
            END IF;
        END LOOP;
    END IF;

    IF COALESCE(pg_catalog.array_length(v_unique_day_ids, 1), 0) = 0 THEN
        RAISE EXCEPTION 'PASSENGER_DAYS_REQUIRED';
    END IF;

    -- Validação e lock do responsável (impede desistência, troca de categoria
    -- ou remoção concorrente de dias do responsável durante a inclusão).
    IF p_responsible_passenger_id IS NULL THEN
        RAISE EXCEPTION 'COLO_REQUIRES_RESPONSIBLE';
    END IF;

    SELECT ep.*
    INTO v_resp_pax
    FROM public.event_passengers ep
    WHERE ep.id = p_responsible_passenger_id
    FOR SHARE;

    IF v_resp_pax.id IS NULL THEN
        RAISE EXCEPTION 'RESPONSIBLE_PASSENGER_NOT_FOUND';
    END IF;

    IF v_resp_pax.event_id <> v_event_id
       OR v_resp_pax.status <> 'ACTIVE'::public.passenger_status
       OR NOT EXISTS (
           SELECT 1
           FROM public.passage_passengers pp
           WHERE pp.passage_id = p_passage_id
             AND pp.event_passenger_id = v_resp_pax.id
       ) THEN
        RAISE EXCEPTION 'RESPONSIBLE_NOT_IN_SAME_PASSAGE';
    END IF;

    IF v_resp_pax.category = 'COLO'::public.passenger_category
       OR NOT public.is_paying_passenger(
           v_resp_pax.category,
           v_resp_pax.birth_date_snapshot,
           v_event_start,
           v_min_age
       ) THEN
        RAISE EXCEPTION 'RESPONSIBLE_MUST_BE_PAYING_NON_COLO';
    END IF;

    PERFORM 1
    FROM public.passenger_days rpd
    WHERE rpd.event_passenger_id = v_resp_pax.id
    FOR SHARE;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.unnest(v_unique_day_ids) AS req(day_id)
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.passenger_days rpd
            WHERE rpd.event_passenger_id = v_resp_pax.id
              AND rpd.event_day_id = req.day_id
        )
    ) THEN
        RAISE EXCEPTION 'RESPONSIBLE_MISSING_COLO_DAYS';
    END IF;

    -- Locks consultivos transacionais serializam inclusões concorrentes do
    -- mesmo documento ou mesma identidade (nome+nascimento) em passagens
    -- distintas do mesmo evento.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            v_event_id::TEXT || '|doc|' || v_doc_type || '|' || v_doc_number_norm,
            0
        )
    );
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            v_event_id::TEXT || '|name_birth|' || v_normalized_name || '|' || p_birth_date::TEXT,
            0
        )
    );

    -- Checagem explícita de duplicidade na mesma passagem (documento ou nome).
    IF EXISTS (
        SELECT 1
        FROM public.passage_passengers pp
        JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id
        WHERE pp.passage_id = p_passage_id
          AND ep.status <> 'CANCELLED'::public.passenger_status
          AND (
              (
                  pg_catalog.upper(pg_catalog.btrim(COALESCE(ep.document_type_snapshot, ''))) = v_doc_type
                  AND pg_catalog.regexp_replace(
                      pg_catalog.upper(pg_catalog.btrim(COALESCE(ep.document_number_snapshot, ''))),
                      '[^A-Z0-9]',
                      '',
                      'g'
                  ) = v_doc_number_norm
              )
              OR public.normalize_text(ep.full_name_snapshot) = v_normalized_name
          )
    ) THEN
        RAISE EXCEPTION 'PASSENGER_ALREADY_IN_PASSAGE';
    END IF;

    -- Checagem explícita de duplicidade no mesmo evento (em outra passagem):
    -- mesmo documento ou mesma combinação (nome normalizado + nascimento).
    IF EXISTS (
        SELECT 1
        FROM public.event_passengers ep
        WHERE ep.event_id = v_event_id
          AND ep.status <> 'CANCELLED'::public.passenger_status
          AND (
              (
                  pg_catalog.upper(pg_catalog.btrim(COALESCE(ep.document_type_snapshot, ''))) = v_doc_type
                  AND pg_catalog.regexp_replace(
                      pg_catalog.upper(pg_catalog.btrim(COALESCE(ep.document_number_snapshot, ''))),
                      '[^A-Z0-9]',
                      '',
                      'g'
                  ) = v_doc_number_norm
              )
              OR (
                  public.normalize_text(ep.full_name_snapshot) = v_normalized_name
                  AND ep.birth_date_snapshot = p_birth_date
              )
          )
    ) THEN
        RAISE EXCEPTION 'PASSENGER_ALREADY_IN_EVENT';
    END IF;

    -- Identidade segura em public.people:
    -- só reutiliza cadastro existente da congregação quando nome normalizado,
    -- tipo/número de documento e data de nascimento coincidem integralmente E
    -- essa pessoa ainda não possui vínculo em event_passengers neste evento.
    SELECT p.id
    INTO v_person_id
    FROM public.people p
    WHERE p.congregation_id = v_congregation_id
      AND p.normalized_name = v_normalized_name
      AND pg_catalog.upper(pg_catalog.btrim(COALESCE(p.document_type, ''))) = v_doc_type
      AND pg_catalog.regexp_replace(
          pg_catalog.upper(pg_catalog.btrim(COALESCE(p.document_number, ''))),
          '[^A-Z0-9]',
          '',
          'g'
      ) = v_doc_number_norm
      AND p.birth_date = p_birth_date
      AND NOT EXISTS (
          SELECT 1
          FROM public.event_passengers ep
          WHERE ep.event_id = v_event_id
            AND ep.person_id = p.id
      )
    ORDER BY p.created_at ASC
    LIMIT 1
    FOR SHARE;

    IF v_person_id IS NULL THEN
        INSERT INTO public.people (
            congregation_id,
            full_name,
            normalized_name,
            document_type,
            document_number,
            birth_date
        ) VALUES (
            v_congregation_id,
            v_name,
            v_normalized_name,
            v_doc_type,
            v_doc_number,
            p_birth_date
        ) RETURNING id INTO v_person_id;
    END IF;

    -- Condição de isenção/pagamento calculada exclusivamente no servidor.
    v_is_paying := public.is_paying_passenger(
        'COLO'::public.passenger_category,
        p_birth_date,
        v_event_start,
        v_min_age
    );

    BEGIN
        INSERT INTO public.event_passengers (
            event_id,
            person_id,
            full_name_snapshot,
            document_type_snapshot,
            document_number_snapshot,
            birth_date_snapshot,
            category,
            responsible_passenger_id,
            responsible_person_id,
            responsible_name_snapshot,
            status
        ) VALUES (
            v_event_id,
            v_person_id,
            v_name,
            v_doc_type,
            v_doc_number,
            p_birth_date,
            'COLO'::public.passenger_category,
            v_resp_pax.id,
            v_resp_pax.person_id,
            v_resp_pax.full_name_snapshot,
            'ACTIVE'::public.passenger_status
        ) RETURNING id INTO v_event_pax_id;
    EXCEPTION
        WHEN unique_violation THEN
            RAISE EXCEPTION 'PASSENGER_ALREADY_IN_EVENT';
    END;

    -- Inserção estrita dos dias já deduplicados (sem ON CONFLICT DO NOTHING).
    FOREACH v_day_uuid IN ARRAY v_unique_day_ids LOOP
        INSERT INTO public.passenger_days (
            event_passenger_id,
            event_day_id
        ) VALUES (
            v_event_pax_id,
            v_day_uuid
        );
    END LOOP;

    INSERT INTO public.passage_passengers (
        passage_id,
        event_passenger_id
    ) VALUES (
        p_passage_id,
        v_event_pax_id
    );

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        after_data,
        metadata
    ) VALUES (
        v_congregation_id,
        v_event_id,
        v_uid,
        'ADD_COLO_PASSENGER',
        'event_passengers',
        v_event_pax_id,
        pg_catalog.jsonb_build_object(
            'passage_id', p_passage_id,
            'event_passenger_id', v_event_pax_id,
            'person_id', v_person_id,
            'category', 'COLO',
            'responsible_passenger_id', v_resp_pax.id,
            'responsible_person_id', v_resp_pax.person_id,
            'is_paying_passenger', v_is_paying,
            'day_ids', pg_catalog.to_jsonb(v_unique_day_ids)
        ),
        pg_catalog.jsonb_build_object(
            'days_count', pg_catalog.array_length(v_unique_day_ids, 1)
        )
    );

    -- Retorno sem valores monetários para preservar privacidade financeira.
    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'passage_id', p_passage_id,
        'event_id', v_event_id,
        'event_passenger_id', v_event_pax_id,
        'responsible_passenger_id', v_resp_pax.id,
        'is_paying_passenger', v_is_paying,
        'day_ids', pg_catalog.to_jsonb(v_unique_day_ids)
    );
END;
$$;

COMMENT ON FUNCTION public.add_colo_passenger(
    UUID, TEXT, TEXT, TEXT, DATE, UUID, UUID[]
) IS
    'Fase B.2.7.2A: inclusão transacional dedicada de um único passageiro COLO '
    'em passagem existente, com autorização canônica, validação estrita de '
    'responsável/dias/isenção no servidor, identidade segura em people, '
    'prevenção explícita de duplicidade e preservação integral de pagamentos '
    'e demais passageiros.';

REVOKE ALL ON FUNCTION public.add_colo_passenger(
    UUID, TEXT, TEXT, TEXT, DATE, UUID, UUID[]
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.add_colo_passenger(
    UUID, TEXT, TEXT, TEXT, DATE, UUID, UUID[]
) TO authenticated, service_role;
