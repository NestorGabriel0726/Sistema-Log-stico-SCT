-- =====================================================================
-- Fase B.2.4: Integridade do vínculo de responsável de COLO e proteção
-- contra exclusão indireta / DELETE direto de passageiros e passagens.
--
-- Alterações:
-- 1. Adiciona public.event_passengers.responsible_passenger_id referenciando
--    public.event_passengers(id) ON DELETE NO ACTION + CHECK anti-autorreferência
--    + backfill seguro a partir de responsible_person_id quando inequívoco.
-- 2. Endurece public.create_passage_group e public.update_passage_group:
--    - Resolve responsible_passenger_id inclusive para passageiros novos
--      criados na mesma operação (via mapa de IDs de rascunho/UUID).
--    - Nunca grava NULL silenciosamente quando o responsável informado não
--      pode ser resolvido.
--    - Valida obrigatoriedade para COLO, existência, pertencimento à mesma
--      passagem, responsável pagante não-COLO e cobertura integral dos dias
--      do COLO.
--    - Sincroniza responsible_person_id e preserva responsible_name_snapshot.
--    - Bloqueia exclusão implícita de passageiros por omissão em
--      update_passage_group, com erros explícitos para passagem vazia,
--      responsável de COLO, equipe de veículo, histórico operacional,
--      pagamentos na passagem e omissão genérica.
-- 3. Remove DELETE direto de authenticated/anon/PUBLIC em
--    public.event_passengers e public.passages (policies + privilégio DELETE),
--    preservando operações legítimas via RPCs SECURITY DEFINER e CASCADE.
-- =====================================================================

-- 1. Coluna canônica responsible_passenger_id em public.event_passengers
ALTER TABLE public.event_passengers
    ADD COLUMN IF NOT EXISTS responsible_passenger_id UUID
        REFERENCES public.event_passengers(id) ON DELETE NO ACTION;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint
        WHERE conname = 'chk_event_passengers_responsible_not_self'
          AND conrelid = 'public.event_passengers'::regclass
    ) THEN
        ALTER TABLE public.event_passengers
            ADD CONSTRAINT chk_event_passengers_responsible_not_self
            CHECK (responsible_passenger_id IS NULL OR responsible_passenger_id <> id);
    END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS idx_event_passengers_responsible_passenger
    ON public.event_passengers (responsible_passenger_id)
    WHERE responsible_passenger_id IS NOT NULL;

COMMENT ON COLUMN public.event_passengers.responsible_passenger_id IS
    'Referência canônica ao passageiro responsável no evento (public.event_passengers.id), obrigatório para COLO.';

-- Backfill seguro de dados históricos quando responsible_person_id aponta
-- inequivocamente para um passageiro da mesma passagem no mesmo evento.
UPDATE public.event_passengers AS ep
SET responsible_passenger_id = resp.id
FROM public.passage_passengers AS pp_self
JOIN public.passage_passengers AS pp_resp
    ON pp_resp.passage_id = pp_self.passage_id
JOIN public.event_passengers AS resp
    ON resp.id = pp_resp.event_passenger_id
WHERE ep.id = pp_self.event_passenger_id
  AND ep.responsible_passenger_id IS NULL
  AND ep.responsible_person_id IS NOT NULL
  AND resp.event_id = ep.event_id
  AND resp.person_id = ep.responsible_person_id
  AND resp.id <> ep.id
  AND resp.status <> 'CANCELLED'::public.passenger_status;

-- 2. create_passage_group: vínculo estrito de responsável de COLO (inclusive novos na mesma chamada)
CREATE OR REPLACE FUNCTION public.create_passage_group(
    p_event_id UUID,
    p_buyer_name TEXT,
    p_paid_cents INTEGER,
    p_payment_method public.payment_method,
    p_passengers JSONB,
    p_notes TEXT DEFAULT NULL,
    p_confirm_bypass BOOLEAN DEFAULT false
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_passage_id UUID;
    v_buyer_person_id UUID;
    v_congregation_id UUID;
    v_deadline TIMESTAMPTZ;
    v_daily_fare INTEGER;
    v_min_age INTEGER;
    v_event_start DATE;
    v_pax JSONB;
    v_person_id UUID;
    v_event_pax_id UUID;
    v_day_id TEXT;
    v_birth DATE;
    v_category public.passenger_category;
    v_category_text TEXT;
    v_day_count INTEGER;
    v_expected_cents INTEGER := 0;
    v_day_uuid UUID;
    v_item_count INTEGER;
    v_idx INTEGER;
    v_item_pax_ids UUID[] := ARRAY[]::UUID[];
    v_draft_to_pax_id JSONB := '{}'::JSONB;
    v_client_id TEXT;
    v_raw_resp TEXT;
    v_resp_pax_id UUID;
    v_resp_candidate_uuid UUID;
    v_resp_pax public.event_passengers%ROWTYPE;
    v_resp_name_input TEXT;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_paid_cents < 0 THEN
        RAISE EXCEPTION 'INVALID_AMOUNT';
    END IF;

    IF p_passengers IS NULL OR pg_catalog.jsonb_array_length(p_passengers) = 0 THEN
        RAISE EXCEPTION 'PASSENGERS_REQUIRED';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id)
       AND NOT public.has_event_permission(p_event_id, 'register_passages')
       AND NOT public.has_event_permission(p_event_id, 'manage_passages') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Pagamento inicial exige autoridade financeira (não basta register_passages)
    IF p_paid_cents > 0
       AND NOT public.is_event_coordinator(p_event_id)
       AND NOT public.has_event_permission(p_event_id, 'manage_payments') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT e.congregation_id, e.passage_deadline, e.daily_fare_cents,
           e.minimum_paying_age, e.start_date
    INTO v_congregation_id, v_deadline, v_daily_fare, v_min_age, v_event_start
    FROM public.events e
    WHERE e.id = p_event_id;

    IF v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    IF v_deadline IS NOT NULL AND pg_catalog.now() > v_deadline THEN
        IF NOT COALESCE(p_confirm_bypass, false) THEN
            RAISE EXCEPTION 'DEADLINE_PASSED';
        END IF;
        IF NOT public.is_event_coordinator(p_event_id) THEN
            RAISE EXCEPTION 'DEADLINE_BYPASS_REQUIRES_COORDINATOR';
        END IF;
    END IF;

    SELECT id INTO v_buyer_person_id
    FROM public.people
    WHERE congregation_id = v_congregation_id
      AND normalized_name = public.normalize_text(p_buyer_name)
    LIMIT 1;

    IF v_buyer_person_id IS NULL THEN
        INSERT INTO public.people (
            congregation_id,
            full_name,
            normalized_name
        ) VALUES (
            v_congregation_id,
            pg_catalog.btrim(p_buyer_name),
            public.normalize_text(p_buyer_name)
        ) RETURNING id INTO v_buyer_person_id;
    END IF;

    INSERT INTO public.passages (
        event_id,
        buyer_person_id,
        buyer_name_snapshot,
        status,
        deadline_bypass,
        created_by
    ) VALUES (
        p_event_id,
        v_buyer_person_id,
        pg_catalog.btrim(p_buyer_name),
        'ACTIVE'::public.passage_status,
        COALESCE(p_confirm_bypass, false),
        v_uid
    ) RETURNING id INTO v_passage_id;

    v_item_count := pg_catalog.jsonb_array_length(p_passengers);

    -- Passo 1: inserir todos os passageiros, dias e vínculos de passagem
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

        -- Regras de validação obrigatórias de COLO no servidor
        IF v_category = 'COLO'::public.passenger_category THEN
            IF v_birth IS NULL THEN
                RAISE EXCEPTION 'COLO_REQUIRES_BIRTH_DATE';
            END IF;
            IF pg_catalog.btrim(COALESCE(v_pax->>'document_type', '')) = ''
               OR pg_catalog.btrim(COALESCE(v_pax->>'document_number', '')) = '' THEN
                RAISE EXCEPTION 'COLO_REQUIRES_DOCUMENT';
            END IF;
        END IF;

        IF v_pax->'day_ids' IS NOT NULL THEN
            FOR v_day_id IN SELECT * FROM pg_catalog.jsonb_array_elements_text(v_pax->'day_ids') LOOP
                v_day_uuid := v_day_id::UUID;
                IF NOT EXISTS (
                    SELECT 1 FROM public.event_days ed
                    WHERE ed.id = v_day_uuid AND ed.event_id = p_event_id
                ) THEN
                    RAISE EXCEPTION 'DAY_DOES_NOT_BELONG_TO_EVENT';
                END IF;
            END LOOP;
        END IF;

        -- Cálculo financeiro estrito no servidor (Menor paga; Colo só isento se idade < min_age)
        v_day_count := COALESCE(pg_catalog.jsonb_array_length(v_pax->'day_ids'), 0);
        IF public.is_paying_passenger(v_category, v_birth, v_event_start, v_min_age) THEN
            v_expected_cents := v_expected_cents + (v_day_count * v_daily_fare);
        END IF;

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
            v_passage_id,
            v_event_pax_id
        );

        v_item_pax_ids := pg_catalog.array_append(v_item_pax_ids, v_event_pax_id);
        v_client_id := NULLIF(pg_catalog.btrim(COALESCE(v_pax->>'id', '')), '');
        IF v_client_id IS NOT NULL THEN
            v_draft_to_pax_id := v_draft_to_pax_id || pg_catalog.jsonb_build_object(v_client_id, v_event_pax_id::TEXT);
        END IF;
        v_draft_to_pax_id := v_draft_to_pax_id || pg_catalog.jsonb_build_object(v_event_pax_id::TEXT, v_event_pax_id::TEXT);
    END LOOP;

    -- Passo 2: resolver e validar vínculos de responsável (nunca silenciar falha com NULL)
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
                          AND pp.passage_id = v_passage_id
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
              AND pp.passage_id = v_passage_id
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
        END IF;
    END LOOP;

    IF p_paid_cents > 0 THEN
        INSERT INTO public.payments (
            passage_id,
            amount_cents,
            payment_method,
            notes,
            registered_by
        ) VALUES (
            v_passage_id,
            p_paid_cents,
            p_payment_method,
            p_notes,
            v_uid
        );
    END IF;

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
        p_event_id,
        v_uid,
        'CREATE_PASSAGE_GROUP',
        'passages',
        v_passage_id,
        pg_catalog.jsonb_build_object(
            'buyer', p_buyer_name,
            'paid_cents', p_paid_cents,
            'expected_cents', v_expected_cents,
            'passengers_count', v_item_count
        ),
        pg_catalog.jsonb_build_object(
            'deadline_bypass', COALESCE(p_confirm_bypass, false)
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'passage_id', v_passage_id,
        'expected_cents', v_expected_cents
    );
END;
$$;

-- 3. update_passage_group: proteção contra exclusão implícita + validação estrita de COLO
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
    v_pax JSONB;
    v_birth DATE;
    v_category_text TEXT;
    v_category public.passenger_category;
    v_event_pax_id UUID;
    v_person_id UUID;
    v_day_id TEXT;
    v_day_uuid UUID;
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

    SELECT e.congregation_id, e.start_date, e.minimum_paying_age
    INTO v_congregation_id, v_event_start, v_min_age
    FROM public.events e
    WHERE e.id = p_event_id;

    v_item_count := pg_catalog.jsonb_array_length(p_passengers);

    -- Pré-checagem: coletar IDs existentes enviados e bloquear qualquer exclusão implícita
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

        IF v_pax->'day_ids' IS NOT NULL THEN
            FOR v_day_id IN SELECT * FROM pg_catalog.jsonb_array_elements_text(v_pax->'day_ids') LOOP
                v_day_uuid := v_day_id::UUID;
                IF NOT EXISTS (
                    SELECT 1 FROM public.event_days ed
                    WHERE ed.id = v_day_uuid AND ed.event_id = p_event_id
                ) THEN
                    RAISE EXCEPTION 'DAY_DOES_NOT_BELONG_TO_EVENT';
                END IF;
            END LOOP;
        END IF;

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

-- Garantir privilégios estritos das RPCs (sem EXECUTE para PUBLIC ou anon)
REVOKE ALL ON FUNCTION public.create_passage_group(
    UUID, TEXT, INTEGER, public.payment_method, JSONB, TEXT, BOOLEAN
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_passage_group(
    UUID, TEXT, INTEGER, public.payment_method, JSONB, TEXT, BOOLEAN
) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.update_passage_group(
    UUID, UUID, TEXT, public.payment_method, JSONB
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_passage_group(
    UUID, UUID, TEXT, public.payment_method, JSONB
) TO authenticated, service_role;

-- 4. Proteção contra DELETE direto em public.event_passengers e public.passages
-- Impede bypass das regras financeiras, de COLO e de equipe por usuários autenticados,
-- preservando operações futuras via RPCs SECURITY DEFINER e ON DELETE CASCADE de events.
DROP POLICY IF EXISTS "event_passengers_delete_authorized" ON public.event_passengers;
DROP POLICY IF EXISTS "passages_delete_authorized" ON public.passages;

REVOKE DELETE ON public.event_passengers FROM PUBLIC, anon, authenticated;
REVOKE DELETE ON public.passages FROM PUBLIC, anon, authenticated;
