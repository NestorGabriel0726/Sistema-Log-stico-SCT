-- Called inside the root passage or event lock, after the proposed changes.
-- Legacy money is a single pool per passage. Only occupied paying days
-- consume it, after applying their explicit ACTIVE allocations.
CREATE FUNCTION public._check_passage_finance(p_passage uuid)
RETURNS void LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE
    v_shortfall bigint;
    v_legacy bigint;
BEGIN
    IF EXISTS (SELECT 1 FROM public.passage_financial_summary
                WHERE passage_id = p_passage AND total_paid_cents > total_expected_cents) THEN
        RAISE EXCEPTION 'EXPECTED_AMOUNT_BELOW_RECEIVED';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.passage_passengers pp
        JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id
        JOIN public.passenger_days pd ON pd.event_passenger_id = ep.id
        JOIN public.passenger_allocations seat ON seat.passenger_day_id = pd.id
        WHERE pp.passage_id = p_passage AND ep.category = 'COLO' AND seat.status = 'ACTIVE'
    ) THEN
        RAISE EXCEPTION 'COLO_CANNOT_OCCUPY_SEAT';
    END IF;

    SELECT coalesce(sum(greatest(e.daily_fare_cents - coalesce((
        SELECT sum(a.amount_cents) FROM public.payment_allocations a
        JOIN public.payments py ON py.id = a.payment_id AND py.status = 'ACTIVE'
        WHERE a.passenger_day_id = pd.id), 0), 0)), 0)
    INTO v_shortfall
    FROM public.passage_passengers pp
    JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id
    JOIN public.events e ON e.id = ep.event_id
    JOIN public.passenger_days pd ON pd.event_passenger_id = ep.id
    WHERE pp.passage_id = p_passage AND ep.status = 'ACTIVE'
      AND public.is_paying_passenger(ep.category, ep.birth_date_snapshot, e.start_date, e.minimum_paying_age)
      AND EXISTS (SELECT 1 FROM public.passenger_allocations seat
                  WHERE seat.passenger_day_id = pd.id AND seat.status = 'ACTIVE');
    SELECT coalesce(sum(amount_cents), 0) INTO v_legacy FROM public.payments
    WHERE passage_id = p_passage AND status = 'ACTIVE' AND NOT allocations_known;
    IF v_shortfall > v_legacy THEN
        RAISE EXCEPTION 'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE';
    END IF;
END;
$$;
REVOKE ALL ON FUNCTION public._check_passage_finance(uuid) FROM PUBLIC, anon, authenticated;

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
    v_allocations jsonb;
    v_entry jsonb;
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
    WHERE e.id = p_event_id FOR SHARE;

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

    -- Optional allocations on each passenger use its newly assigned UUID.
    -- Omitting allocations on every passenger preserves the legacy payment.
    FOR v_idx IN 1..v_item_count LOOP
        v_pax := p_passengers -> (v_idx - 1);
        IF v_pax ? 'allocations' THEN
            IF coalesce(p_paid_cents, 0) <= 0 OR jsonb_typeof(v_pax->'allocations') <> 'array' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;
            v_allocations := coalesce(v_allocations, '[]'::jsonb);
            FOR v_entry IN SELECT value FROM jsonb_array_elements(v_pax->'allocations') LOOP
                v_allocations := v_allocations || jsonb_build_array(jsonb_build_object(
                    'passenger_id', v_item_pax_ids[v_idx], 'event_day_id', v_entry->'event_day_id',
                    'amount_cents', v_entry->'amount_cents'));
            END LOOP;
        END IF;
    END LOOP;
    IF p_paid_cents > 0 THEN
        PERFORM public.record_payment(v_passage_id, p_paid_cents, p_payment_method,
            p_notes, NULL, NULL, NULL, v_allocations IS NOT NULL, v_allocations);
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
            WHERE py.passage_id = p_passage_id AND py.status = 'ACTIVE'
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

    SELECT COALESCE(pg_catalog.sum(py.amount_cents), 0)::INTEGER
    INTO v_received_cents
    FROM public.payments py
    WHERE py.passage_id = p_passage_id AND py.status = 'ACTIVE';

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

            IF EXISTS (SELECT 1 FROM public.passenger_days pd
                       JOIN public.payment_allocations a ON a.passenger_day_id = pd.id
                       WHERE pd.event_passenger_id = v_event_pax_id AND NOT EXISTS (
                           SELECT 1 FROM jsonb_array_elements_text(coalesce(v_pax->'day_ids','[]')) x(day_id)
                           WHERE x.day_id::uuid = pd.event_day_id)) THEN
                RAISE EXCEPTION 'PASSENGER_DAY_HAS_FINANCIAL_HISTORY' USING ERRCODE = '23503';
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

    PERFORM public._check_passage_finance(p_passage_id);
    RETURN pg_catalog.jsonb_build_object('success', true);
END;
$$;
CREATE OR REPLACE FUNCTION public.replace_passenger_days(
    p_event_passenger_id UUID,
    p_day_ids UUID[]
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_passenger public.event_passengers%ROWTYPE;
    v_congregation_id UUID;
    v_event_status public.event_status;
    v_event_start_date DATE;
    v_min_paying_age INTEGER;
    v_passage_id UUID;
    v_unique_day_ids UUID[];
    v_valid_days_count INTEGER;
    v_blocked_count INTEGER;
    v_day_id UUID;
    v_resp public.event_passengers%ROWTYPE;
    v_dep_colo RECORD;
    v_caller_role TEXT;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_event_passenger_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF p_day_ids IS NULL
       OR pg_catalog.array_length(p_day_ids, 1) IS NULL
       OR pg_catalog.array_length(p_day_ids, 1) = 0 THEN
        RAISE EXCEPTION 'DAY_IDS_EMPTY';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.unnest(p_day_ids) AS d(day_id)
        WHERE d.day_id IS NULL
    ) THEN
        RAISE EXCEPTION 'INVALID_EVENT_DAYS';
    END IF;

    PERFORM 1 FROM public.passages p
    JOIN public.passage_passengers pp ON pp.passage_id = p.id
    WHERE pp.event_passenger_id = p_event_passenger_id FOR UPDATE OF p;
    PERFORM 1 FROM public.events e JOIN public.event_passengers ep ON ep.event_id = e.id
    WHERE ep.id = p_event_passenger_id FOR SHARE OF e;

    SELECT ep.*
    INTO v_passenger
    FROM public.event_passengers ep
    WHERE ep.id = p_event_passenger_id
    FOR UPDATE;

    IF v_passenger.id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    SELECT e.congregation_id, e.status, e.start_date, e.minimum_paying_age
    INTO v_congregation_id, v_event_status, v_event_start_date, v_min_paying_age
    FROM public.events e
    WHERE e.id = v_passenger.event_id;

    IF v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    -- Autorização canônica: Admin, Coordenador ou permissão 'edit_passages'
    IF NOT public.is_environment_admin(v_congregation_id)
       AND NOT public.is_event_coordinator(v_passenger.event_id)
       AND NOT public.has_event_permission(v_passenger.event_id, 'edit_passages') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF v_passenger.status = 'CANCELLED'::public.passenger_status THEN
        RAISE EXCEPTION 'PASSENGER_INACTIVE';
    END IF;

    IF v_event_status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- Passageiro deve pertencer a uma passagem ativa do mesmo evento
    SELECT pp.passage_id
    INTO v_passage_id
    FROM public.passage_passengers pp
    JOIN public.passages p ON p.id = pp.passage_id
    WHERE pp.event_passenger_id = p_event_passenger_id
      AND p.event_id = v_passenger.event_id
      AND p.status <> 'CANCELLED'::public.passage_status
    LIMIT 1;

    IF v_passage_id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    -- Deduplicar dias preservando validação estrita de pertencimento ao evento
    SELECT pg_catalog.array_agg(DISTINCT d.day_id)
    INTO v_unique_day_ids
    FROM pg_catalog.unnest(p_day_ids) AS d(day_id);

    IF v_unique_day_ids IS NULL
       OR pg_catalog.array_length(v_unique_day_ids, 1) IS NULL
       OR pg_catalog.array_length(v_unique_day_ids, 1) = 0 THEN
        RAISE EXCEPTION 'DAY_IDS_EMPTY';
    END IF;

    SELECT pg_catalog.count(*)
    INTO v_valid_days_count
    FROM public.event_days ed
    WHERE ed.event_id = v_passenger.event_id
      AND ed.id = ANY(v_unique_day_ids);

    IF v_valid_days_count <> pg_catalog.array_length(v_unique_day_ids, 1) THEN
        RAISE EXCEPTION 'INVALID_EVENT_DAYS';
    END IF;

    -- Bloquear remoção de dias com alocações ou check-ins existentes
    SELECT pg_catalog.count(*)
    INTO v_blocked_count
    FROM public.passenger_days pd
    LEFT JOIN public.passenger_allocations pa ON pa.passenger_day_id = pd.id
    LEFT JOIN public.check_ins ci ON ci.passenger_allocation_id = pa.id
    WHERE pd.event_passenger_id = p_event_passenger_id
      AND NOT (pd.event_day_id = ANY(v_unique_day_ids))
      AND (pa.id IS NOT NULL OR ci.id IS NOT NULL);

    IF v_blocked_count > 0 THEN
        RAISE EXCEPTION 'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY';
    END IF;

    -- Integridade de COLO: se o passageiro for COLO, validar responsável e cobertura de dias
    IF v_passenger.category = 'COLO'::public.passenger_category THEN
        IF v_passenger.responsible_passenger_id IS NULL THEN
            RAISE EXCEPTION 'COLO_REQUIRES_RESPONSIBLE';
        END IF;

        IF v_passenger.responsible_passenger_id = v_passenger.id THEN
            RAISE EXCEPTION 'COLO_CANNOT_BE_SELF_RESPONSIBLE';
        END IF;

        SELECT ep.*
        INTO v_resp
        FROM public.event_passengers ep
        WHERE ep.id = v_passenger.responsible_passenger_id
        FOR UPDATE;

        IF v_resp.id IS NULL
           OR v_resp.event_id <> v_passenger.event_id
           OR v_resp.status = 'CANCELLED'::public.passenger_status THEN
            RAISE EXCEPTION 'RESPONSIBLE_NOT_IN_SAME_PASSAGE';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM public.passage_passengers pp
            WHERE pp.passage_id = v_passage_id
              AND pp.event_passenger_id = v_resp.id
        ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_NOT_IN_SAME_PASSAGE';
        END IF;

        IF v_resp.category = 'COLO'::public.passenger_category
           OR NOT public.is_paying_passenger(
               v_resp.category,
               v_resp.birth_date_snapshot,
               v_event_start_date,
               v_min_paying_age
           ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_MUST_BE_PAYING_NON_COLO';
        END IF;

        IF EXISTS (
            SELECT 1
            FROM pg_catalog.unnest(v_unique_day_ids) AS d(day_id)
            WHERE NOT EXISTS (
                SELECT 1
                FROM public.passenger_days rpd
                WHERE rpd.event_passenger_id = v_resp.id
                  AND rpd.event_day_id = d.day_id
            )
        ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_MISSING_COLO_DAYS';
        END IF;
    END IF;

    -- Revalidar todos os COLOs dependentes caso este passageiro seja responsável
    FOR v_dep_colo IN
        SELECT c.id, c.event_id, c.category
        FROM public.event_passengers c
        WHERE c.responsible_passenger_id = p_event_passenger_id
          AND c.status <> 'CANCELLED'::public.passenger_status
        FOR UPDATE
    LOOP
        IF v_dep_colo.event_id <> v_passenger.event_id
           OR NOT EXISTS (
               SELECT 1
               FROM public.passage_passengers pp
               WHERE pp.passage_id = v_passage_id
                 AND pp.event_passenger_id = v_dep_colo.id
           ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_NOT_IN_SAME_PASSAGE';
        END IF;

        IF v_passenger.category = 'COLO'::public.passenger_category
           OR NOT public.is_paying_passenger(
               v_passenger.category,
               v_passenger.birth_date_snapshot,
               v_event_start_date,
               v_min_paying_age
           ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_MUST_BE_PAYING_NON_COLO';
        END IF;

        IF EXISTS (
            SELECT 1
            FROM public.passenger_days cpd
            WHERE cpd.event_passenger_id = v_dep_colo.id
              AND NOT (cpd.event_day_id = ANY(v_unique_day_ids))
        ) THEN
            RAISE EXCEPTION 'RESPONSIBLE_MISSING_COLO_DAYS';
        END IF;
    END LOOP;

    IF EXISTS (SELECT 1 FROM public.passenger_days pd
               JOIN public.payment_allocations a ON a.passenger_day_id = pd.id
               WHERE pd.event_passenger_id = p_event_passenger_id
                 AND NOT (pd.event_day_id = ANY(v_unique_day_ids))) THEN
        RAISE EXCEPTION 'PASSENGER_DAY_HAS_FINANCIAL_HISTORY' USING ERRCODE = '23503';
    END IF;

    -- Aplicar substituição de dias sem alterar valores financeiros, idade ou passagem
    DELETE FROM public.passenger_days
    WHERE event_passenger_id = p_event_passenger_id
      AND NOT (event_day_id = ANY(v_unique_day_ids));

    FOREACH v_day_id IN ARRAY v_unique_day_ids LOOP
        INSERT INTO public.passenger_days (
            event_passenger_id,
            event_day_id
        ) VALUES (
            p_event_passenger_id,
            v_day_id
        ) ON CONFLICT (event_passenger_id, event_day_id) DO NOTHING;
    END LOOP;

    -- Retained days keep their seats and allocations; new days have neither.
    IF EXISTS (SELECT 1 FROM public.passage_financial_summary
               WHERE passage_id = v_passage_id AND total_paid_cents > total_expected_cents) THEN
        RAISE EXCEPTION 'EXPECTED_AMOUNT_BELOW_RECEIVED';
    END IF;

    SELECT r.role::TEXT
    INTO v_caller_role
    FROM public._active_access_roles_for_event(v_passenger.event_id) r
    LIMIT 1;

    IF v_caller_role IS NULL THEN
        IF public.is_environment_admin(v_congregation_id) THEN
            v_caller_role := 'ADMIN';
        ELSE
            SELECT es.role::TEXT
            INTO v_caller_role
            FROM public.event_staff es
            WHERE es.event_id = v_passenger.event_id
              AND es.user_id = v_uid
            LIMIT 1;
        END IF;
    END IF;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        after_data
    ) VALUES (
        v_congregation_id,
        v_passenger.event_id,
        v_uid,
        v_caller_role,
        'REPLACE_PASSENGER_DAYS',
        'event_passengers',
        p_event_passenger_id,
        pg_catalog.jsonb_build_object(
            'day_ids', v_unique_day_ids
        )
    );

    RETURN pg_catalog.jsonb_build_object('success', true);
END;
$$;
CREATE OR REPLACE FUNCTION public.remove_passenger_from_passage(
    p_passage_id UUID,
    p_passenger_id UUID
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
    v_daily_fare_cents INTEGER;
    v_event_status public.event_status;
    v_target_pax public.event_passengers%ROWTYPE;
    v_passage_pax_count INTEGER := 0;
    v_removed_day_ids UUID[] := ARRAY[]::UUID[];
    v_is_paying BOOLEAN;
    v_has_payments BOOLEAN := false;
    v_received_cents INTEGER := 0;
    v_remaining_expected_cents INTEGER := 0;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_passage_id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    IF p_passenger_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_DOES_NOT_BELONG_TO_PASSAGE';
    END IF;

    -- 1. Ordem canônica de locks — Passo 1: `public.passages FOR UPDATE`
    -- Serializa contra `update_passage_group`, `add_colo_passenger` e qualquer
    -- `INSERT INTO public.payments` concorrente (FK `FOR KEY SHARE` em passages).
    SELECT *
    INTO v_passage
    FROM public.passages
    WHERE id = p_passage_id
    FOR UPDATE;

    IF v_passage.id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    v_event_id := v_passage.event_id;

    -- Autorização canônica antes de expor estado interno da passagem/passageiros.
    IF NOT public.is_event_coordinator(v_event_id)
       AND NOT public.has_event_permission(v_event_id, 'delete_passages') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF v_passage.status <> 'ACTIVE'::public.passage_status THEN
        RAISE EXCEPTION 'PASSAGE_NOT_ACTIVE';
    END IF;

    -- 2. Ordem canônica de locks — Passo 2: `public.events FOR SHARE`
    SELECT e.congregation_id,
           e.start_date,
           e.minimum_paying_age,
           e.daily_fare_cents,
           e.status
    INTO v_congregation_id,
         v_event_start,
         v_min_age,
         v_daily_fare_cents,
         v_event_status
    FROM public.events e
    WHERE e.id = v_event_id
    FOR SHARE;

    IF v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    IF v_event_status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- 3. Ordem canônica de locks — Passo 3: `public.event_passengers` pertencentes
    -- à passagem `FOR UPDATE ORDER BY id` (evita deadlock e estabiliza contagem
    -- e vínculos de COLO dentro da passagem).
    PERFORM 1
    FROM public.event_passengers ep
    WHERE ep.id IN (
        SELECT pp.event_passenger_id
        FROM public.passage_passengers pp
        WHERE pp.passage_id = p_passage_id
    )
    ORDER BY ep.id
    FOR UPDATE;

    -- Confirmar que o passageiro pertence efetivamente à passagem informada e ao evento derivado.
    SELECT ep.*
    INTO v_target_pax
    FROM public.event_passengers ep
    JOIN public.passage_passengers pp
      ON pp.event_passenger_id = ep.id
    WHERE pp.passage_id = p_passage_id
      AND ep.id = p_passenger_id
      AND ep.event_id = v_event_id;

    IF v_target_pax.id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_DOES_NOT_BELONG_TO_PASSAGE';
    END IF;

    -- Impedir remoção do último passageiro ativo da passagem.
    SELECT pg_catalog.count(*)::INTEGER
    INTO v_passage_pax_count
    FROM public.passage_passengers pp
    JOIN public.event_passengers ep
      ON ep.id = pp.event_passenger_id
    WHERE pp.passage_id = p_passage_id
      AND ep.status <> 'CANCELLED'::public.passenger_status;

    IF v_passage_pax_count <= 1 THEN
        RAISE EXCEPTION 'CANNOT_REMOVE_LAST_PASSENGER';
    END IF;

    -- 4. Ordem canônica de locks — Passo 4: `public.passenger_days` do passageiro
    -- `FOR UPDATE ORDER BY id` (serializa contra `allocate_passenger` e
    -- `relocate_passenger`, cuja FK em `passenger_allocations.passenger_day_id`
    -- exige `FOR KEY SHARE` em `passenger_days`).
    SELECT COALESCE(pg_catalog.array_agg(pd.event_day_id ORDER BY pd.id), ARRAY[]::UUID[])
    INTO v_removed_day_ids
    FROM (
        SELECT pd_inner.id, pd_inner.event_day_id
        FROM public.passenger_days pd_inner
        WHERE pd_inner.event_passenger_id = p_passenger_id
        ORDER BY pd_inner.id
        FOR UPDATE
    ) pd;

    -- 5. Consultar dependências de COLO, equipe, operação e financeiro.

    -- 5.1 Bloquear se for responsável por qualquer COLO ativo (mesma passagem ou defesa global).
    IF EXISTS (
        SELECT 1
        FROM public.event_passengers c
        WHERE c.responsible_passenger_id = p_passenger_id
          AND c.status <> 'CANCELLED'::public.passenger_status
    ) THEN
        RAISE EXCEPTION 'CANNOT_REMOVE_COLO_RESPONSIBLE';
    END IF;

    -- 5.2 Bloquear se a pessoa estiver designada como capitão/ajudante de veículo
    -- ou possuir vínculo de equipe operacional no evento (`event_staff`).
    IF EXISTS (
        SELECT 1
        FROM public.vehicles v
        WHERE v.event_id = v_event_id
          AND (
              v.operational_captain_person_id = v_target_pax.person_id
              OR v.operational_helper_person_id = v_target_pax.person_id
          )
    ) OR EXISTS (
        SELECT 1
        FROM public.event_staff es
        WHERE es.event_id = v_event_id
          AND es.person_id = v_target_pax.person_id
          AND (
              es.assigned_vehicle_id IS NOT NULL
              OR es.role IN (
                  'BUS_CAPTAIN'::public.invitation_role,
                  'CAPTAIN_HELPER'::public.invitation_role
              )
          )
    ) THEN
        RAISE EXCEPTION 'CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER';
    END IF;

    -- 5.3 Bloquear se existir qualquer alocação (ativa ou histórica: desistência,
    -- realocação etc.), qualquer check-in, ou se o passageiro constar como
    -- `replacement_passenger_id` em alguma alocação (evitaria ON DELETE SET NULL silencioso).
    IF EXISTS (
        SELECT 1
        FROM public.passenger_days pd
        JOIN public.passenger_allocations pa
          ON pa.passenger_day_id = pd.id
        WHERE pd.event_passenger_id = p_passenger_id
    ) OR EXISTS (
        SELECT 1
        FROM public.check_ins ci
        WHERE ci.passenger_id = p_passenger_id
    ) OR EXISTS (
        SELECT 1
        FROM public.passenger_allocations pa_rep
        WHERE pa_rep.replacement_passenger_id = p_passenger_id
    ) THEN
        RAISE EXCEPTION 'REMOVED_PASSENGER_HAS_OPERATIONAL_RECORDS';
    END IF;

    -- 5.4 Regras financeiras estritas em centavos inteiros.
    IF EXISTS (SELECT 1 FROM public.payment_allocations a
               JOIN public.passenger_days pd ON pd.id = a.passenger_day_id
               WHERE pd.event_passenger_id = p_passenger_id) THEN
        RAISE EXCEPTION 'PASSENGER_HAS_FINANCIAL_HISTORY';
    END IF;
    SELECT coalesce(bool_or(NOT py.allocations_known OR py.amount_cents > (
        SELECT coalesce(sum(a.amount_cents), 0) FROM public.payment_allocations a
        WHERE a.payment_id = py.id)), false), coalesce(sum(py.amount_cents), 0)
    INTO v_has_payments, v_received_cents FROM public.payments py
    WHERE py.passage_id = p_passage_id AND py.status = 'ACTIVE';

    v_is_paying := public.is_paying_passenger(
        v_target_pax.category,
        v_target_pax.birth_date_snapshot,
        v_event_start,
        v_min_age
    );

    -- O saldo ativo sem destino impede atribuição segura ao passageiro.
    IF v_is_paying AND v_has_payments THEN
        RAISE EXCEPTION 'CANNOT_REMOVE_PASSENGER_WITH_SHARED_OR_UNALLOCATED_PAYMENTS';
    END IF;

    -- Defesa adicional invariante: o valor esperado remanescente nunca pode
    -- ficar inferior ao valor já recebido na passagem (sem expor valores no erro).
    SELECT COALESCE(pg_catalog.sum(
        CASE
            WHEN NOT public.is_paying_passenger(
                ep.category,
                ep.birth_date_snapshot,
                v_event_start,
                v_min_age
            ) THEN 0
            ELSE (
                SELECT pg_catalog.count(pd.id)::INTEGER
                FROM public.passenger_days pd
                WHERE pd.event_passenger_id = ep.id
            ) * v_daily_fare_cents
        END
    ), 0)::INTEGER
    INTO v_remaining_expected_cents
    FROM public.passage_passengers pp
    JOIN public.event_passengers ep
      ON ep.id = pp.event_passenger_id
    WHERE pp.passage_id = p_passage_id
      AND ep.id <> p_passenger_id;

    IF v_remaining_expected_cents < v_received_cents THEN
        RAISE EXCEPTION 'EXPECTED_AMOUNT_BELOW_RECEIVED';
    END IF;

    -- 6. Remoção atômica explícita (sem depender de CASCADE como substituto):
    --    1) vínculo `passage_passengers`
    --    2) dias `passenger_days`
    --    3) registro `event_passengers`
    --    Preserva `public.people`, outros eventos, `payments` e `payment_receipts`.
    DELETE FROM public.passage_passengers
    WHERE passage_id = p_passage_id
      AND event_passenger_id = p_passenger_id;

    DELETE FROM public.passenger_days
    WHERE event_passenger_id = p_passenger_id;

    DELETE FROM public.event_passengers
    WHERE id = p_passenger_id
      AND event_id = v_event_id;

    UPDATE public.passages
    SET updated_at = pg_catalog.now()
    WHERE id = p_passage_id;

    -- 7. Registro de auditoria canônico (sem expor valores financeiros no retorno da RPC).
    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        before_data,
        after_data,
        metadata
    ) VALUES (
        v_congregation_id,
        v_event_id,
        v_uid,
        'REMOVE_PASSENGER_FROM_PASSAGE',
        'event_passengers',
        p_passenger_id,
        pg_catalog.jsonb_build_object(
            'passage_id', p_passage_id,
            'event_passenger_id', p_passenger_id,
            'person_id', v_target_pax.person_id,
            'full_name_snapshot', v_target_pax.full_name_snapshot,
            'category', v_target_pax.category,
            'birth_date_snapshot', v_target_pax.birth_date_snapshot,
            'responsible_passenger_id', v_target_pax.responsible_passenger_id,
            'is_paying_passenger', v_is_paying,
            'day_ids', pg_catalog.to_jsonb(v_removed_day_ids)
        ),
        NULL,
        pg_catalog.jsonb_build_object(
            'passage_id', p_passage_id,
            'remaining_passengers_count', v_passage_pax_count - 1
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'passage_id', p_passage_id,
        'event_id', v_event_id,
        'removed_passenger_id', p_passenger_id,
        'remaining_passengers_count', v_passage_pax_count - 1
    );
END;
$$;
CREATE OR REPLACE FUNCTION public.update_transport_event(
    p_event_id UUID,
    p_theme TEXT,
    p_type public.event_type,
    p_start_date DATE,
    p_end_date DATE,
    p_daily_fare_cents INTEGER,
    p_minimum_paying_age INTEGER,
    p_passage_deadline TIMESTAMPTZ,
    p_preliminary_list_deadline TIMESTAMPTZ,
    p_final_list_deadline TIMESTAMPTZ,
    p_captain_checkin_enabled BOOLEAN,
    p_helper_checkin_enabled BOOLEAN,
    p_status public.event_status
) RETURNS JSONB AS $$
DECLARE
    v_event public.events%ROWTYPE;
    v_curr_date DATE;
    v_seq INTEGER := 1;
    v_day_label TEXT;
    v_blocked_count INTEGER;
    v_offset INTEGER;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Bloquear evento para atualização exclusiva
    SELECT * INTO v_event FROM public.events WHERE id = p_event_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_end_date < p_start_date THEN
        RAISE EXCEPTION 'INVALID_EVENT_DATES';
    END IF;

    IF p_daily_fare_cents < 0 THEN
        RAISE EXCEPTION 'INVALID_AMOUNT';
    END IF;

    -- Integridade referencial: bloquear remoção de dias que já possuam passageiros ou alocações
    SELECT COUNT(*)
    INTO v_blocked_count
    FROM public.passenger_days pd
    JOIN public.event_days ed ON ed.id = pd.event_day_id
    WHERE ed.event_id = p_event_id
      AND (ed.event_date < p_start_date OR ed.event_date > p_end_date);

    IF v_blocked_count > 0 THEN
        RAISE EXCEPTION 'DAYS_HAVE_PASSENGERS_CANNOT_SHRINK_PERIOD';
    END IF;

    -- Atualizar dados do evento
    UPDATE public.events
    SET theme = trim(p_theme),
        type = p_type,
        start_date = p_start_date,
        end_date = p_end_date,
        daily_fare_cents = p_daily_fare_cents,
        minimum_paying_age = p_minimum_paying_age,
        passage_deadline = p_passage_deadline,
        preliminary_list_deadline = p_preliminary_list_deadline,
        final_list_deadline = p_final_list_deadline,
        captain_checkin_enabled = p_captain_checkin_enabled,
        helper_checkin_enabled = p_helper_checkin_enabled,
        status = p_status,
        updated_at = now()
    WHERE id = p_event_id;

    -- The event lock is terminal: validation reads children without locking passages.
    IF (v_event.daily_fare_cents, v_event.minimum_paying_age, v_event.start_date)
       IS DISTINCT FROM (p_daily_fare_cents, p_minimum_paying_age, p_start_date) THEN
        PERFORM public._check_passage_finance(p.id)
        FROM public.passages p WHERE p.event_id = p_event_id AND p.status = 'ACTIVE';
    END IF;

    -- Deletar dias removidos que não possuem passageiros
    DELETE FROM public.event_days
    WHERE event_id = p_event_id
      AND (event_date < p_start_date OR event_date > p_end_date);

    -- Atualização de sequência em duas etapas para evitar violação de unique (event_id, sequence_order)
    SELECT greatest(coalesce(max(sequence_order), 0), p_end_date - p_start_date + 1)
      INTO v_offset FROM public.event_days WHERE event_id = p_event_id;
    UPDATE public.event_days
    SET sequence_order = sequence_order + v_offset
    WHERE event_id = p_event_id;

    v_curr_date := p_start_date;
    WHILE v_curr_date <= p_end_date LOOP
        v_day_label := 'Dia ' || v_seq || ' (' || to_char(v_curr_date, 'DD/MM') || ')';
        INSERT INTO public.event_days (
            event_id,
            event_date,
            label,
            sequence_order
        ) VALUES (
            p_event_id,
            v_curr_date,
            v_day_label,
            v_seq
        )
        ON CONFLICT (event_id, event_date) DO UPDATE SET
            label = EXCLUDED.label,
            sequence_order = v_seq;
        v_curr_date := v_curr_date + 1;
        v_seq := v_seq + 1;
    END LOOP;

    -- Auditoria
    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        after_data
    ) VALUES (
        p_event_id,
        auth.uid(),
        'COORDINATOR',
        'UPDATE_EVENT',
        'events',
        p_event_id,
        jsonb_build_object(
            'theme', p_theme,
            'status', p_status,
            'start_date', p_start_date,
            'end_date', p_end_date
        )
    );

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = '';
