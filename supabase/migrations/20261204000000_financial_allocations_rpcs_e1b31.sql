-- =====================================================================
-- Fase E.1B.3.1: RPCs financeiras essenciais
-- (`record_payment`, `reconcile_payment_allocations`, `void_payment`)
--
-- Escopo estritamente restrito ao banco local (sem integração Flutter):
-- 1. Evolui `public.record_payment` (mantendo assinatura única retrocompatível
--    com chamadas de 3/4 argumentos via DEFAULTs) para registrar atomicamente
--    o pagamento em `public.payments` e suas destinações em
--    `public.payment_allocations`.
-- 2. Cria `public.reconcile_payment_allocations(p_payment_id UUID, p_allocations JSONB)`
--    para reconciliar pagamentos legados (`allocations_known = false -> true`,
--    inclusive lista conhecida vazia `[]`) e complementar/redistribuir
--    destinações de pagamentos `ACTIVE` sem exclusão física de rateios.
-- 3. Cria `public.void_payment(p_payment_id UUID, p_reason TEXT)` para estorno
--    lógico (`status = 'VOIDED'`), preservando integralmente pagamentos,
--    destinações históricas, comprovantes e objetos do Storage, e impedindo
--    que alocações ativas de veículos fiquem sem cobertura financeira.
-- 4. Todas as RPCs adquirem `public.passages FOR UPDATE` no início da operação,
--    respeitando a ordem canônica:
--      passages -> events -> event_passengers -> passenger_days -> payments -> payment_allocations
--    com `SECURITY DEFINER`, `SET search_path = ''`, permissões explícitas e
--    mensagens de erro sem exposição de valores financeiros.
-- =====================================================================

-- Remover assinatura anterior de 4 parâmetros para manter função única no catálogo
DROP FUNCTION IF EXISTS public.record_payment(
    UUID,
    INTEGER,
    public.payment_method,
    TEXT
);

-- ---------------------------------------------------------------------
-- 1. `public.record_payment` — registro atômico de pagamento e rateios
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.record_payment(
    p_passage_id UUID,
    p_amount_cents INTEGER,
    p_payment_method public.payment_method,
    p_notes TEXT DEFAULT NULL,
    p_payment_date DATE DEFAULT NULL,
    p_payer_person_id UUID DEFAULT NULL,
    p_payer_name_snapshot TEXT DEFAULT NULL,
    p_allocations_known BOOLEAN DEFAULT NULL,
    p_allocations JSONB DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_passage public.passages%ROWTYPE;
    v_event public.events%ROWTYPE;
    v_is_admin BOOLEAN := false;
    v_is_coordinator BOOLEAN := false;
    v_actor_role TEXT;
    v_allocations_known BOOLEAN;
    v_allocs_json JSONB := '[]'::JSONB;
    v_arr_len INTEGER := 0;

    v_payer_congregation_id UUID;
    v_official_payer_name TEXT;
    v_final_payer_name TEXT;
    v_clean_notes TEXT;

    v_idx INTEGER;
    v_item JSONB;
    v_amount_numeric NUMERIC;
    v_item_amount_cents INTEGER;
    v_pd_id UUID;
    v_req_pax_id UUID;
    v_req_day_id UUID;

    v_ep_id UUID;
    v_ed_id UUID;
    v_pax_event_id UUID;
    v_day_event_id UUID;
    v_official_pax_name TEXT;
    v_pax_category public.passenger_category;
    v_pax_birth_date DATE;
    v_pax_status public.passenger_status;
    v_official_event_date DATE;
    v_input_pax_name TEXT;
    v_input_event_date DATE;
    v_existing_day_sum BIGINT := 0;

    v_norm_pd_ids UUID[] := ARRAY[]::UUID[];
    v_norm_amounts INTEGER[] := ARRAY[]::INTEGER[];
    v_norm_names TEXT[] := ARRAY[]::TEXT[];
    v_norm_dates DATE[] := ARRAY[]::DATE[];
    v_total_alloc_cents BIGINT := 0;

    v_payment_id UUID;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_passage_id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    -- 1. Ordem canônica de locks — Passo 1: `public.passages FOR UPDATE`
    -- Adquirido no início da operação antes de ler pagamentos, destinações ou vínculos.
    SELECT *
      INTO v_passage
      FROM public.passages AS p
     WHERE p.id = p_passage_id
     FOR UPDATE;

    IF v_passage.id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    -- 2. Ordem canônica de locks — Passo 2: `public.events FOR SHARE`
    SELECT *
      INTO v_event
      FROM public.events AS e
     WHERE e.id = v_passage.event_id
     FOR SHARE;

    IF v_event.id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    -- 3. Autorização canônica fail-closed (`manage_payments` restrita a Admin e Coordenador)
    v_is_admin := public.is_environment_admin(v_event.congregation_id);
    v_is_coordinator := public.is_event_coordinator(v_event.id);

    IF NOT v_is_admin
       AND NOT v_is_coordinator
       AND NOT public.has_event_permission(v_event.id, 'manage_payments') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_payment_method IS NULL THEN
        RAISE EXCEPTION 'INVALID_PAYMENT_METHOD';
    END IF;

    IF p_amount_cents IS NULL OR p_amount_cents <= 0 THEN
        RAISE EXCEPTION 'INVALID_PAYMENT_AMOUNT';
    END IF;

    -- Resolução de `allocations_known`:
    -- - Se omitido (`NULL`), assume `false` quando `p_allocations IS NULL`
    --   (retrocompatibilidade com chamadas legadas de 3/4 parâmetros) e `true`
    --   quando `p_allocations` é informado (inclusive `'[]'::JSONB`).
    IF p_allocations_known IS NULL THEN
        v_allocations_known := (p_allocations IS NOT NULL);
    ELSE
        v_allocations_known := p_allocations_known;
    END IF;

    IF NOT v_allocations_known THEN
        IF p_allocations IS NOT NULL THEN
            IF pg_catalog.jsonb_typeof(p_allocations) <> 'array' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;
            IF pg_catalog.jsonb_array_length(p_allocations) > 0 THEN
                RAISE EXCEPTION 'LEGACY_PAYMENT_CANNOT_HAVE_ALLOCATIONS';
            END IF;
        END IF;
    ELSE
        v_allocs_json := COALESCE(p_allocations, '[]'::JSONB);
        IF pg_catalog.jsonb_typeof(v_allocs_json) <> 'array' THEN
            RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
        END IF;
        v_arr_len := pg_catalog.jsonb_array_length(v_allocs_json);
    END IF;

    IF v_event.status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    IF v_passage.status <> 'ACTIVE'::public.passage_status THEN
        RAISE EXCEPTION 'PASSAGE_NOT_ACTIVE';
    END IF;

    -- 4. Validação do pagador (`payer_person_id` / `payer_name_snapshot`)
    IF p_payer_person_id IS NOT NULL THEN
        SELECT pe.congregation_id, pg_catalog.btrim(pe.full_name)
          INTO v_payer_congregation_id, v_official_payer_name
          FROM public.people AS pe
         WHERE pe.id = p_payer_person_id;

        IF NOT FOUND
           OR v_payer_congregation_id IS NULL
           OR v_payer_congregation_id IS DISTINCT FROM v_event.congregation_id THEN
            RAISE EXCEPTION 'PAYER_CONGREGATION_MISMATCH';
        END IF;

        IF p_payer_name_snapshot IS NOT NULL THEN
            IF pg_catalog.btrim(p_payer_name_snapshot) = '' THEN
                RAISE EXCEPTION 'INVALID_PAYER_NAME';
            END IF;
            IF pg_catalog.btrim(p_payer_name_snapshot) IS DISTINCT FROM v_official_payer_name THEN
                RAISE EXCEPTION 'SNAPSHOT_PAYER_NAME_MISMATCH';
            END IF;
        END IF;

        v_final_payer_name := v_official_payer_name;
    ELSIF p_payer_name_snapshot IS NOT NULL THEN
        v_final_payer_name := pg_catalog.btrim(p_payer_name_snapshot);
        IF v_final_payer_name = '' THEN
            RAISE EXCEPTION 'INVALID_PAYER_NAME';
        END IF;
    ELSE
        v_final_payer_name := NULL;
    END IF;

    v_clean_notes := NULLIF(pg_catalog.btrim(COALESCE(p_notes, '')), '');

    -- 5. Ordem canônica de locks — Passos 3 e 4: `event_passengers` e `passenger_days`
    -- da passagem (`ORDER BY id FOR UPDATE`) quando houver destinações a validar/inserir.
    IF v_allocations_known AND v_arr_len > 0 THEN
        PERFORM 1
           FROM public.event_passengers AS ep
           JOIN public.passage_passengers AS pp ON pp.event_passenger_id = ep.id
          WHERE pp.passage_id = v_passage.id
          ORDER BY ep.id
            FOR UPDATE OF ep;

        PERFORM 1
           FROM public.passenger_days AS pd
           JOIN public.passage_passengers AS pp ON pp.event_passenger_id = pd.event_passenger_id
          WHERE pp.passage_id = v_passage.id
          ORDER BY pd.id
            FOR UPDATE OF pd;

        FOR v_idx IN 0 .. (v_arr_len - 1) LOOP
            v_item := v_allocs_json -> v_idx;

            IF v_item IS NULL OR pg_catalog.jsonb_typeof(v_item) <> 'object' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;

            IF NOT (v_item ? 'amount_cents')
               OR pg_catalog.jsonb_typeof(v_item -> 'amount_cents') <> 'number' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATION_AMOUNT';
            END IF;

            v_amount_numeric := (v_item ->> 'amount_cents')::NUMERIC;
            IF v_amount_numeric <= 0
               OR v_amount_numeric <> pg_catalog.trunc(v_amount_numeric)
               OR v_amount_numeric > 2147483647 THEN
                RAISE EXCEPTION 'INVALID_ALLOCATION_AMOUNT';
            END IF;
            v_item_amount_cents := v_amount_numeric::INTEGER;

            v_pd_id := NULL;
            v_req_pax_id := NULL;
            v_req_day_id := NULL;

            IF (v_item ? 'passenger_day_id')
               AND pg_catalog.jsonb_typeof(v_item -> 'passenger_day_id') <> 'null' THEN
                IF pg_catalog.jsonb_typeof(v_item -> 'passenger_day_id') <> 'string' THEN
                    RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
                END IF;
                v_pd_id := public.try_parse_uuid(v_item ->> 'passenger_day_id');
                IF v_pd_id IS NULL THEN
                    RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
                END IF;
            END IF;

            IF (v_item ? 'passenger_id')
               AND pg_catalog.jsonb_typeof(v_item -> 'passenger_id') <> 'null' THEN
                IF pg_catalog.jsonb_typeof(v_item -> 'passenger_id') <> 'string' THEN
                    RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
                END IF;
                v_req_pax_id := public.try_parse_uuid(v_item ->> 'passenger_id');
                IF v_req_pax_id IS NULL THEN
                    RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
                END IF;
            ELSIF (v_item ? 'event_passenger_id')
               AND pg_catalog.jsonb_typeof(v_item -> 'event_passenger_id') <> 'null' THEN
                IF pg_catalog.jsonb_typeof(v_item -> 'event_passenger_id') <> 'string' THEN
                    RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
                END IF;
                v_req_pax_id := public.try_parse_uuid(v_item ->> 'event_passenger_id');
                IF v_req_pax_id IS NULL THEN
                    RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
                END IF;
            END IF;

            IF (v_item ? 'day_id')
               AND pg_catalog.jsonb_typeof(v_item -> 'day_id') <> 'null' THEN
                IF pg_catalog.jsonb_typeof(v_item -> 'day_id') <> 'string' THEN
                    RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
                END IF;
                v_req_day_id := public.try_parse_uuid(v_item ->> 'day_id');
                IF v_req_day_id IS NULL THEN
                    RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
                END IF;
            ELSIF (v_item ? 'event_day_id')
               AND pg_catalog.jsonb_typeof(v_item -> 'event_day_id') <> 'null' THEN
                IF pg_catalog.jsonb_typeof(v_item -> 'event_day_id') <> 'string' THEN
                    RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
                END IF;
                v_req_day_id := public.try_parse_uuid(v_item ->> 'event_day_id');
                IF v_req_day_id IS NULL THEN
                    RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
                END IF;
            END IF;

            IF v_pd_id IS NULL THEN
                IF v_req_pax_id IS NULL OR v_req_day_id IS NULL THEN
                    RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
                END IF;

                SELECT pd.id
                  INTO v_pd_id
                  FROM public.passenger_days AS pd
                 WHERE pd.event_passenger_id = v_req_pax_id
                   AND pd.event_day_id = v_req_day_id;

                IF v_pd_id IS NULL THEN
                    RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
                END IF;
            END IF;

            IF v_pd_id = ANY(v_norm_pd_ids) THEN
                RAISE EXCEPTION 'DUPLICATE_ALLOCATION_TARGET';
            END IF;

            SELECT pd.event_passenger_id,
                   pd.event_day_id,
                   ep.event_id,
                   ed.event_id,
                   pg_catalog.btrim(ep.full_name_snapshot),
                   ep.category,
                   ep.birth_date_snapshot,
                   ep.status,
                   ed.event_date
              INTO v_ep_id,
                   v_ed_id,
                   v_pax_event_id,
                   v_day_event_id,
                   v_official_pax_name,
                   v_pax_category,
                   v_pax_birth_date,
                   v_pax_status,
                   v_official_event_date
              FROM public.passenger_days AS pd
              JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
              JOIN public.event_days AS ed ON ed.id = pd.event_day_id
             WHERE pd.id = v_pd_id;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
            END IF;

            IF (v_req_pax_id IS NOT NULL AND v_req_pax_id IS DISTINCT FROM v_ep_id)
               OR (v_req_day_id IS NOT NULL AND v_req_day_id IS DISTINCT FROM v_ed_id)
               OR v_pax_event_id IS DISTINCT FROM v_event.id
               OR v_day_event_id IS DISTINCT FROM v_event.id THEN
                RAISE EXCEPTION 'PASSENGER_DAY_EVENT_MISMATCH';
            END IF;

            IF NOT EXISTS (
                SELECT 1
                  FROM public.passage_passengers AS pp
                 WHERE pp.passage_id = v_passage.id
                   AND pp.event_passenger_id = v_ep_id
            ) THEN
                RAISE EXCEPTION 'PAYMENT_ALLOCATION_PASSAGE_MISMATCH';
            END IF;

            IF v_pax_status <> 'ACTIVE'::public.passenger_status THEN
                RAISE EXCEPTION 'PASSENGER_INACTIVE';
            END IF;

            IF NOT public.is_paying_passenger(
                v_pax_category,
                v_pax_birth_date,
                v_event.start_date,
                v_event.minimum_paying_age
            ) THEN
                RAISE EXCEPTION 'NON_PAYING_PASSENGER_CANNOT_RECEIVE_ALLOCATION';
            END IF;

            IF v_official_pax_name IS NULL OR v_official_pax_name = '' THEN
                RAISE EXCEPTION 'INVALID_PASSENGER_OFFICIAL_NAME';
            END IF;

            IF (v_item ? 'passenger_name_snapshot')
               AND pg_catalog.jsonb_typeof(v_item -> 'passenger_name_snapshot') <> 'null' THEN
                IF pg_catalog.jsonb_typeof(v_item -> 'passenger_name_snapshot') <> 'string' THEN
                    RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
                END IF;
                v_input_pax_name := pg_catalog.btrim(v_item ->> 'passenger_name_snapshot');
                IF v_input_pax_name IS DISTINCT FROM v_official_pax_name THEN
                    RAISE EXCEPTION 'SNAPSHOT_PASSENGER_NAME_MISMATCH';
                END IF;
            END IF;

            IF (v_item ? 'event_date_snapshot')
               AND pg_catalog.jsonb_typeof(v_item -> 'event_date_snapshot') <> 'null' THEN
                IF pg_catalog.jsonb_typeof(v_item -> 'event_date_snapshot') <> 'string' THEN
                    RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
                END IF;
                BEGIN
                    v_input_event_date := (v_item ->> 'event_date_snapshot')::DATE;
                EXCEPTION WHEN OTHERS THEN
                    RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
                END;
                IF v_input_event_date IS DISTINCT FROM v_official_event_date THEN
                    RAISE EXCEPTION 'SNAPSHOT_EVENT_DATE_MISMATCH';
                END IF;
            END IF;

            SELECT COALESCE(pg_catalog.sum(pa.amount_cents), 0)::BIGINT
              INTO v_existing_day_sum
              FROM public.payment_allocations AS pa
              JOIN public.payments AS py ON py.id = pa.payment_id
             WHERE pa.passenger_day_id = v_pd_id
               AND py.status = 'ACTIVE'::public.payment_status;

            IF (v_existing_day_sum + v_item_amount_cents) > v_event.daily_fare_cents THEN
                RAISE EXCEPTION 'PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE';
            END IF;

            v_total_alloc_cents := v_total_alloc_cents + v_item_amount_cents;
            IF v_total_alloc_cents > p_amount_cents THEN
                RAISE EXCEPTION 'PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT';
            END IF;

            v_norm_pd_ids := pg_catalog.array_append(v_norm_pd_ids, v_pd_id);
            v_norm_amounts := pg_catalog.array_append(v_norm_amounts, v_item_amount_cents);
            v_norm_names := pg_catalog.array_append(v_norm_names, v_official_pax_name);
            v_norm_dates := pg_catalog.array_append(v_norm_dates, v_official_event_date);
        END LOOP;
    END IF;

    -- 6. Inserção atômica em `public.payments` (Passo 5) e `public.payment_allocations` (Passo 6)
    INSERT INTO public.payments (
        passage_id,
        amount_cents,
        payment_method,
        paid_at,
        registered_by,
        notes,
        allocations_known,
        payment_date,
        payer_person_id,
        payer_name_snapshot,
        status
    ) VALUES (
        v_passage.id,
        p_amount_cents,
        p_payment_method,
        pg_catalog.now(),
        v_uid,
        v_clean_notes,
        v_allocations_known,
        p_payment_date,
        p_payer_person_id,
        v_final_payer_name,
        'ACTIVE'::public.payment_status
    )
    RETURNING id INTO v_payment_id;

    IF v_allocations_known AND v_arr_len > 0 THEN
        FOR v_idx IN 1 .. v_arr_len LOOP
            INSERT INTO public.payment_allocations (
                payment_id,
                passenger_day_id,
                amount_cents,
                passenger_name_snapshot,
                event_date_snapshot,
                created_by
            ) VALUES (
                v_payment_id,
                v_norm_pd_ids[v_idx],
                v_norm_amounts[v_idx],
                v_norm_names[v_idx],
                v_norm_dates[v_idx],
                v_uid
            );
        END LOOP;
    END IF;

    v_actor_role := CASE
        WHEN v_is_admin THEN 'ADMIN'
        WHEN v_is_coordinator THEN 'COORDINATOR'
        ELSE 'AUTHORIZED'
    END;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        after_data,
        metadata
    ) VALUES (
        v_event.congregation_id,
        v_event.id,
        v_uid,
        v_actor_role,
        'RECORD_PAYMENT',
        'payments',
        v_payment_id,
        pg_catalog.jsonb_build_object(
            'amount_cents', p_amount_cents,
            'method', p_payment_method,
            'allocations_known', v_allocations_known,
            'allocated_cents', v_total_alloc_cents,
            'allocations_count', v_arr_len,
            'payment_date', p_payment_date,
            'payer_person_id', p_payer_person_id
        ),
        pg_catalog.jsonb_build_object(
            'passage_id', v_passage.id,
            'buyer_name', v_passage.buyer_name_snapshot
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'payment_id', v_payment_id,
        'allocations_known', v_allocations_known,
        'allocations_count', v_arr_len
    );
END;
$$;

REVOKE ALL ON FUNCTION public.record_payment(
    UUID,
    INTEGER,
    public.payment_method,
    TEXT,
    DATE,
    UUID,
    TEXT,
    BOOLEAN,
    JSONB
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.record_payment(
    UUID,
    INTEGER,
    public.payment_method,
    TEXT,
    DATE,
    UUID,
    TEXT,
    BOOLEAN,
    JSONB
) TO authenticated, service_role;


-- ---------------------------------------------------------------------
-- 2. `public.reconcile_payment_allocations` — reconciliação segura de
--    pagamentos legados (`allocations_known = false -> true`) e ajuste/
--    complementação de destinações de pagamentos `ACTIVE`
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.reconcile_payment_allocations(
    p_payment_id UUID,
    p_allocations JSONB
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_passage_id UUID;
    v_passage public.passages%ROWTYPE;
    v_event public.events%ROWTYPE;
    v_payment public.payments%ROWTYPE;
    v_is_admin BOOLEAN := false;
    v_is_coordinator BOOLEAN := false;
    v_actor_role TEXT;

    v_arr_len INTEGER := 0;
    v_idx INTEGER;
    v_item JSONB;
    v_amount_numeric NUMERIC;
    v_item_amount_cents INTEGER;
    v_pd_id UUID;
    v_req_pax_id UUID;
    v_req_day_id UUID;

    v_ep_id UUID;
    v_ed_id UUID;
    v_pax_event_id UUID;
    v_day_event_id UUID;
    v_official_pax_name TEXT;
    v_pax_category public.passenger_category;
    v_pax_birth_date DATE;
    v_pax_status public.passenger_status;
    v_official_event_date DATE;
    v_input_pax_name TEXT;
    v_input_event_date DATE;
    v_other_active_day_sum BIGINT := 0;

    v_norm_pd_ids UUID[] := ARRAY[]::UUID[];
    v_norm_amounts INTEGER[] := ARRAY[]::INTEGER[];
    v_norm_names TEXT[] := ARRAY[]::TEXT[];
    v_norm_dates DATE[] := ARRAY[]::DATE[];
    v_norm_existing_ids UUID[] := ARRAY[]::UUID[];
    v_norm_existing_amounts INTEGER[] := ARRAY[]::INTEGER[];
    v_existing_alloc_id UUID;
    v_existing_alloc_amt INTEGER;
    v_total_alloc_cents BIGINT := 0;
    v_before_alloc_sum BIGINT := 0;
    v_before_alloc_count INTEGER := 0;

    v_cov_rec RECORD;
    v_new_day_amt BIGINT := 0;
    v_other_legacy_sum BIGINT := 0;
    v_total_uncovered_active_vehicle_cents BIGINT := 0;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_payment_id IS NULL THEN
        RAISE EXCEPTION 'PAYMENT_NOT_FOUND';
    END IF;

    -- Resolução inicial somente da FK imutável `passage_id` para travar a passagem primeiro
    SELECT py.passage_id
      INTO v_passage_id
      FROM public.payments AS py
     WHERE py.id = p_payment_id;

    IF NOT FOUND OR v_passage_id IS NULL THEN
        RAISE EXCEPTION 'PAYMENT_NOT_FOUND';
    END IF;

    -- 1. Ordem canônica de locks — Passo 1: `public.passages FOR UPDATE`
    SELECT *
      INTO v_passage
      FROM public.passages AS p
     WHERE p.id = v_passage_id
     FOR UPDATE;

    IF v_passage.id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    -- 2. Ordem canônica de locks — Passo 2: `public.events FOR SHARE`
    SELECT *
      INTO v_event
      FROM public.events AS e
     WHERE e.id = v_passage.event_id
     FOR SHARE;

    IF v_event.id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    -- 3. Autorização canônica fail-closed
    v_is_admin := public.is_environment_admin(v_event.congregation_id);
    v_is_coordinator := public.is_event_coordinator(v_event.id);

    IF NOT v_is_admin
       AND NOT v_is_coordinator
       AND NOT public.has_event_permission(v_event.id, 'manage_payments') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_allocations IS NULL OR pg_catalog.jsonb_typeof(p_allocations) <> 'array' THEN
        RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
    END IF;

    IF v_event.status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    IF v_passage.status <> 'ACTIVE'::public.passage_status THEN
        RAISE EXCEPTION 'PASSAGE_NOT_ACTIVE';
    END IF;

    -- 4. Ordem canônica de locks — Passos 3, 4 e 5 (`event_passengers`, `passenger_days`, `payments`)
    PERFORM 1
       FROM public.event_passengers AS ep
       JOIN public.passage_passengers AS pp ON pp.event_passenger_id = ep.id
      WHERE pp.passage_id = v_passage.id
      ORDER BY ep.id
        FOR UPDATE OF ep;

    PERFORM 1
       FROM public.passenger_days AS pd
       JOIN public.passage_passengers AS pp ON pp.event_passenger_id = pd.event_passenger_id
      WHERE pp.passage_id = v_passage.id
      ORDER BY pd.id
        FOR UPDATE OF pd;

    SELECT *
      INTO v_payment
      FROM public.payments AS py
     WHERE py.id = p_payment_id
     FOR UPDATE;

    IF v_payment.id IS NULL THEN
        RAISE EXCEPTION 'PAYMENT_NOT_FOUND';
    END IF;

    IF v_payment.status <> 'ACTIVE'::public.payment_status THEN
        RAISE EXCEPTION 'VOIDED_PAYMENT_CANNOT_RECEIVE_ALLOCATIONS';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER,
           COALESCE(pg_catalog.sum(pa.amount_cents), 0)::BIGINT
      INTO v_before_alloc_count, v_before_alloc_sum
      FROM public.payment_allocations AS pa
     WHERE pa.payment_id = v_payment.id;

    v_arr_len := pg_catalog.jsonb_array_length(p_allocations);

    -- 5. Validação integral do payload `p_allocations`
    FOR v_idx IN 0 .. (v_arr_len - 1) LOOP
        v_item := p_allocations -> v_idx;

        IF v_item IS NULL OR pg_catalog.jsonb_typeof(v_item) <> 'object' THEN
            RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
        END IF;

        IF NOT (v_item ? 'amount_cents')
           OR pg_catalog.jsonb_typeof(v_item -> 'amount_cents') <> 'number' THEN
            RAISE EXCEPTION 'INVALID_ALLOCATION_AMOUNT';
        END IF;

        v_amount_numeric := (v_item ->> 'amount_cents')::NUMERIC;
        IF v_amount_numeric <= 0
           OR v_amount_numeric <> pg_catalog.trunc(v_amount_numeric)
           OR v_amount_numeric > 2147483647 THEN
            RAISE EXCEPTION 'INVALID_ALLOCATION_AMOUNT';
        END IF;
        v_item_amount_cents := v_amount_numeric::INTEGER;

        v_pd_id := NULL;
        v_req_pax_id := NULL;
        v_req_day_id := NULL;

        IF (v_item ? 'passenger_day_id')
           AND pg_catalog.jsonb_typeof(v_item -> 'passenger_day_id') <> 'null' THEN
            IF pg_catalog.jsonb_typeof(v_item -> 'passenger_day_id') <> 'string' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;
            v_pd_id := public.try_parse_uuid(v_item ->> 'passenger_day_id');
            IF v_pd_id IS NULL THEN
                RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
            END IF;
        END IF;

        IF (v_item ? 'passenger_id')
           AND pg_catalog.jsonb_typeof(v_item -> 'passenger_id') <> 'null' THEN
            IF pg_catalog.jsonb_typeof(v_item -> 'passenger_id') <> 'string' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;
            v_req_pax_id := public.try_parse_uuid(v_item ->> 'passenger_id');
            IF v_req_pax_id IS NULL THEN
                RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
            END IF;
        ELSIF (v_item ? 'event_passenger_id')
           AND pg_catalog.jsonb_typeof(v_item -> 'event_passenger_id') <> 'null' THEN
            IF pg_catalog.jsonb_typeof(v_item -> 'event_passenger_id') <> 'string' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;
            v_req_pax_id := public.try_parse_uuid(v_item ->> 'event_passenger_id');
            IF v_req_pax_id IS NULL THEN
                RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
            END IF;
        END IF;

        IF (v_item ? 'day_id')
           AND pg_catalog.jsonb_typeof(v_item -> 'day_id') <> 'null' THEN
            IF pg_catalog.jsonb_typeof(v_item -> 'day_id') <> 'string' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;
            v_req_day_id := public.try_parse_uuid(v_item ->> 'day_id');
            IF v_req_day_id IS NULL THEN
                RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
            END IF;
        ELSIF (v_item ? 'event_day_id')
           AND pg_catalog.jsonb_typeof(v_item -> 'event_day_id') <> 'null' THEN
            IF pg_catalog.jsonb_typeof(v_item -> 'event_day_id') <> 'string' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;
            v_req_day_id := public.try_parse_uuid(v_item ->> 'event_day_id');
            IF v_req_day_id IS NULL THEN
                RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
            END IF;
        END IF;

        IF v_pd_id IS NULL THEN
            IF v_req_pax_id IS NULL OR v_req_day_id IS NULL THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;

            SELECT pd.id
              INTO v_pd_id
              FROM public.passenger_days AS pd
             WHERE pd.event_passenger_id = v_req_pax_id
               AND pd.event_day_id = v_req_day_id;

            IF v_pd_id IS NULL THEN
                RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
            END IF;
        END IF;

        IF v_pd_id = ANY(v_norm_pd_ids) THEN
            RAISE EXCEPTION 'DUPLICATE_ALLOCATION_TARGET';
        END IF;

        SELECT pd.event_passenger_id,
               pd.event_day_id,
               ep.event_id,
               ed.event_id,
               pg_catalog.btrim(ep.full_name_snapshot),
               ep.category,
               ep.birth_date_snapshot,
               ep.status,
               ed.event_date
          INTO v_ep_id,
               v_ed_id,
               v_pax_event_id,
               v_day_event_id,
               v_official_pax_name,
               v_pax_category,
               v_pax_birth_date,
               v_pax_status,
               v_official_event_date
          FROM public.passenger_days AS pd
          JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
          JOIN public.event_days AS ed ON ed.id = pd.event_day_id
         WHERE pd.id = v_pd_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
        END IF;

        IF (v_req_pax_id IS NOT NULL AND v_req_pax_id IS DISTINCT FROM v_ep_id)
           OR (v_req_day_id IS NOT NULL AND v_req_day_id IS DISTINCT FROM v_ed_id)
           OR v_pax_event_id IS DISTINCT FROM v_event.id
           OR v_day_event_id IS DISTINCT FROM v_event.id THEN
            RAISE EXCEPTION 'PASSENGER_DAY_EVENT_MISMATCH';
        END IF;

        IF NOT EXISTS (
            SELECT 1
              FROM public.passage_passengers AS pp
             WHERE pp.passage_id = v_passage.id
               AND pp.event_passenger_id = v_ep_id
        ) THEN
            RAISE EXCEPTION 'PAYMENT_ALLOCATION_PASSAGE_MISMATCH';
        END IF;

        IF v_pax_status <> 'ACTIVE'::public.passenger_status THEN
            RAISE EXCEPTION 'PASSENGER_INACTIVE';
        END IF;

        IF NOT public.is_paying_passenger(
            v_pax_category,
            v_pax_birth_date,
            v_event.start_date,
            v_event.minimum_paying_age
        ) THEN
            RAISE EXCEPTION 'NON_PAYING_PASSENGER_CANNOT_RECEIVE_ALLOCATION';
        END IF;

        IF v_official_pax_name IS NULL OR v_official_pax_name = '' THEN
            RAISE EXCEPTION 'INVALID_PASSENGER_OFFICIAL_NAME';
        END IF;

        IF (v_item ? 'passenger_name_snapshot')
           AND pg_catalog.jsonb_typeof(v_item -> 'passenger_name_snapshot') <> 'null' THEN
            IF pg_catalog.jsonb_typeof(v_item -> 'passenger_name_snapshot') <> 'string' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;
            v_input_pax_name := pg_catalog.btrim(v_item ->> 'passenger_name_snapshot');
            IF v_input_pax_name IS DISTINCT FROM v_official_pax_name THEN
                RAISE EXCEPTION 'SNAPSHOT_PASSENGER_NAME_MISMATCH';
            END IF;
        END IF;

        IF (v_item ? 'event_date_snapshot')
           AND pg_catalog.jsonb_typeof(v_item -> 'event_date_snapshot') <> 'null' THEN
            IF pg_catalog.jsonb_typeof(v_item -> 'event_date_snapshot') <> 'string' THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END IF;
            BEGIN
                v_input_event_date := (v_item ->> 'event_date_snapshot')::DATE;
            EXCEPTION WHEN OTHERS THEN
                RAISE EXCEPTION 'INVALID_ALLOCATIONS_PAYLOAD';
            END;
            IF v_input_event_date IS DISTINCT FROM v_official_event_date THEN
                RAISE EXCEPTION 'SNAPSHOT_EVENT_DATE_MISMATCH';
            END IF;
        END IF;

        SELECT COALESCE(pg_catalog.sum(pa.amount_cents), 0)::BIGINT
          INTO v_other_active_day_sum
          FROM public.payment_allocations AS pa
          JOIN public.payments AS py ON py.id = pa.payment_id
         WHERE pa.passenger_day_id = v_pd_id
           AND py.status = 'ACTIVE'::public.payment_status
           AND py.id <> v_payment.id;

        IF (v_other_active_day_sum + v_item_amount_cents) > v_event.daily_fare_cents THEN
            RAISE EXCEPTION 'PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE';
        END IF;

        SELECT pa.id, pa.amount_cents
          INTO v_existing_alloc_id, v_existing_alloc_amt
          FROM public.payment_allocations AS pa
         WHERE pa.payment_id = v_payment.id
           AND pa.passenger_day_id = v_pd_id;

        IF NOT FOUND THEN
            v_existing_alloc_id := NULL;
            v_existing_alloc_amt := 0;
        END IF;

        v_total_alloc_cents := v_total_alloc_cents + v_item_amount_cents;
        IF v_total_alloc_cents > v_payment.amount_cents THEN
            RAISE EXCEPTION 'PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT';
        END IF;

        v_norm_pd_ids := pg_catalog.array_append(v_norm_pd_ids, v_pd_id);
        v_norm_amounts := pg_catalog.array_append(v_norm_amounts, v_item_amount_cents);
        v_norm_names := pg_catalog.array_append(v_norm_names, v_official_pax_name);
        v_norm_dates := pg_catalog.array_append(v_norm_dates, v_official_event_date);
        v_norm_existing_ids := pg_catalog.array_append(v_norm_existing_ids, v_existing_alloc_id);
        v_norm_existing_amounts := pg_catalog.array_append(v_norm_existing_amounts, v_existing_alloc_amt);
    END LOOP;

    -- 6. Preservação de rateios existentes (E.1B.2 I1 proíbe exclusão física):
    --    se já existia linha para um `passenger_day_id` neste pagamento, ela não
    --    pode ser omitida na reconciliação (remoção exige estorno via `void_payment`).
    IF EXISTS (
        SELECT 1
          FROM public.payment_allocations AS pa
         WHERE pa.payment_id = v_payment.id
           AND NOT (pa.passenger_day_id = ANY(v_norm_pd_ids))
    ) THEN
        RAISE EXCEPTION 'CANNOT_REMOVE_EXISTING_PAYMENT_ALLOCATION';
    END IF;

    -- 7. Proteção de cobertura financeira das alocações ativas de veículos
    IF v_event.daily_fare_cents > 0 THEN
        PERFORM 1
           FROM public.passenger_allocations AS va
           JOIN public.passenger_days AS pd ON pd.id = va.passenger_day_id
           JOIN public.passage_passengers AS pp ON pp.event_passenger_id = pd.event_passenger_id
          WHERE pp.passage_id = v_passage.id
            AND va.status = 'ACTIVE'::public.allocation_status
          ORDER BY va.id
            FOR SHARE OF va;

        SELECT COALESCE(pg_catalog.sum(py.amount_cents), 0)::BIGINT
          INTO v_other_legacy_sum
          FROM public.payments AS py
         WHERE py.passage_id = v_passage.id
           AND py.status = 'ACTIVE'::public.payment_status
           AND NOT py.allocations_known
           AND py.id <> v_payment.id;

        FOR v_cov_rec IN
            SELECT pd.id AS passenger_day_id,
                   COALESCE((
                       SELECT pg_catalog.sum(pa.amount_cents)
                         FROM public.payment_allocations AS pa
                         JOIN public.payments AS py ON py.id = pa.payment_id
                        WHERE pa.passenger_day_id = pd.id
                          AND py.status = 'ACTIVE'::public.payment_status
                          AND py.id <> v_payment.id
                   ), 0)::BIGINT AS other_explicit_cents,
                   COALESCE((
                       SELECT pa.amount_cents
                         FROM public.payment_allocations AS pa
                        WHERE pa.payment_id = v_payment.id
                          AND pa.passenger_day_id = pd.id
                   ), 0)::BIGINT AS old_this_cents
              FROM public.passenger_days AS pd
              JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
              JOIN public.passage_passengers AS pp ON pp.event_passenger_id = ep.id
             WHERE pp.passage_id = v_passage.id
               AND ep.status = 'ACTIVE'::public.passenger_status
               AND public.is_paying_passenger(
                   ep.category,
                   ep.birth_date_snapshot,
                   v_event.start_date,
                   v_event.minimum_paying_age
               )
               AND EXISTS (
                   SELECT 1
                     FROM public.passenger_allocations AS va
                    WHERE va.passenger_day_id = pd.id
                      AND va.status = 'ACTIVE'::public.allocation_status
               )
        LOOP
            v_new_day_amt := 0;
            IF v_arr_len > 0 THEN
                FOR v_idx IN 1 .. v_arr_len LOOP
                    IF v_norm_pd_ids[v_idx] = v_cov_rec.passenger_day_id THEN
                        v_new_day_amt := v_norm_amounts[v_idx];
                        EXIT;
                    END IF;
                END LOOP;
            END IF;

            -- Se o pagamento reduziu sua destinação neste passenger_day alocado
            -- deixando-o abaixo da diária, bloquear imediatamente.
            IF v_new_day_amt < v_cov_rec.old_this_cents
               AND (v_cov_rec.other_explicit_cents + v_new_day_amt) < v_event.daily_fare_cents THEN
                RAISE EXCEPTION 'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE';
            END IF;

            IF (v_cov_rec.other_explicit_cents + v_new_day_amt) < v_event.daily_fare_cents THEN
                v_total_uncovered_active_vehicle_cents :=
                    v_total_uncovered_active_vehicle_cents
                    + (v_event.daily_fare_cents - (v_cov_rec.other_explicit_cents + v_new_day_amt));
            END IF;
        END LOOP;

        -- Se este pagamento era legado (`allocations_known = false`) e ao ser
        -- reconciliado deixou dias alocados em veículo sem cobertura suficiente
        -- nos demais pagamentos legados ativos, bloquear.
        IF NOT v_payment.allocations_known
           AND v_total_uncovered_active_vehicle_cents > v_other_legacy_sum THEN
            RAISE EXCEPTION 'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE';
        END IF;
    END IF;

    -- 8. Persistência ordenada:
    --    a) Marca `allocations_known = true` se estava `false`;
    --    b) Aplica primeiro reduções de `amount_cents` (libera margem no pagamento);
    --    c) Aplica aumentos de `amount_cents`;
    --    d) Insere novas destinações.
    IF NOT v_payment.allocations_known THEN
        UPDATE public.payments
           SET allocations_known = true
         WHERE id = v_payment.id;
    END IF;

    IF v_arr_len > 0 THEN
        FOR v_idx IN 1 .. v_arr_len LOOP
            IF v_norm_existing_ids[v_idx] IS NOT NULL
               AND v_norm_amounts[v_idx] < v_norm_existing_amounts[v_idx] THEN
                UPDATE public.payment_allocations
                   SET amount_cents = v_norm_amounts[v_idx]
                 WHERE id = v_norm_existing_ids[v_idx];
            END IF;
        END LOOP;

        FOR v_idx IN 1 .. v_arr_len LOOP
            IF v_norm_existing_ids[v_idx] IS NOT NULL
               AND v_norm_amounts[v_idx] > v_norm_existing_amounts[v_idx] THEN
                UPDATE public.payment_allocations
                   SET amount_cents = v_norm_amounts[v_idx]
                 WHERE id = v_norm_existing_ids[v_idx];
            END IF;
        END LOOP;

        FOR v_idx IN 1 .. v_arr_len LOOP
            IF v_norm_existing_ids[v_idx] IS NULL THEN
                INSERT INTO public.payment_allocations (
                    payment_id,
                    passenger_day_id,
                    amount_cents,
                    passenger_name_snapshot,
                    event_date_snapshot,
                    created_by
                ) VALUES (
                    v_payment.id,
                    v_norm_pd_ids[v_idx],
                    v_norm_amounts[v_idx],
                    v_norm_names[v_idx],
                    v_norm_dates[v_idx],
                    v_uid
                );
            END IF;
        END LOOP;
    END IF;

    v_actor_role := CASE
        WHEN v_is_admin THEN 'ADMIN'
        WHEN v_is_coordinator THEN 'COORDINATOR'
        ELSE 'AUTHORIZED'
    END;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        before_data,
        after_data,
        metadata
    ) VALUES (
        v_event.congregation_id,
        v_event.id,
        v_uid,
        v_actor_role,
        'RECONCILE_PAYMENT_ALLOCATIONS',
        'payments',
        v_payment.id,
        pg_catalog.jsonb_build_object(
            'allocations_known', v_payment.allocations_known,
            'allocations_count', v_before_alloc_count,
            'allocated_cents', v_before_alloc_sum
        ),
        pg_catalog.jsonb_build_object(
            'allocations_known', true,
            'allocations_count', v_arr_len,
            'allocated_cents', v_total_alloc_cents
        ),
        pg_catalog.jsonb_build_object(
            'passage_id', v_passage.id
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'payment_id', v_payment.id,
        'allocations_known', true,
        'allocations_count', v_arr_len
    );
END;
$$;

REVOKE ALL ON FUNCTION public.reconcile_payment_allocations(UUID, JSONB)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.reconcile_payment_allocations(UUID, JSONB)
    TO authenticated, service_role;


-- ---------------------------------------------------------------------
-- 3. `public.void_payment` — estorno lógico preservando pagamentos,
--    rateios históricos e comprovantes, com guarda de cobertura de
--    alocações ativas de veículos
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.void_payment(
    p_payment_id UUID,
    p_reason TEXT
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_clean_reason TEXT;
    v_passage_id UUID;
    v_passage public.passages%ROWTYPE;
    v_event public.events%ROWTYPE;
    v_payment public.payments%ROWTYPE;
    v_is_admin BOOLEAN := false;
    v_is_coordinator BOOLEAN := false;
    v_actor_role TEXT;
    v_now TIMESTAMPTZ := pg_catalog.now();

    v_other_legacy_sum BIGINT := 0;
    v_uncovered_vehicle_cents BIGINT := 0;
    v_preserved_allocs INTEGER := 0;
    v_preserved_receipts INTEGER := 0;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_payment_id IS NULL THEN
        RAISE EXCEPTION 'PAYMENT_NOT_FOUND';
    END IF;

    -- Resolução inicial somente da FK imutável `passage_id` para adquirir `passages FOR UPDATE` primeiro
    SELECT py.passage_id
      INTO v_passage_id
      FROM public.payments AS py
     WHERE py.id = p_payment_id;

    IF NOT FOUND OR v_passage_id IS NULL THEN
        RAISE EXCEPTION 'PAYMENT_NOT_FOUND';
    END IF;

    -- 1. Ordem canônica de locks — Passo 1: `public.passages FOR UPDATE`
    SELECT *
      INTO v_passage
      FROM public.passages AS p
     WHERE p.id = v_passage_id
     FOR UPDATE;

    IF v_passage.id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    -- 2. Ordem canônica de locks — Passo 2: `public.events FOR SHARE`
    SELECT *
      INTO v_event
      FROM public.events AS e
     WHERE e.id = v_passage.event_id
     FOR SHARE;

    IF v_event.id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    -- 3. Autorização canônica fail-closed
    v_is_admin := public.is_environment_admin(v_event.congregation_id);
    v_is_coordinator := public.is_event_coordinator(v_event.id);

    IF NOT v_is_admin
       AND NOT v_is_coordinator
       AND NOT public.has_event_permission(v_event.id, 'manage_payments') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    v_clean_reason := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
    IF v_clean_reason IS NULL THEN
        RAISE EXCEPTION 'VOID_REASON_REQUIRED';
    END IF;

    IF v_event.status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- 4. Ordem canônica de locks — Passos 3, 4 e 5 (`event_passengers`, `passenger_days`, `payments`)
    PERFORM 1
       FROM public.event_passengers AS ep
       JOIN public.passage_passengers AS pp ON pp.event_passenger_id = ep.id
      WHERE pp.passage_id = v_passage.id
      ORDER BY ep.id
        FOR UPDATE OF ep;

    PERFORM 1
       FROM public.passenger_days AS pd
       JOIN public.passage_passengers AS pp ON pp.event_passenger_id = pd.event_passenger_id
      WHERE pp.passage_id = v_passage.id
      ORDER BY pd.id
        FOR UPDATE OF pd;

    SELECT *
      INTO v_payment
      FROM public.payments AS py
     WHERE py.id = p_payment_id
     FOR UPDATE;

    IF v_payment.id IS NULL THEN
        RAISE EXCEPTION 'PAYMENT_NOT_FOUND';
    END IF;

    IF v_payment.status = 'VOIDED'::public.payment_status THEN
        RAISE EXCEPTION 'PAYMENT_ALREADY_VOIDED';
    END IF;

    -- 5. Proteção de cobertura financeira das alocações ativas de veículos (`passenger_allocations`)
    IF v_event.daily_fare_cents > 0 THEN
        PERFORM 1
           FROM public.passenger_allocations AS va
           JOIN public.passenger_days AS pd ON pd.id = va.passenger_day_id
           JOIN public.passage_passengers AS pp ON pp.event_passenger_id = pd.event_passenger_id
          WHERE pp.passage_id = v_passage.id
            AND va.status = 'ACTIVE'::public.allocation_status
          ORDER BY va.id
            FOR SHARE OF va;

        -- 5a. Se este pagamento possui destinação explícita para algum `passenger_day`
        --     de passageiro pagante ativo que tenha alocação ativa em veículo, e os
        --     demais pagamentos ACTIVE não cobrem a tarifa diária integral, bloquear.
        IF EXISTS (
            SELECT 1
              FROM public.payment_allocations AS pa_this
              JOIN public.passenger_days AS pd ON pd.id = pa_this.passenger_day_id
              JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
             WHERE pa_this.payment_id = v_payment.id
               AND ep.status = 'ACTIVE'::public.passenger_status
               AND public.is_paying_passenger(
                   ep.category,
                   ep.birth_date_snapshot,
                   v_event.start_date,
                   v_event.minimum_paying_age
               )
               AND EXISTS (
                   SELECT 1
                     FROM public.passenger_allocations AS va
                    WHERE va.passenger_day_id = pd.id
                      AND va.status = 'ACTIVE'::public.allocation_status
               )
               AND COALESCE((
                   SELECT pg_catalog.sum(pa_other.amount_cents)
                     FROM public.payment_allocations AS pa_other
                     JOIN public.payments AS py_other ON py_other.id = pa_other.payment_id
                    WHERE pa_other.passenger_day_id = pd.id
                      AND py_other.status = 'ACTIVE'::public.payment_status
                      AND py_other.id <> v_payment.id
               ), 0) < v_event.daily_fare_cents
        ) THEN
            RAISE EXCEPTION 'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE';
        END IF;

        -- 5b. Se este pagamento era legado (`allocations_known = false`), impedir
        --     que seu estorno deixe dias pagantes com alocação ativa em veículo
        --     descobertos em relação aos demais pagamentos legados ativos da passagem.
        IF NOT v_payment.allocations_known THEN
            SELECT COALESCE(pg_catalog.sum(
                GREATEST(
                    v_event.daily_fare_cents - COALESCE((
                        SELECT pg_catalog.sum(pa_other.amount_cents)
                          FROM public.payment_allocations AS pa_other
                          JOIN public.payments AS py_other ON py_other.id = pa_other.payment_id
                         WHERE pa_other.passenger_day_id = pd.id
                           AND py_other.status = 'ACTIVE'::public.payment_status
                           AND py_other.id <> v_payment.id
                    ), 0),
                    0
                )
            ), 0)::BIGINT
              INTO v_uncovered_vehicle_cents
              FROM public.passenger_days AS pd
              JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
              JOIN public.passage_passengers AS pp ON pp.event_passenger_id = ep.id
             WHERE pp.passage_id = v_passage.id
               AND ep.status = 'ACTIVE'::public.passenger_status
               AND public.is_paying_passenger(
                   ep.category,
                   ep.birth_date_snapshot,
                   v_event.start_date,
                   v_event.minimum_paying_age
               )
               AND EXISTS (
                   SELECT 1
                     FROM public.passenger_allocations AS va
                    WHERE va.passenger_day_id = pd.id
                      AND va.status = 'ACTIVE'::public.allocation_status
               );

            IF v_uncovered_vehicle_cents > 0 THEN
                SELECT COALESCE(pg_catalog.sum(py.amount_cents), 0)::BIGINT
                  INTO v_other_legacy_sum
                  FROM public.payments AS py
                 WHERE py.passage_id = v_passage.id
                   AND py.status = 'ACTIVE'::public.payment_status
                   AND NOT py.allocations_known
                   AND py.id <> v_payment.id;

                IF v_other_legacy_sum < v_uncovered_vehicle_cents THEN
                    RAISE EXCEPTION 'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE';
                END IF;
            END IF;
        END IF;
    END IF;

    -- 6. Estorno lógico (preserva integralmente `payments`, `payment_allocations` e `payment_receipts`)
    UPDATE public.payments
       SET status = 'VOIDED'::public.payment_status,
           voided_at = v_now,
           voided_by = v_uid,
           void_reason = v_clean_reason
     WHERE id = v_payment.id;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_preserved_allocs
      FROM public.payment_allocations AS pa
     WHERE pa.payment_id = v_payment.id;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_preserved_receipts
      FROM public.payment_receipts AS pr
     WHERE pr.payment_id = v_payment.id;

    v_actor_role := CASE
        WHEN v_is_admin THEN 'ADMIN'
        WHEN v_is_coordinator THEN 'COORDINATOR'
        ELSE 'AUTHORIZED'
    END;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        before_data,
        after_data,
        metadata
    ) VALUES (
        v_event.congregation_id,
        v_event.id,
        v_uid,
        v_actor_role,
        'VOID_PAYMENT',
        'payments',
        v_payment.id,
        pg_catalog.jsonb_build_object(
            'status', v_payment.status,
            'amount_cents', v_payment.amount_cents,
            'allocations_known', v_payment.allocations_known
        ),
        pg_catalog.jsonb_build_object(
            'status', 'VOIDED',
            'amount_cents', v_payment.amount_cents,
            'voided_at', v_now,
            'voided_by', v_uid,
            'void_reason', v_clean_reason
        ),
        pg_catalog.jsonb_build_object(
            'passage_id', v_passage.id,
            'preserved_allocations_count', v_preserved_allocs,
            'preserved_receipts_count', v_preserved_receipts
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'payment_id', v_payment.id,
        'status', 'VOIDED'
    );
END;
$$;

REVOKE ALL ON FUNCTION public.void_payment(UUID, TEXT)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.void_payment(UUID, TEXT)
    TO authenticated, service_role;
