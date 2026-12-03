-- =====================================================================
-- Etapa C.2: Arquivamento remoto seguro de eventos, proteção contra
-- exclusão física de `public.events`, RPC de impacto real e filtro de
-- eventos arquivados na listagem operacional de hidratação.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Endurecimento de `public.archive_transport_event(p_event_id UUID)`
-- ---------------------------------------------------------------------
-- Regras:
-- - SECURITY DEFINER com SET search_path = '' e qualificação explícita.
-- - Valida auth.uid() (PERMISSION_DENIED).
-- - Bloqueia a linha do evento com SELECT ... FOR UPDATE (EVENT_NOT_FOUND
--   se inexistente).
-- - Exige Administrador ativo da congregação ou Coordenador ativo do
--   evento (bloqueia Ajudantes, Capitães e Coordenadores de outro evento).
-- - Idempotente quando status já é ARCHIVED: não altera updated_at nem
--   duplica linha em public.audit_logs.
-- - Registra auditoria com congregation_id, actor_role real ('ADMIN' ou
--   'COORDINATOR'), before_data e after_data.
-- - Preserva integralmente todos os registros relacionados ao evento
--   (pagamentos, comprovantes, passagens, passageiros, alocações,
--   check-ins, veículos, equipe e arquivos no Storage).
CREATE OR REPLACE FUNCTION public.archive_transport_event(
    p_event_id UUID
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_event public.events%ROWTYPE;
    v_is_admin BOOLEAN := false;
    v_is_coordinator BOOLEAN := false;
    v_actor_role TEXT;
    v_now TIMESTAMPTZ;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    SELECT *
    INTO v_event
    FROM public.events AS e
    WHERE e.id = p_event_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    v_is_admin := public.is_environment_admin(v_event.congregation_id);
    v_is_coordinator := public.is_event_coordinator(p_event_id);

    IF NOT (v_is_admin OR v_is_coordinator) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF v_event.status = 'ARCHIVED'::public.event_status THEN
        RETURN pg_catalog.jsonb_build_object(
            'success', true,
            'event_id', p_event_id,
            'status', 'ARCHIVED',
            'already_archived', true
        );
    END IF;

    v_actor_role := CASE
        WHEN v_is_admin THEN 'ADMIN'
        ELSE 'COORDINATOR'
    END;
    v_now := pg_catalog.now();

    UPDATE public.events
    SET status = 'ARCHIVED'::public.event_status,
        updated_at = v_now
    WHERE id = p_event_id;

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
        p_event_id,
        v_uid,
        v_actor_role,
        'ARCHIVE_EVENT',
        'events',
        p_event_id,
        pg_catalog.jsonb_build_object(
            'id', v_event.id,
            'congregation_id', v_event.congregation_id,
            'theme', v_event.theme,
            'type', v_event.type::TEXT,
            'start_date', v_event.start_date,
            'end_date', v_event.end_date,
            'status', v_event.status::TEXT,
            'updated_at', v_event.updated_at
        ),
        pg_catalog.jsonb_build_object(
            'id', v_event.id,
            'congregation_id', v_event.congregation_id,
            'theme', v_event.theme,
            'type', v_event.type::TEXT,
            'start_date', v_event.start_date,
            'end_date', v_event.end_date,
            'status', 'ARCHIVED',
            'updated_at', v_now
        ),
        pg_catalog.jsonb_build_object(
            'archive_mode', 'LOGICAL'
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'event_id', p_event_id,
        'status', 'ARCHIVED',
        'already_archived', false
    );
END;
$$;

COMMENT ON FUNCTION public.archive_transport_event(UUID) IS
    'Etapa C.2: arquivamento lógico seguro e idempotente de evento de transporte '
    'por Administrador do ambiente ou Coordenador autorizado do evento, com lock '
    'FOR UPDATE, preservação integral de histórico financeiro/operacional e '
    'auditoria completa (congregation_id, actor_role real, before_data/after_data).';

REVOKE ALL ON FUNCTION public.archive_transport_event(UUID)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.archive_transport_event(UUID)
    TO authenticated, service_role;

-- ---------------------------------------------------------------------
-- 2. Proteção contra exclusão física de `public.events`
-- ---------------------------------------------------------------------
-- Camada 1: remove a policy de DELETE direto e revoga DELETE para
-- PUBLIC, anon e authenticated (impede bypass de proteção financeira
-- via ON DELETE CASCADE em passages -> payments -> payment_receipts).
DROP POLICY IF EXISTS "events_delete_admin_only" ON public.events;
REVOKE DELETE ON public.events FROM PUBLIC, anon, authenticated;

-- Camada 2: trigger defensivo BEFORE DELETE em `public.events`.
-- - Bloqueia sempre qualquer tentativa em contexto `authenticated`/`anon`
--   (inclusive via PostgREST ou RPC futura mal configurada).
-- - Mesmo fora de contexto autenticado, bloqueia exclusão física se o
--   evento possuir registros financeiros (`payments` ou `payment_receipts`)
--   ou operacionais críticos (`check_ins`), salvo manutenção explícita
--   de DBA com `SET LOCAL sct.allow_event_physical_delete = 'true'`.
CREATE OR REPLACE FUNCTION public.prevent_physical_event_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_jwt_role TEXT := COALESCE(pg_catalog.current_setting('request.jwt.claim.role', true), '');
    v_allow_maintenance TEXT := COALESCE(pg_catalog.current_setting('sct.allow_event_physical_delete', true), '');
    v_has_protected_records BOOLEAN := false;
BEGIN
    IF current_user IN ('authenticated', 'anon')
       OR v_jwt_role IN ('authenticated', 'anon') THEN
        RAISE EXCEPTION 'EVENT_PHYSICAL_DELETE_FORBIDDEN'
            USING ERRCODE = '42501';
    END IF;

    IF v_allow_maintenance = 'true' THEN
        RETURN OLD;
    END IF;

    SELECT (
        EXISTS (
            SELECT 1
            FROM public.payments AS pay
            JOIN public.passages AS pas ON pas.id = pay.passage_id
            WHERE pas.event_id = OLD.id
        )
        OR EXISTS (
            SELECT 1
            FROM public.payment_receipts AS pr
            JOIN public.payments AS pay ON pay.id = pr.payment_id
            JOIN public.passages AS pas ON pas.id = pay.passage_id
            WHERE pas.event_id = OLD.id
        )
        OR EXISTS (
            SELECT 1
            FROM public.check_ins AS ci
            JOIN public.event_days AS ed ON ed.id = ci.event_day_id
            WHERE ed.event_id = OLD.id
        )
    ) INTO v_has_protected_records;

    IF v_has_protected_records THEN
        RAISE EXCEPTION 'EVENT_PHYSICAL_DELETE_FORBIDDEN'
            USING ERRCODE = 'P0001';
    END IF;

    RETURN OLD;
END;
$$;

COMMENT ON FUNCTION public.prevent_physical_event_delete() IS
    'Etapa C.2: impede exclusão física de public.events para usuários '
    'authenticated/anon e bloqueia cascata acidental sobre eventos com '
    'pagamentos, comprovantes ou check-ins.';

REVOKE ALL ON FUNCTION public.prevent_physical_event_delete()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_prevent_physical_event_delete ON public.events;
CREATE TRIGGER trg_prevent_physical_event_delete
    BEFORE DELETE ON public.events
    FOR EACH ROW
    EXECUTE FUNCTION public.prevent_physical_event_delete();

-- ---------------------------------------------------------------------
-- 3. RPC somente de leitura `public.get_event_deletion_impact(UUID)`
-- ---------------------------------------------------------------------
-- Retorna contagens reais de passageiros, passagens, veículos, alocações,
-- check-ins, pagamentos, comprovantes, equipe e valor pago em centavos
-- inteiros (BIGINT), restrita a Administrador do ambiente ou Coordenador
-- autorizado do evento.
CREATE OR REPLACE FUNCTION public.get_event_deletion_impact(
    p_event_id UUID
) RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_event RECORD;
    v_passenger_count INTEGER := 0;
    v_passage_count INTEGER := 0;
    v_vehicle_count INTEGER := 0;
    v_allocation_count INTEGER := 0;
    v_checkin_count INTEGER := 0;
    v_payment_count INTEGER := 0;
    v_receipt_count INTEGER := 0;
    v_staff_count INTEGER := 0;
    v_paid_cents BIGINT := 0;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    SELECT e.id, e.congregation_id, e.theme, e.status
    INTO v_event
    FROM public.events AS e
    WHERE e.id = p_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    IF NOT (
        public.is_environment_admin(v_event.congregation_id)
        OR public.is_event_coordinator(p_event_id)
    ) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER
    INTO v_passenger_count
    FROM public.event_passengers AS ep
    WHERE ep.event_id = p_event_id;

    SELECT pg_catalog.count(*)::INTEGER
    INTO v_passage_count
    FROM public.passages AS pas
    WHERE pas.event_id = p_event_id;

    SELECT pg_catalog.count(*)::INTEGER
    INTO v_vehicle_count
    FROM public.vehicles AS v
    WHERE v.event_id = p_event_id;

    SELECT pg_catalog.count(*)::INTEGER
    INTO v_allocation_count
    FROM public.passenger_allocations AS pa
    JOIN public.passenger_days AS pd ON pd.id = pa.passenger_day_id
    JOIN public.event_days AS ed ON ed.id = pd.event_day_id
    WHERE ed.event_id = p_event_id;

    SELECT pg_catalog.count(*)::INTEGER
    INTO v_checkin_count
    FROM public.check_ins AS ci
    JOIN public.event_days AS ed ON ed.id = ci.event_day_id
    WHERE ed.event_id = p_event_id;

    SELECT pg_catalog.count(*)::INTEGER,
           COALESCE(pg_catalog.sum(pay.amount_cents), 0)::BIGINT
    INTO v_payment_count, v_paid_cents
    FROM public.payments AS pay
    JOIN public.passages AS pas ON pas.id = pay.passage_id
    WHERE pas.event_id = p_event_id;

    SELECT pg_catalog.count(*)::INTEGER
    INTO v_receipt_count
    FROM public.payment_receipts AS pr
    JOIN public.payments AS pay ON pay.id = pr.payment_id
    JOIN public.passages AS pas ON pas.id = pay.passage_id
    WHERE pas.event_id = p_event_id;

    SELECT pg_catalog.count(DISTINCT active_staff.staff_uid)::INTEGER
    INTO v_staff_count
    FROM (
        SELECT a.user_id AS staff_uid
        FROM public.access_assignments AS a
        WHERE a.congregation_id = v_event.congregation_id
          AND a.revoked_at IS NULL
          AND (
              a.scope_kind = 'ALL_EVENTS'
              OR EXISTS (
                  SELECT 1
                  FROM public.access_assignment_events AS aae
                  WHERE aae.assignment_id = a.id
                    AND aae.event_id = p_event_id
              )
          )
        UNION
        SELECT es.user_id AS staff_uid
        FROM public.event_staff AS es
        WHERE es.event_id = p_event_id
          AND NOT public.has_entered_access_assignment_model(v_event.congregation_id)
    ) AS active_staff;

    RETURN pg_catalog.jsonb_build_object(
        'event_id', v_event.id,
        'event_theme', COALESCE(v_event.theme, ''),
        'status', v_event.status::TEXT,
        'passenger_count', v_passenger_count,
        'passage_count', v_passage_count,
        'vehicle_count', v_vehicle_count,
        'allocation_count', v_allocation_count,
        'checkin_count', v_checkin_count,
        'payment_count', v_payment_count,
        'receipt_count', v_receipt_count,
        'staff_count', v_staff_count,
        'paid_cents', v_paid_cents,
        'has_financial_records', (
            v_payment_count > 0
            OR v_receipt_count > 0
            OR v_paid_cents > 0
        )
    );
END;
$$;

COMMENT ON FUNCTION public.get_event_deletion_impact(UUID) IS
    'Etapa C.2: consulta somente de leitura com contagens reais de impacto '
    'de arquivamento de um evento (passageiros, passagens, veículos, '
    'alocações, check-ins, pagamentos, comprovantes, equipe e valor recebido '
    'em centavos inteiros), restrita a Admin ou Coordenador do evento.';

REVOKE ALL ON FUNCTION public.get_event_deletion_impact(UUID)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.get_event_deletion_impact(UUID)
    TO authenticated, service_role;

-- ---------------------------------------------------------------------
-- 4. Hidratação operacional: excluir eventos ARCHIVED por padrão em
--    `public.list_environment_event_summaries`
-- ---------------------------------------------------------------------
-- Preserva os registros arquivados no banco e permite consulta histórica
-- explícita via `p_include_archived => true`, mantendo 100% de
-- compatibilidade com chamadas existentes de 1 parâmetro.
DROP FUNCTION IF EXISTS public.list_environment_event_summaries(UUID);

CREATE OR REPLACE FUNCTION public.list_environment_event_summaries(
    p_congregation_id UUID,
    p_include_archived BOOLEAN DEFAULT false
) RETURNS TABLE (
    event_id UUID,
    title TEXT
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_congregation_member(p_congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    RETURN QUERY
    SELECT e.id,
           COALESCE(NULLIF(e.theme, ''), 'Evento')::TEXT
    FROM public.events AS e
    WHERE e.congregation_id = p_congregation_id
      AND (
          COALESCE(p_include_archived, false)
          OR e.status <> 'ARCHIVED'::public.event_status
      )
    ORDER BY e.start_date DESC NULLS LAST, e.created_at DESC;
END;
$$;

COMMENT ON FUNCTION public.list_environment_event_summaries(UUID, BOOLEAN) IS
    'Etapa C.2: lista resumos de eventos do ambiente para hidratação '
    'operacional excluindo status ARCHIVED por padrão; aceita '
    'p_include_archived = true para consultas históricas explícitas.';

REVOKE ALL ON FUNCTION public.list_environment_event_summaries(UUID, BOOLEAN)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.list_environment_event_summaries(UUID, BOOLEAN)
    TO authenticated, service_role;
