-- =====================================================================
-- Fase B.2.6.3: Proteção da integridade financeira na edição remota
-- (`public.update_passage_group`).
--
-- Alterações:
-- 1. Endurece public.update_passage_group para calcular o valor esperado
--    resultante em centavos inteiros (reutilizando public.is_paying_passenger
--    e eventos.daily_fare_cents, idêntico a public.passage_financial_summary)
--    e compará-lo ao total efetivamente recebido em public.payments antes de
--    qualquer alteração persistente.
-- 2. Rejeita integralmente a edição com `EXPECTED_AMOUNT_BELOW_RECEIVED`
--    (sem vazar valores monetários na mensagem de erro) se:
--        valor_esperado_apos_edicao < total_efetivamente_recebido
-- 3. Protege contra concorrência com bloqueios transacionais adequados
--    (`passages FOR UPDATE`, `events FOR SHARE`, `payments FOR SHARE`) e
--    contra inflação artificial por ID de passageiro duplicado no payload
--    (`DUPLICATE_PASSENGER_IN_PAYLOAD`).
-- 4. Preserva integralmente todas as proteções de COLO, exclusão implícita
--    e histórico operacional da Fase B.2.4.
-- =====================================================================

CREATE OR REPLACE FUNCTION public.update_passage_group(
    p_passage_id UUID,
    p_event_id UUID,
    p_buyer_name TEXT,
    p_payment_method public.payment_method,
    p_passengers JSONB
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_passage public.passages%ROWTYPE;
    v_congregation_id UUID;
    v_event_start DATE;
    v_min_age INTEGER;
    v_daily_fare_cents INTEGER;
    v_pax JSONB;
    v_birth DATE;
    v_category_text TEXT;
    v_category public.passenger_category;
    v_event_pax_id UUID;
    v_person_id UUID;
    v_day_id TEXT;
    v_day_uuid UUID;
    v_pax_day_uuids UUID[];
    v_expected_cents INTEGER := 0;
    v_received_cents INTEGER := 0;
    v_item_count INTEGER;
    v_idx INTEGER;
    v_payload_existing_ids UUID[] := ARRAY[]::UUID[];
    v_item_pax_ids UUID[] := ARRAY[]::UUID[];
    v_draft_to_pax_id JSONB := '{}'::JSONB;
    v_client_id TEXT;
    v_blocked_count INTEGER;
    v_removed_pax_id UUID;
    v_removed_person_id UUID;
    v_raw_resp TEXT;
    v_resp_pax_id UUID;
    v_resp_candidate_uuid UUID;
    v_resp_pax public.event_passengers%ROWTYPE;
    v_resp_name_input TEXT;
    v_colo_rec RECORD;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Lock exclusivo na passagem serializa edições concorrentes e bloqueia
    -- inserções concorrentes em public.payments (FK FOR KEY SHARE).
    SELECT * INTO v_passage
    FROM public.passages
    WHERE id = p_passage_id AND event_id = p_event_id
    FOR UPDATE;

    IF v_passage.id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id)
       AND NOT public.has_event_permission(p_event_id, 'edit_passages')
       AND NOT public.has_event_permission(p_event_id, 'manage_passages') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_passengers IS NULL OR pg_catalog.jsonb_array_length(p_passengers) = 0 THEN
        RAISE EXCEPTION 'PASSAGE_CANNOT_BE_EMPTY';
    END IF;

    -- Lock compartilhado no evento garante tarifa, data inicial e idade mínima estáveis.
    SELECT e.congregation_id, e.start_date, e.minimum_paying_age, e.daily_fare_cents
    INTO v_congregation_id, v_event_start, v_min_age, v_daily_fare_cents
    FROM public.events e
    WHERE e.id = p_event_id
    FOR SHARE;

    v_item_count := pg_catalog.jsonb_array_length(p_passengers);

    -- Pré-checagem 1: validar IDs existentes, rejeitar duplicidade no payload
    -- e bloquear qualquer exclusão implícita por omissão (B.2.4).
    FOR v_idx IN 1..v_item_count LOOP
        v_pax := p_passengers -> (v_idx - 1);
        v_event_pax_id := public.try_parse_uuid(v_pax->>'id');
        IF v_event_pax_id IS NOT NULL THEN
            IF NOT EXISTS (
                SELECT 1
                FROM public.passage_passengers pp
                JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id
                WHERE pp.passage_id = p_passage_id
                  AND ep.event_id = p_event_id
                  AND ep.id = v_event_pax_id
            ) THEN
                RAISE EXCEPTION 'PASSENGER_DOES_NOT_BELONG_TO_PASSAGE';
            END IF;

            IF v_event_pax_id = ANY(v_payload_existing_ids) THEN
                RAISE EXCEPTION 'DUPLICATE_PASSENGER_IN_PAYLOAD';
            END IF;

            v_payload_existing_ids := pg_catalog.array_append(v_payload_existing_ids, v_event_pax_id);
        END IF;
    END LOOP;

    FOR v_removed_pax_id, v_removed_person_id IN
        SELECT pp.event_passenger_id, ep.person_id
        FROM public.passage_passengers pp
        JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id
        WHERE pp.passage_id = p_passage_id
          AND NOT (pp.event_passenger_id = ANY(v_payload_existing_ids))
    LOOP
        -- 1. Responsável com COLO dependente
        IF EXISTS (
            SELECT 1
            FROM public.event_passengers c
            WHERE c.responsible_passenger_id = v_removed_pax_id
              AND c.status <> 'CANCELLED'::public.passenger_status
        ) THEN
            RAISE EXCEPTION 'CANNOT_REMOVE_COLO_RESPONSIBLE';
        END IF;

        -- 2. Passageiro designado como capitão ou ajudante de veículo do evento
        IF EXISTS (
            SELECT 1
            FROM public.vehicles v
            WHERE v.event_id = p_event_id
              AND (
                  v.operational_captain_person_id = v_removed_person_id
                  OR v.operational_helper_person_id = v_removed_person_id
              )
        ) OR EXISTS (
            SELECT 1
            FROM public.event_staff es
            WHERE es.event_id = p_event_id
              AND es.person_id = v_removed_person_id
              AND es.assigned_vehicle_id IS NOT NULL
        ) THEN
            RAISE EXCEPTION 'CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER';
        END IF;

        -- 3. Histórico operacional (alocações ou check-ins)
        SELECT pg_catalog.count(*) INTO v_blocked_count
        FROM public.passenger_days pd
        LEFT JOIN public.passenger_allocations pa ON pa.passenger_day_id = pd.id
        LEFT JOIN public.check_ins ci ON ci.passenger_allocation_id = pa.id
        WHERE pd.event_passenger_id = v_removed_pax_id
          AND (pa.id IS NOT NULL OR ci.id IS NOT NULL);

        IF v_blocked_count > 0 THEN
            RAISE EXCEPTION 'REMOVED_PASSENGER_HAS_OPERATIONAL_RECORDS';
        END IF;

        -- 4. Pagamentos na passagem (sem detalhamento de exclusividade no banco, falha fechada)
        IF EXISTS (
            SELECT 1
            FROM public.payments py
            WHERE py.passage_id = p_passage_id
        ) THEN
            RAISE EXCEPTION 'CANNOT_REMOVE_PASSENGER_WITH_SHARED_OR_UNALLOCATED_PAYMENTS';
        END IF;

        -- 5. Atualização comum nunca pode excluir passageiros implicitamente por omissão
        RAISE EXCEPTION 'IMPLICIT_PASSENGER_REMOVAL_NOT_ALLOWED';
    END LOOP;

    -- Pré-checagem 2 (B.2.6.3): validar entradas e calcular o valor esperado final
    -- em centavos inteiros ANTES de qualquer escrita persistente, reutilizando
    -- a função canônica public.is_paying_passenger (idêntica a passage_financial_summary).
    v_expected_cents := 0;
    FOR v_idx IN 1..v_item_count LOOP
        v_pax := p_passengers -> (v_idx - 1);
        v_birth := NULL;
        IF v_pax->>'birth_date' IS NOT NULL AND v_pax->>'birth_date' <> '' THEN
            v_birth := (v_pax->>'birth_date')::DATE;
        END IF;

        v_category_text := pg_catalog.upper(pg_catalog.btrim(COALESCE(v_pax->>'category', 'ADULT')));
        IF v_category_text = 'EXEMPT' THEN
            RAISE EXCEPTION 'DEPRECATED_CATEGORY_EXEMPT';
        END IF;
        v_category := v_category_text::public.passenger_category;

        IF v_category = 'COLO'::public.passenger_category THEN
            IF v_birth IS NULL THEN
                RAISE EXCEPTION 'COLO_REQUIRES_BIRTH_DATE';
            END IF;
            IF pg_catalog.btrim(COALESCE(v_pax->>'document_type', '')) = ''
               OR pg_catalog.btrim(COALESCE(v_pax->>'document_number', '')) = '' THEN
                RAISE EXCEPTION 'COLO_REQUIRES_DOCUMENT';
            END IF;
        END IF;

        v_pax_day_uuids := ARRAY[]::UUID[];
        IF v_pax->'day_ids' IS NOT NULL THEN
            FOR v_day_id IN SELECT * FROM pg_catalog.jsonb_array_elements_text(v_pax->'day_ids') LOOP
                v_day_uuid := v_day_id::UUID;
                IF NOT EXISTS (
                    SELECT 1 FROM public.event_days ed
                    WHERE ed.id = v_day_uuid AND ed.event_id = p_event_id
                ) THEN
                    RAISE EXCEPTION 'DAY_DOES_NOT_BELONG_TO_EVENT';
                END IF;
                IF NOT (v_day_uuid = ANY(v_pax_day_uuids)) THEN
                    v_pax_day_uuids := pg_catalog.array_append(v_pax_day_uuids, v_day_uuid);
                END IF;
            END LOOP;
        END IF;

        IF public.is_paying_passenger(
            v_category,
            v_birth,
            v_event_start,
            v_min_age
        ) THEN
            v_expected_cents :=
                v_expected_cents
                + (COALESCE(pg_catalog.array_length(v_pax_day_uuids, 1), 0) * v_daily_fare_cents);
        END IF;
    END LOOP;

    -- Lock compartilhado nos pagamentos existentes da passagem impede UPDATE/DELETE
    -- concorrente enquanto somamos o total efetivamente recebido uma única vez
    -- diretamente de public.payments (sem JOIN com passageiros ou recibos).
    PERFORM 1
    FROM public.payments py
    WHERE py.passage_id = p_passage_id
    FOR SHARE;

    SELECT COALESCE(pg_catalog.sum(py.amount_cents), 0)::INTEGER
    INTO v_received_cents
    FROM public.payments py
    WHERE py.passage_id = p_passage_id;

    -- Proteção financeira obrigatória: nunca reduzir valor esperado abaixo do recebido,
    -- sem expor valores monetários na mensagem de erro.
    IF v_expected_cents < v_received_cents THEN
        RAISE EXCEPTION 'EXPECTED_AMOUNT_BELOW_RECEIVED'
            USING DETAIL = 'A edição não pode reduzir o valor esperado da passagem abaixo do total já recebido.';
    END IF;

    UPDATE public.passages
    SET buyer_name_snapshot = pg_catalog.btrim(p_buyer_name),
        updated_at = pg_catalog.now()
    WHERE id = p_passage_id;

    -- Passo 1: atualizar existentes e inserir novos passageiros + dias
    FOR v_idx IN 1..v_item_count LOOP
        v_pax := p_passengers -> (v_idx - 1);
        v_event_pax_id := NULL;
        v_birth := NULL;
        IF v_pax->>'birth_date' IS NOT NULL AND v_pax->>'birth_date' <> '' THEN
            v_birth := (v_pax->>'birth_date')::DATE;
        END IF;

        v_category_text := pg_catalog.upper(pg_catalog.btrim(COALESCE(v_pax->>'category', 'ADULT')));
        v_category := v_category_text::public.passenger_category;
        v_event_pax_id := public.try_parse_uuid(v_pax->>'id');

        IF v_event_pax_id IS NOT NULL THEN
            UPDATE public.event_passengers
            SET full_name_snapshot = pg_catalog.btrim(v_pax->>'name'),
                document_type_snapshot = v_pax->>'document_type',
                document_number_snapshot = v_pax->>'document_number',
                birth_date_snapshot = v_birth,
                category = v_category,
                responsible_name_snapshot = NULLIF(pg_catalog.btrim(COALESCE(v_pax->>'responsible_name', '')), ''),
                updated_at = pg_catalog.now()
            WHERE id = v_event_pax_id;

            SELECT pg_catalog.count(*) INTO v_blocked_count
            FROM public.passenger_days pd
            LEFT JOIN public.passenger_allocations pa ON pa.passenger_day_id = pd.id
            LEFT JOIN public.check_ins ci ON ci.passenger_allocation_id = pa.id
            WHERE pd.event_passenger_id = v_event_pax_id
              AND NOT (pd.event_day_id::TEXT IN (
                  SELECT pg_catalog.jsonb_array_elements_text(COALESCE(v_pax->'day_ids', '[]'::JSONB))
              ))
              AND (pa.id IS NOT NULL OR ci.id IS NOT NULL);

            IF v_blocked_count > 0 THEN
                RAISE EXCEPTION 'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY';
            END IF;

            DELETE FROM public.passenger_days
            WHERE event_passenger_id = v_event_pax_id
              AND NOT (event_day_id::TEXT IN (
                  SELECT pg_catalog.jsonb_array_elements_text(COALESCE(v_pax->'day_ids', '[]'::JSONB))
              ));

            IF v_pax->'day_ids' IS NOT NULL THEN
                FOR v_day_id IN SELECT * FROM pg_catalog.jsonb_array_elements_text(v_pax->'day_ids') LOOP
                    INSERT INTO public.passenger_days (
                        event_passenger_id,
                        event_day_id
                    ) VALUES (
                        v_event_pax_id,
                        v_day_id::UUID
                    ) ON CONFLICT (event_passenger_id, event_day_id) DO NOTHING;
                END LOOP;
            END IF;
        ELSE
            SELECT id INTO v_person_id
            FROM public.people
            WHERE congregation_id = v_congregation_id
              AND normalized_name = public.normalize_text(v_pax->>'name')
            LIMIT 1;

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
                    pg_catalog.btrim(v_pax->>'name'),
                    public.normalize_text(v_pax->>'name'),
                    v_pax->>'document_type',
                    v_pax->>'document_number',
                    v_birth
                ) RETURNING id INTO v_person_id;
            END IF;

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
                p_event_id,
                v_person_id,
                pg_catalog.btrim(v_pax->>'name'),
                v_pax->>'document_type',
                v_pax->>'document_number',
                v_birth,
                v_category,
                NULL,
                NULL,
                NULLIF(pg_catalog.btrim(COALESCE(v_pax->>'responsible_name', '')), ''),
                'ACTIVE'::public.passenger_status
            ) RETURNING id INTO v_event_pax_id;

            IF v_pax->'day_ids' IS NOT NULL THEN
                FOR v_day_id IN SELECT * FROM pg_catalog.jsonb_array_elements_text(v_pax->'day_ids') LOOP
                    INSERT INTO public.passenger_days (
                        event_passenger_id,
                        event_day_id
                    ) VALUES (
                        v_event_pax_id,
                        v_day_id::UUID
                    ) ON CONFLICT (event_passenger_id, event_day_id) DO NOTHING;
                END LOOP;
            END IF;

            INSERT INTO public.passage_passengers (
                passage_id,
                event_passenger_id
            ) VALUES (
                p_passage_id,
                v_event_pax_id
            );
        END IF;

        v_item_pax_ids := pg_catalog.array_append(v_item_pax_ids, v_event_pax_id);
        v_client_id := NULLIF(pg_catalog.btrim(COALESCE(v_pax->>'id', '')), '');
        IF v_client_id IS NOT NULL THEN
            v_draft_to_pax_id := v_draft_to_pax_id || pg_catalog.jsonb_build_object(v_client_id, v_event_pax_id::TEXT);
        END IF;
        v_draft_to_pax_id := v_draft_to_pax_id || pg_catalog.jsonb_build_object(v_event_pax_id::TEXT, v_event_pax_id::TEXT);
    END LOOP;

    -- Passo 2: resolver e validar vínculos de responsável de todos os itens
    FOR v_idx IN 1..v_item_count LOOP
        v_pax := p_passengers -> (v_idx - 1);
        v_event_pax_id := v_item_pax_ids[v_idx];
        v_category := pg_catalog.upper(pg_catalog.btrim(COALESCE(v_pax->>'category', 'ADULT')))::public.passenger_category;

        v_raw_resp := COALESCE(
            NULLIF(pg_catalog.btrim(COALESCE(v_pax->>'responsible_passenger_id', '')), ''),
            NULLIF(pg_catalog.btrim(COALESCE(v_pax->>'responsible_person_id', '')), '')
        );

        IF v_category = 'COLO'::public.passenger_category AND v_raw_resp IS NULL THEN
            RAISE EXCEPTION 'COLO_REQUIRES_RESPONSIBLE';
        END IF;

        IF v_raw_resp IS NOT NULL THEN
            v_resp_pax_id := NULL;
            IF v_draft_to_pax_id ? v_raw_resp THEN
                v_resp_pax_id := (v_draft_to_pax_id ->> v_raw_resp)::UUID;
            ELSE
                v_resp_candidate_uuid := public.try_parse_uuid(v_raw_resp);
                IF v_resp_candidate_uuid IS NOT NULL THEN
                    SELECT ep.id INTO v_resp_pax_id
                    FROM public.event_passengers ep
                    WHERE ep.id = v_resp_candidate_uuid
                    LIMIT 1;

                    IF v_resp_pax_id IS NULL THEN
                        SELECT ep.id INTO v_resp_pax_id
                        FROM public.event_passengers ep
                        JOIN public.passage_passengers pp ON pp.event_passenger_id = ep.id
                        WHERE ep.event_id = p_event_id
                          AND ep.person_id = v_resp_candidate_uuid
                          AND pp.passage_id = p_passage_id
                        LIMIT 1;
                    END IF;
                END IF;
            END IF;

            IF v_resp_pax_id IS NULL THEN
                RAISE EXCEPTION 'RESPONSIBLE_PASSENGER_NOT_FOUND';
            END IF;

            IF v_resp_pax_id = v_event_pax_id THEN
                RAISE EXCEPTION 'RESPONSIBLE_CANNOT_BE_SELF';
            END IF;

            SELECT ep.* INTO v_resp_pax
            FROM public.event_passengers ep
            JOIN public.passage_passengers pp ON pp.event_passenger_id = ep.id
            WHERE ep.id = v_resp_pax_id
              AND ep.event_id = p_event_id
              AND pp.passage_id = p_passage_id
              AND ep.status <> 'CANCELLED'::public.passenger_status;

            IF v_resp_pax.id IS NULL THEN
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

            IF v_category = 'COLO'::public.passenger_category THEN
                IF EXISTS (
                    SELECT 1
                    FROM public.passenger_days cpd
                    WHERE cpd.event_passenger_id = v_event_pax_id
                      AND NOT EXISTS (
                          SELECT 1
                          FROM public.passenger_days rpd
                          WHERE rpd.event_passenger_id = v_resp_pax.id
                            AND rpd.event_day_id = cpd.event_day_id
                      )
                ) THEN
                    RAISE EXCEPTION 'RESPONSIBLE_MISSING_COLO_DAYS';
                END IF;
            END IF;

            v_resp_name_input := NULLIF(pg_catalog.btrim(COALESCE(v_pax->>'responsible_name', '')), '');

            UPDATE public.event_passengers
            SET responsible_passenger_id = v_resp_pax.id,
                responsible_person_id = v_resp_pax.person_id,
                responsible_name_snapshot = COALESCE(v_resp_name_input, v_resp_pax.full_name_snapshot)
            WHERE id = v_event_pax_id;
        ELSE
            UPDATE public.event_passengers
            SET responsible_passenger_id = NULL,
                responsible_person_id = NULL
            WHERE id = v_event_pax_id;
        END IF;
    END LOOP;

    -- Passo 2B: revalidação global de consistência de todos os COLOs da passagem
    FOR v_colo_rec IN
        SELECT ep.id, ep.responsible_passenger_id
        FROM public.event_passengers ep
        JOIN public.passage_passengers pp ON pp.event_passenger_id = ep.id
        WHERE pp.passage_id = p_passage_id
          AND ep.category = 'COLO'::public.passenger_category
          AND ep.status <> 'CANCELLED'::public.passenger_status
    LOOP
        IF v_colo_rec.responsible_passenger_id IS NULL THEN
            RAISE EXCEPTION 'COLO_REQUIRES_RESPONSIBLE';
        END IF;

        SELECT ep.* INTO v_resp_pax
        FROM public.event_passengers ep
        JOIN public.passage_passengers pp ON pp.event_passenger_id = ep.id
        WHERE ep.id = v_colo_rec.responsible_passenger_id
          AND ep.event_id = p_event_id
          AND pp.passage_id = p_passage_id
          AND ep.status <> 'CANCELLED'::public.passenger_status;

        IF v_resp_pax.id IS NULL THEN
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

        IF EXISTS (
            SELECT 1
            FROM public.passenger_days cpd
            WHERE cpd.event_passenger_id = v_colo_rec.id
              AND NOT EXISTS (
                  SELECT 1
                  FROM public.passenger_days rpd
                  WHERE rpd.event_passenger_id = v_resp_pax.id
                    AND rpd.event_day_id = cpd.event_day_id
              )
        ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_MISSING_COLO_DAYS';
        END IF;
    END LOOP;

    RETURN pg_catalog.jsonb_build_object('success', true);
END;
$$;

COMMENT ON FUNCTION public.update_passage_group(UUID, UUID, TEXT, public.payment_method, JSONB) IS
    'Fase B.2.6.3: protege integridade financeira (valor_esperado_apos_edicao >= total_recebido, '
    'erro EXPECTED_AMOUNT_BELOW_RECEIVED sem expor valores financeiros), locks transacionais '
    '(passages FOR UPDATE, events FOR SHARE, payments FOR SHARE), anti-duplicidade de payload e '
    'regras completas de COLO e proteção contra exclusão implícita da Fase B.2.4.';

REVOKE ALL ON FUNCTION public.update_passage_group(
    UUID, UUID, TEXT, public.payment_method, JSONB
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_passage_group(
    UUID, UUID, TEXT, public.payment_method, JSONB
) TO authenticated, service_role;
