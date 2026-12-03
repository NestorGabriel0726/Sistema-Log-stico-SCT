-- =====================================================================
-- Fase B.2.8.3A: RPC transacional dedicada `public.delete_passage` para
-- exclusão remota segura de passagem integral + hardening de DELETE
-- direto em `public.payments` e `public.payment_receipts`.
--
-- Garantias da RPC `public.delete_passage(p_passage_id UUID)`:
-- 1. SECURITY DEFINER + SET search_path = '' + schemas explicitamente
--    qualificados + REVOKE ALL FROM PUBLIC, anon + GRANT EXECUTE apenas
--    para authenticated e service_role.
-- 2. Evento derivado exclusivamente da passagem no servidor (sem confiar
--    em event_id vindo do cliente).
-- 3. Autorização canônica antes de expor estado interno: exige
--    `public.is_event_coordinator(v_event_id)` (Admin do ambiente ou
--    Coordenador do evento) ou
--    `public.has_event_permission(v_event_id, 'delete_passages')`.
-- 4. Ordem canônica estrita de locks anti-deadlock e anti-TOCTOU:
--      1) `public.passages FOR UPDATE`
--      2) `public.events FOR SHARE`
--      3) `public.event_passengers` da passagem `FOR UPDATE ORDER BY id`
--      4) `public.passenger_days` dos passageiros da passagem `FOR UPDATE ORDER BY id`
--      5) `public.payments` da passagem `FOR SHARE`
-- 5. Proteção financeira integral: bloqueia a exclusão se existir
--    qualquer registro em `public.payments` ou `public.payment_receipts`
--    vinculado à passagem; nunca dispara CASCADE sobre dados financeiros
--    nem remove arquivos no Storage.
-- 6. Proteção operacional integral: bloqueia se qualquer passageiro da
--    passagem possuir alocação (ativa ou histórica, incluindo desistências
--    e realocações), check-in, referência como `replacement_passenger_id`,
--    vínculo de capitão/ajudante em `vehicles` ou `event_staff`, ou COLO
--    externo dependente.
-- 7. Remoção atômica explícita na ordem segura:
--      1) `public.passage_passengers`
--      2) `public.passenger_days` dos passageiros da passagem
--      3) `public.event_passengers` dependentes/COLO primeiro
--      4) `public.event_passengers` responsáveis/demais depois
--      5) `public.passages`
--    Preserva integralmente `public.people`, outros eventos e demais
--    passagens, com registro canônico em `public.audit_logs`.
--
-- Hardening financeiro (Seção 7):
-- - Remove policies de DELETE direto e revoga `DELETE` de `PUBLIC`,
--   `anon` e `authenticated` em `public.payments` e `public.payment_receipts`.
-- - Preserva `service_role`, `SELECT`/`INSERT`/`UPDATE` em `public.payments`,
--   `SELECT`/`INSERT` em `public.payment_receipts` e o bucket privado
--   `payment-receipts` (incluindo limpeza compensatória de upload falho).
-- =====================================================================

CREATE OR REPLACE FUNCTION public.delete_passage(
    p_passage_id UUID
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
    v_event_status public.event_status;
    v_passenger_ids UUID[] := ARRAY[]::UUID[];
    v_person_ids UUID[] := ARRAY[]::UUID[];
    v_passenger_count INTEGER := 0;
    v_colo_count INTEGER := 0;
    v_passengers_snapshot JSONB := '[]'::JSONB;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_passage_id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    -- 1. Ordem canônica de locks — Passo 1: `public.passages FOR UPDATE`
    -- Serializa contra `update_passage_group`, `add_colo_passenger`,
    -- `remove_passenger_from_passage` e qualquer `INSERT INTO public.payments`
    -- concorrente (FK `payments.passage_id -> passages(id)` exige `FOR KEY SHARE`).
    SELECT *
    INTO v_passage
    FROM public.passages
    WHERE id = p_passage_id
    FOR UPDATE;

    IF v_passage.id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    v_event_id := v_passage.event_id;

    -- Autorização canônica antes de expor estado interno da passagem ou evento.
    IF NOT public.is_event_coordinator(v_event_id)
       AND NOT public.has_event_permission(v_event_id, 'delete_passages') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF v_passage.status <> 'ACTIVE'::public.passage_status THEN
        RAISE EXCEPTION 'PASSAGE_NOT_ACTIVE';
    END IF;

    -- 2. Ordem canônica de locks — Passo 2: `public.events FOR SHARE`
    -- Impede arquivamento/conclusão concorrente do evento durante a operação.
    SELECT e.congregation_id,
           e.status
    INTO v_congregation_id,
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

    -- 3. Ordem canônica de locks — Passo 3: `public.event_passengers`
    -- vinculados à passagem `FOR UPDATE ORDER BY id` (evita deadlock e
    -- serializa contra `check_ins` e atualizações de passageiros).
    SELECT COALESCE(pg_catalog.array_agg(ep.id ORDER BY ep.id), ARRAY[]::UUID[]),
           COALESCE(pg_catalog.array_agg(DISTINCT ep.person_id), ARRAY[]::UUID[]),
           pg_catalog.count(ep.id)::INTEGER,
           pg_catalog.count(ep.id) FILTER (
               WHERE ep.responsible_passenger_id IS NOT NULL
                  OR ep.category = 'COLO'::public.passenger_category
           )::INTEGER
    INTO v_passenger_ids,
         v_person_ids,
         v_passenger_count,
         v_colo_count
    FROM (
        SELECT ep_inner.id,
               ep_inner.person_id,
               ep_inner.category,
               ep_inner.responsible_passenger_id
        FROM public.event_passengers ep_inner
        JOIN public.passage_passengers pp_inner
          ON pp_inner.event_passenger_id = ep_inner.id
        WHERE pp_inner.passage_id = p_passage_id
        ORDER BY ep_inner.id
        FOR UPDATE OF ep_inner
    ) ep;

    -- Validar que nenhum passageiro vinculado pertence a outro evento.
    IF v_passenger_count > 0 AND EXISTS (
        SELECT 1
        FROM public.event_passengers ep
        WHERE ep.id = ANY(v_passenger_ids)
          AND ep.event_id <> v_event_id
    ) THEN
        RAISE EXCEPTION 'PASSENGER_DOES_NOT_BELONG_TO_PASSAGE';
    END IF;

    -- Defesa em profundidade: impedir exclusão se algum passageiro estiver
    -- vinculado a mais de uma passagem.
    IF v_passenger_count > 0 AND EXISTS (
        SELECT 1
        FROM public.passage_passengers pp
        WHERE pp.event_passenger_id = ANY(v_passenger_ids)
          AND pp.passage_id <> p_passage_id
    ) THEN
        RAISE EXCEPTION 'PASSAGE_PASSENGER_SHARED_WITH_OTHER_PASSAGE';
    END IF;

    -- 4. Ordem canônica de locks — Passo 4: `public.passenger_days` dos
    -- passageiros da passagem `FOR UPDATE ORDER BY id` (serializa contra
    -- `allocate_passenger` e `relocate_passenger`, cuja FK exige
    -- `FOR KEY SHARE` em `passenger_days`, sem inverter lock com `vehicles`).
    IF v_passenger_count > 0 THEN
        PERFORM 1
        FROM public.passenger_days pd
        WHERE pd.event_passenger_id = ANY(v_passenger_ids)
        ORDER BY pd.id
        FOR UPDATE;
    END IF;

    -- 5. Proteções financeiras: bloquear se houver qualquer pagamento ou
    -- comprovante associado à passagem (sem acionar ON DELETE CASCADE nem
    -- tocar em arquivos do Storage).
    PERFORM 1
    FROM public.payments py
    WHERE py.passage_id = p_passage_id
    FOR SHARE;

    IF EXISTS (
        SELECT 1
        FROM public.payments py
        WHERE py.passage_id = p_passage_id
    ) OR EXISTS (
        SELECT 1
        FROM public.payment_receipts pr
        JOIN public.payments py
          ON py.id = pr.payment_id
        WHERE py.passage_id = p_passage_id
    ) THEN
        RAISE EXCEPTION 'PASSAGE_HAS_PAYMENTS';
    END IF;

    -- 6. Proteções operacionais e de integridade de vínculos.
    IF v_passenger_count > 0 THEN
        -- 6.1 Bloquear se existir COLO fora desta passagem dependendo de
        -- algum passageiro desta passagem (defesa em profundidade além da
        -- FK ON DELETE NO ACTION).
        IF EXISTS (
            SELECT 1
            FROM public.event_passengers c
            WHERE c.responsible_passenger_id = ANY(v_passenger_ids)
              AND NOT (c.id = ANY(v_passenger_ids))
        ) THEN
            RAISE EXCEPTION 'CANNOT_REMOVE_COLO_RESPONSIBLE';
        END IF;

        -- 6.2 Bloquear se qualquer passageiro estiver designado como
        -- capitão ou ajudante de veículo no evento.
        IF EXISTS (
            SELECT 1
            FROM public.vehicles v
            WHERE v.event_id = v_event_id
              AND (
                  v.operational_captain_person_id = ANY(v_person_ids)
                  OR v.operational_helper_person_id = ANY(v_person_ids)
              )
        ) OR EXISTS (
            SELECT 1
            FROM public.event_staff es
            WHERE es.event_id = v_event_id
              AND es.person_id = ANY(v_person_ids)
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

        -- 6.3 Bloquear se existir qualquer alocação (ativa ou histórica:
        -- desistência, realocação etc.), qualquer check-in ou referência
        -- como `replacement_passenger_id` (evita ON DELETE SET NULL silencioso).
        IF EXISTS (
            SELECT 1
            FROM public.passenger_days pd
            JOIN public.passenger_allocations pa
              ON pa.passenger_day_id = pd.id
            WHERE pd.event_passenger_id = ANY(v_passenger_ids)
        ) OR EXISTS (
            SELECT 1
            FROM public.check_ins ci
            WHERE ci.passenger_id = ANY(v_passenger_ids)
        ) OR EXISTS (
            SELECT 1
            FROM public.passenger_allocations pa_rep
            WHERE pa_rep.replacement_passenger_id = ANY(v_passenger_ids)
        ) THEN
            RAISE EXCEPTION 'PASSAGE_HAS_OPERATIONAL_RECORDS';
        END IF;

        -- Snapshot mínimo de auditoria dos passageiros antes da remoção
        -- (sem dados financeiros desnecessários).
        SELECT COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'event_passenger_id', ep.id,
                    'person_id', ep.person_id,
                    'full_name_snapshot', ep.full_name_snapshot,
                    'category', ep.category,
                    'status', ep.status,
                    'responsible_passenger_id', ep.responsible_passenger_id,
                    'day_ids', COALESCE(
                        (
                            SELECT pg_catalog.jsonb_agg(pd.event_day_id ORDER BY pd.id)
                            FROM public.passenger_days pd
                            WHERE pd.event_passenger_id = ep.id
                        ),
                        '[]'::JSONB
                    )
                )
                ORDER BY ep.id
            ),
            '[]'::JSONB
        )
        INTO v_passengers_snapshot
        FROM public.event_passengers ep
        WHERE ep.id = ANY(v_passenger_ids);
    END IF;

    -- 7. Remoção atômica explícita na ordem segura (sem depender de CASCADE):
    --    1) vínculos `passage_passengers`
    --    2) dias `passenger_days` dos passageiros removidos
    --    3) dependentes/COLOs em `event_passengers` (respeitando ON DELETE NO ACTION)
    --    4) responsáveis e demais passageiros em `event_passengers`
    --    5) passagem em `passages`
    --    Preserva integralmente `public.people`, outros eventos e demais passagens.
    DELETE FROM public.passage_passengers
    WHERE passage_id = p_passage_id;

    IF v_passenger_count > 0 THEN
        DELETE FROM public.passenger_days
        WHERE event_passenger_id = ANY(v_passenger_ids);

        DELETE FROM public.event_passengers
        WHERE id = ANY(v_passenger_ids)
          AND event_id = v_event_id
          AND (
              responsible_passenger_id IS NOT NULL
              OR category = 'COLO'::public.passenger_category
          );

        DELETE FROM public.event_passengers
        WHERE id = ANY(v_passenger_ids)
          AND event_id = v_event_id;
    END IF;

    DELETE FROM public.passages
    WHERE id = p_passage_id
      AND event_id = v_event_id;

    -- 8. Registro canônico em `public.audit_logs`.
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
        'DELETE_PASSAGE',
        'passages',
        p_passage_id,
        pg_catalog.jsonb_build_object(
            'passage_id', p_passage_id,
            'event_id', v_event_id,
            'buyer_person_id', v_passage.buyer_person_id,
            'buyer_name_snapshot', v_passage.buyer_name_snapshot,
            'status', v_passage.status,
            'deadline_bypass', v_passage.deadline_bypass,
            'passengers', v_passengers_snapshot
        ),
        NULL,
        pg_catalog.jsonb_build_object(
            'removed_passengers_count', v_passenger_count,
            'removed_colo_count', v_colo_count
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'passage_id', p_passage_id,
        'event_id', v_event_id,
        'removed_passenger_ids', pg_catalog.to_jsonb(v_passenger_ids),
        'removed_passengers_count', v_passenger_count,
        'removed_colo_count', v_colo_count
    );
END;
$$;

COMMENT ON FUNCTION public.delete_passage(UUID) IS
    'Fase B.2.8.3A: exclusão remota atômica e segura de passagem integral, '
    'com evento derivado da passagem, autorização canônica (Admin/Coordenador '
    'ou delete_passages), ordem estrita de locks (passages FOR UPDATE -> events '
    'FOR SHARE -> event_passengers FOR UPDATE -> passenger_days FOR UPDATE -> '
    'payments FOR SHARE), bloqueio total com pagamentos/comprovantes, bloqueio '
    'de histórico operacional/substituição/equipe/COLO externo, remoção ordenada '
    'de COLOs antes dos responsáveis, preservação de people/outros eventos e '
    'auditoria em audit_logs.';

REVOKE ALL ON FUNCTION public.delete_passage(UUID)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.delete_passage(UUID)
    TO authenticated, service_role;

-- =====================================================================
-- Hardening de DELETE direto em tabelas financeiras (`payments` e
-- `payment_receipts`): impede bypass de regras financeiras via PostgREST/SQL
-- por `PUBLIC`, `anon` e `authenticated`, preservando `service_role`,
-- operações legítimas de leitura/inserção/atualização e o bucket privado
-- `payment-receipts` (sem exclusão automática de arquivos).
-- =====================================================================

DROP POLICY IF EXISTS "payments_delete_financial_only" ON public.payments;
REVOKE DELETE ON public.payments FROM PUBLIC, anon, authenticated;

DROP POLICY IF EXISTS "Coordinators can delete receipt metadata" ON public.payment_receipts;
REVOKE DELETE ON public.payment_receipts FROM PUBLIC, anon, authenticated;
