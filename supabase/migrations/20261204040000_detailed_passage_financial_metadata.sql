-- E.1B.5.1: preserve the business date and initial payment metadata atomically.
-- Keep the existing seven-argument RPC as a compatibility wrapper.
ALTER TABLE public.passages ADD COLUMN registration_date DATE;

CREATE FUNCTION public.create_passage_group_detailed(
    p_event_id UUID,
    p_buyer_name TEXT,
    p_paid_cents INTEGER,
    p_payment_method public.payment_method,
    p_passengers JSONB,
    p_notes TEXT,
    p_confirm_bypass BOOLEAN,
    p_registration_date DATE,
    p_payment_date DATE,
    p_payer_person_id UUID,
    p_payer_name_snapshot TEXT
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
    v_event_status public.event_status;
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

    IF p_paid_cents IS NULL OR p_paid_cents < 0 THEN
        RAISE EXCEPTION 'INVALID_AMOUNT';
    END IF;

    IF p_paid_cents = 0 AND (p_payment_date IS NOT NULL OR p_payer_person_id IS NOT NULL
        OR p_payer_name_snapshot IS NOT NULL) THEN
        RAISE EXCEPTION 'PAYMENT_METADATA_WITHOUT_PAYMENT';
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
           e.minimum_paying_age, e.start_date, e.status
    INTO v_congregation_id, v_deadline, v_daily_fare, v_min_age, v_event_start, v_event_status
    FROM public.events e
    WHERE e.id = p_event_id FOR SHARE;

    IF v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    IF v_event_status IN ('ARCHIVED', 'COMPLETED') THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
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
        registration_date,
        created_by
    ) VALUES (
        p_event_id,
        v_buyer_person_id,
        pg_catalog.btrim(p_buyer_name),
        'ACTIVE'::public.passage_status,
        COALESCE(p_confirm_bypass, false),
        p_registration_date,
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
            p_notes, p_payment_date, p_payer_person_id, p_payer_name_snapshot,
            v_allocations IS NOT NULL, v_allocations);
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

REVOKE ALL ON FUNCTION public.create_passage_group_detailed(
    uuid,text,integer,public.payment_method,jsonb,text,boolean,date,date,uuid,text)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_passage_group_detailed(
    uuid,text,integer,public.payment_method,jsonb,text,boolean,date,date,uuid,text)
    TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_passage_group(
    p_event_id UUID,
    p_buyer_name TEXT,
    p_paid_cents INTEGER,
    p_payment_method public.payment_method,
    p_passengers JSONB,
    p_notes TEXT DEFAULT NULL,
    p_confirm_bypass BOOLEAN DEFAULT false
) RETURNS JSONB
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT public.create_passage_group_detailed(
        p_event_id,p_buyer_name,p_paid_cents,p_payment_method,p_passengers,
        p_notes,p_confirm_bypass,NULL,NULL,NULL,NULL);
$$;
REVOKE ALL ON FUNCTION public.create_passage_group(
    uuid,text,integer,public.payment_method,jsonb,text,boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_passage_group(
    uuid,text,integer,public.payment_method,jsonb,text,boolean) TO authenticated, service_role;
