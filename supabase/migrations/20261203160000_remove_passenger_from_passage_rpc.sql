-- =====================================================================
-- Fase B.2.8.2A: RPC transacional dedicada `public.remove_passenger_from_passage`
-- para remoção remota segura de um único passageiro de uma passagem existente.
--
-- Garantias:
-- 1. SECURITY DEFINER + SET search_path = '' + schemas explicitamente
--    qualificados + REVOKE ALL FROM PUBLIC, anon + GRANT EXECUTE apenas
--    para authenticated e service_role.
-- 2. Evento derivado exclusivamente da passagem no servidor (sem confiar em
--    event_id vindo do cliente).
-- 3. Autorização canônica: exige `public.is_event_coordinator(v_event_id)` ou
--    `public.has_event_permission(v_event_id, 'delete_passages')`.
-- 4. Ordem canônica estrita de locks anti-deadlock e anti-TOCTOU:
--      1) `public.passages FOR UPDATE`
--      2) `public.events FOR SHARE`
--      3) `public.event_passengers` da passagem `FOR UPDATE ORDER BY id`
--      4) `public.passenger_days` do passageiro `FOR UPDATE ORDER BY id`
--      5) checagens de dependências financeiras (`FOR SHARE`), operacionais,
--         equipe de veículo e COLOs dependentes.
-- 5. Proteção operacional integral: bloqueia último passageiro, responsável
--    por COLO ativo, capitão/ajudante em `vehicles` ou `event_staff`,
--    qualquer alocação (ativa ou histórica), qualquer check-in e qualquer
--    referência em `passenger_allocations.replacement_passenger_id`.
-- 6. Proteção financeira estrita (inteiro em centavos, sem ponto flutuante):
--    - Passageiro pagante ou COLO não-isento: bloqueia se existir qualquer
--      registro em `public.payments` para a passagem (sem `payment_allocations`
--      no schema remoto) e nunca permite `expected < received`.
--    - COLO isento: permitido mesmo com pagamentos na passagem, preservando
--      integralmente `payments`, `payment_receipts` e `total_paid_cents`.
-- 7. Remoção atômica explícita (`passage_passengers` -> `passenger_days` ->
--    `event_passengers`), preservando `public.people` e outros eventos, com
--    auditoria completa em `public.audit_logs` e retorno sem valores em reais.
-- =====================================================================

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
    PERFORM 1
    FROM public.payments py
    WHERE py.passage_id = p_passage_id
    FOR SHARE;

    SELECT EXISTS (
               SELECT 1
               FROM public.payments py
               WHERE py.passage_id = p_passage_id
           ),
           COALESCE(pg_catalog.sum(py.amount_cents), 0)::INTEGER
    INTO v_has_payments, v_received_cents
    FROM public.payments py
    WHERE py.passage_id = p_passage_id;

    v_is_paying := public.is_paying_passenger(
        v_target_pax.category,
        v_target_pax.birth_date_snapshot,
        v_event_start,
        v_min_age
    );

    -- Passageiro pagante e COLO não-isento seguem a mesma proteção:
    -- sem `payment_allocations` no schema remoto, qualquer pagamento da passagem
    -- é compartilhado/não-destinado e impede a remoção.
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
      AND ep.id <> p_passenger_id
      AND ep.status <> 'CANCELLED'::public.passenger_status;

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

COMMENT ON FUNCTION public.remove_passenger_from_passage(UUID, UUID) IS
    'Fase B.2.8.2A: remoção remota atômica e segura de um passageiro em passagem '
    'existente, com evento derivado da passagem, autorização canônica (coordenador '
    'ou delete_passages), ordem estrita de locks (passages FOR UPDATE -> events FOR SHARE '
    '-> event_passengers FOR UPDATE -> passenger_days FOR UPDATE), bloqueio de último '
    'passageiro, responsável de COLO, equipe de veículo, histórico operacional/substituição '
    'e proteção integral de pagamentos e comprovantes.';

REVOKE ALL ON FUNCTION public.remove_passenger_from_passage(UUID, UUID)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.remove_passenger_from_passage(UUID, UUID)
    TO authenticated, service_role;
