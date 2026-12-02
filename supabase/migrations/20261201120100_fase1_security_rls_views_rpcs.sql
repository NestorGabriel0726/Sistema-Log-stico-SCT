-- =====================================================================
-- SISTEMA DE GESTÃO LOGÍSTICA DE TRANSPORTE PARA ASSEMBLEIAS E CONGRESSOS
-- MIGRATION 20261201120100_fase1_security_rls_views_rpcs.sql
-- FASE 1 (Parte 2/2): Saneamento estrutural, segurança RLS, views,
--                     default ACLs, RPCs e compatibilidade SQL/Flutter
--
-- Pré-requisito: 20261201120000_fase1_enum_colo_and_checkin_outcome.sql
-- NÃO aplicar remotamente sem autorização expressa.
-- =====================================================================

-- =====================================================================
-- 1. REMOÇÃO DE SOBRECARGAS ÓRFÃS DE 2 PARÂMETROS (Seção 5)
-- =====================================================================
-- As assinaturas antigas de 2 parâmetros (criadas em 20261009160000) não são
-- utilizadas pelo app Flutter nem por funções internas, e permaneceriam menos
-- protegidas (sem hardening Etapa D/F e sem search_path = '').
DROP FUNCTION IF EXISTS public.allocate_passenger(UUID, UUID);
DROP FUNCTION IF EXISTS public.relocate_passenger(UUID, UUID);
DROP FUNCTION IF EXISTS public.perform_checkin(UUID, public.trip_direction);

-- Garantir privilégios corretos na assinatura real de 6 UUIDs de assign_vehicle_staff
REVOKE ALL ON FUNCTION public.assign_vehicle_staff(UUID, UUID, UUID, UUID, UUID, UUID)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_vehicle_staff(UUID, UUID, UUID, UUID, UUID, UUID)
    TO authenticated, service_role;

-- =====================================================================
-- 2. UTILITÁRIOS SEGUROS E REGRAS DE DOMÍNIO COLO / MENOR / ASSENTO (Seções 13 e 15)
-- =====================================================================

-- Parse seguro de UUID (nunca lança 22P02 em paths/inputs malformados)
CREATE OR REPLACE FUNCTION public.try_parse_uuid(
    p_text TEXT
) RETURNS UUID
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $$
DECLARE
    v_clean TEXT := pg_catalog.btrim(COALESCE(p_text, ''));
BEGIN
    IF v_clean ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        RETURN v_clean::UUID;
    END IF;
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.is_colo_fare_exempt(
    p_birth_date DATE,
    p_event_start_date DATE,
    p_minimum_paying_age INTEGER
) RETURNS BOOLEAN
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $$
DECLARE
    v_age INTEGER;
BEGIN
    IF p_birth_date IS NULL
       OR p_event_start_date IS NULL
       OR p_minimum_paying_age IS NULL
       OR p_minimum_paying_age < 0 THEN
        RETURN false;
    END IF;

    v_age := public.calculate_age_on_date(p_birth_date, p_event_start_date);
    RETURN v_age IS NOT NULL AND v_age < p_minimum_paying_age;
END;
$$;

CREATE OR REPLACE FUNCTION public.is_paying_passenger(
    p_category public.passenger_category,
    p_birth_date DATE,
    p_event_start_date DATE,
    p_minimum_paying_age INTEGER
) RETURNS BOOLEAN
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $$
BEGIN
    -- COLO só é isento quando idade na data inicial do evento < minimum_paying_age.
    IF p_category = 'COLO'::public.passenger_category THEN
        RETURN NOT public.is_colo_fare_exempt(
            p_birth_date,
            p_event_start_date,
            p_minimum_paying_age
        );
    END IF;

    -- EXEMPT é legado depreciado: mantido explícito para leitura histórica sem
    -- converter automaticamente para COLO nem para adulto pagante.
    IF p_category = 'EXEMPT'::public.passenger_category THEN
        RETURN false;
    END IF;

    -- ADULT, STUDENT e MINOR sempre pagam (Menor paga e ocupa assento).
    RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.passenger_occupies_seat(
    p_category public.passenger_category
) RETURNS BOOLEAN
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
    SELECT p_category IS DISTINCT FROM 'COLO'::public.passenger_category;
$$;

COMMENT ON FUNCTION public.is_colo_fare_exempt(DATE, DATE, INTEGER) IS
'Regra canônica SCT: Colo só é isento quando idade civil na data inicial do evento < minimum_paying_age.';

COMMENT ON FUNCTION public.is_paying_passenger(public.passenger_category, DATE, DATE, INTEGER) IS
'Regra canônica SCT: ADULT/STUDENT/MINOR sempre pagam; COLO só é isento por idade; EXEMPT é legado explícito.';

COMMENT ON FUNCTION public.passenger_occupies_seat(public.passenger_category) IS
'Regra canônica SCT: COLO não ocupa assento; demais categorias (incluindo MINOR) ocupam assento.';

-- =====================================================================
-- 3. VIEWS SQL COM security_invoker = true + MENOR PRIVILÉGIO (Seção 6)
-- =====================================================================

-- 3.1 Resumo financeiro por passagem (respeita RLS de passages/payments/event_passengers)
DROP VIEW IF EXISTS public.passage_financial_summary;
CREATE VIEW public.passage_financial_summary
WITH (security_invoker = true) AS
SELECT
    p.id AS passage_id,
    p.event_id,
    p.buyer_person_id,
    p.buyer_name_snapshot,
    p.status AS passage_status,
    p.created_at,
    e.daily_fare_cents,
    pg_catalog.count(pp.id) AS total_passengers,
    COALESCE(pg_catalog.sum(
        CASE
            WHEN ep.id IS NULL THEN 0
            WHEN NOT public.is_paying_passenger(
                ep.category,
                ep.birth_date_snapshot,
                e.start_date,
                e.minimum_paying_age
            ) THEN 0
            ELSE (
                SELECT pg_catalog.count(pd.id)
                FROM public.passenger_days pd
                WHERE pd.event_passenger_id = ep.id
            ) * e.daily_fare_cents
        END
    ), 0)::INTEGER AS total_expected_cents,
    COALESCE(pay.total_paid_cents, 0)::INTEGER AS total_paid_cents,
    (
        COALESCE(pg_catalog.sum(
            CASE
                WHEN ep.id IS NULL THEN 0
                WHEN NOT public.is_paying_passenger(
                    ep.category,
                    ep.birth_date_snapshot,
                    e.start_date,
                    e.minimum_paying_age
                ) THEN 0
                ELSE (
                    SELECT pg_catalog.count(pd.id)
                    FROM public.passenger_days pd
                    WHERE pd.event_passenger_id = ep.id
                ) * e.daily_fare_cents
            END
        ), 0) - COALESCE(pay.total_paid_cents, 0)
    )::INTEGER AS balance_cents,
    CASE
        WHEN COALESCE(pg_catalog.sum(
            CASE
                WHEN ep.id IS NULL THEN 0
                WHEN NOT public.is_paying_passenger(
                    ep.category,
                    ep.birth_date_snapshot,
                    e.start_date,
                    e.minimum_paying_age
                ) THEN 0
                ELSE (
                    SELECT pg_catalog.count(pd.id)
                    FROM public.passenger_days pd
                    WHERE pd.event_passenger_id = ep.id
                ) * e.daily_fare_cents
            END
        ), 0) = 0 THEN 'NOT_APPLICABLE'
        WHEN COALESCE(pay.total_paid_cents, 0) = 0 THEN 'UNPAID'
        WHEN COALESCE(pay.total_paid_cents, 0) < COALESCE(pg_catalog.sum(
            CASE
                WHEN ep.id IS NULL THEN 0
                WHEN NOT public.is_paying_passenger(
                    ep.category,
                    ep.birth_date_snapshot,
                    e.start_date,
                    e.minimum_paying_age
                ) THEN 0
                ELSE (
                    SELECT pg_catalog.count(pd.id)
                    FROM public.passenger_days pd
                    WHERE pd.event_passenger_id = ep.id
                ) * e.daily_fare_cents
            END
        ), 0) THEN 'PARTIALLY_PAID'
        WHEN COALESCE(pay.total_paid_cents, 0) = COALESCE(pg_catalog.sum(
            CASE
                WHEN ep.id IS NULL THEN 0
                WHEN NOT public.is_paying_passenger(
                    ep.category,
                    ep.birth_date_snapshot,
                    e.start_date,
                    e.minimum_paying_age
                ) THEN 0
                ELSE (
                    SELECT pg_catalog.count(pd.id)
                    FROM public.passenger_days pd
                    WHERE pd.event_passenger_id = ep.id
                ) * e.daily_fare_cents
            END
        ), 0) THEN 'PAID'
        ELSE 'OVERPAID'
    END AS financial_status
FROM public.passages p
JOIN public.events e ON e.id = p.event_id
LEFT JOIN public.passage_passengers pp ON pp.passage_id = p.id
LEFT JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id
LEFT JOIN (
    SELECT passage_id, pg_catalog.sum(amount_cents) AS total_paid_cents
    FROM public.payments
    GROUP BY passage_id
) pay ON pay.passage_id = p.id
GROUP BY p.id, e.id, pay.total_paid_cents;

-- 3.2 Resumo diário de lotação (COLO não ocupa assento, mas conta em pessoas transportadas)
DROP VIEW IF EXISTS public.vehicle_daily_capacity_summary;
CREATE VIEW public.vehicle_daily_capacity_summary
WITH (security_invoker = true) AS
SELECT
    v.id AS vehicle_id,
    v.event_id,
    v.name AS vehicle_name,
    v.type AS vehicle_type,
    v.physical_capacity,
    v.local_capacity,
    ed.id AS event_day_id,
    ed.event_date,
    ed.label AS day_label,
    pg_catalog.count(pa.id) FILTER (
        WHERE pa.status = 'ACTIVE' AND public.passenger_occupies_seat(ep.category)
    )::INTEGER AS active_allocations_count,
    pg_catalog.greatest(
        0,
        v.local_capacity - pg_catalog.count(pa.id) FILTER (
            WHERE pa.status = 'ACTIVE' AND public.passenger_occupies_seat(ep.category)
        )
    )::INTEGER AS available_seats,
    CASE
        WHEN pg_catalog.count(pa.id) FILTER (
            WHERE pa.status = 'ACTIVE' AND public.passenger_occupies_seat(ep.category)
        ) >= v.local_capacity THEN true
        ELSE false
    END AS is_full,
    pg_catalog.count(pa.id) FILTER (WHERE pa.status = 'ACTIVE')::INTEGER AS total_people_count,
    pg_catalog.count(pa.id) FILTER (
        WHERE pa.status = 'ACTIVE' AND ep.category = 'COLO'::public.passenger_category
    )::INTEGER AS colo_allocations_count
FROM public.vehicles v
JOIN public.event_days ed ON ed.event_id = v.event_id
LEFT JOIN public.passenger_days pd ON pd.event_day_id = ed.id
LEFT JOIN public.passenger_allocations pa
    ON pa.vehicle_id = v.id
   AND pa.passenger_day_id = pd.id
LEFT JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
GROUP BY v.id, ed.id;

-- 3.3 Lista operacional (SEM dados financeiros; respeita RLS e preserva desfecho ATTENDED/ABSENT)
DROP VIEW IF EXISTS public.passenger_operational_list;
CREATE VIEW public.passenger_operational_list
WITH (security_invoker = true) AS
SELECT
    pa.id AS allocation_id,
    pa.position,
    pa.status AS allocation_status,
    ep.id AS event_passenger_id,
    ep.event_id,
    ep.full_name_snapshot AS passenger_name,
    ep.document_type_snapshot AS document_type,
    ep.document_number_snapshot AS document_number,
    ep.category,
    ep.responsible_name_snapshot AS responsible_name,
    v.id AS vehicle_id,
    v.name AS vehicle_name,
    ed.id AS event_day_id,
    ed.event_date,
    ed.label AS day_label,
    pa.relocated_from_allocation_id IS NOT NULL AS was_relocated,
    pa.desisted_at IS NOT NULL AS has_desisted,
    COALESCE(ci_out.outcome = 'ATTENDED'::public.check_in_outcome, false) AS outbound_checkin_done,
    COALESCE(ci_ret.outcome = 'ATTENDED'::public.check_in_outcome, false) AS return_checkin_done,
    ci_out.outcome AS outbound_outcome,
    ci_ret.outcome AS return_outcome
FROM public.passenger_allocations pa
JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
JOIN public.vehicles v ON v.id = pa.vehicle_id
JOIN public.event_days ed ON ed.id = pd.event_day_id
LEFT JOIN public.check_ins ci_out
    ON ci_out.passenger_allocation_id = pa.id
   AND ci_out.trip_direction = 'OUTBOUND'::public.trip_direction
LEFT JOIN public.check_ins ci_ret
    ON ci_ret.passenger_allocation_id = pa.id
   AND ci_ret.trip_direction = 'RETURN'::public.trip_direction;

REVOKE ALL ON public.passage_financial_summary FROM PUBLIC, anon;
REVOKE ALL ON public.vehicle_daily_capacity_summary FROM PUBLIC, anon;
REVOKE ALL ON public.passenger_operational_list FROM PUBLIC, anon;

GRANT SELECT ON public.passage_financial_summary TO authenticated, service_role;
GRANT SELECT ON public.vehicle_daily_capacity_summary TO authenticated, service_role;
GRANT SELECT ON public.passenger_operational_list TO authenticated, service_role;

-- =====================================================================
-- 4. PROTEÇÃO DE PROFILES (Seção 7)
-- =====================================================================

DROP POLICY IF EXISTS "Profiles are viewable by authenticated users" ON public.profiles;
DROP POLICY IF EXISTS "Users can view their own profile" ON public.profiles;
CREATE POLICY "Users can view their own profile"
    ON public.profiles FOR SELECT
    TO authenticated
    USING (id = auth.uid());

DROP POLICY IF EXISTS "Users can insert their own profile" ON public.profiles;
CREATE POLICY "Users can insert their own profile"
    ON public.profiles FOR INSERT
    TO authenticated
    WITH CHECK (id = auth.uid());

DROP POLICY IF EXISTS "Users can update their own profile" ON public.profiles;
CREATE POLICY "Users can update their own profile"
    ON public.profiles FOR UPDATE
    TO authenticated
    USING (id = auth.uid())
    WITH CHECK (id = auth.uid());

-- Refinar list_environment_members (Etapa E):
-- - Admin vê membros do próprio ambiente (campos mínimos do painel).
-- - Coordenador vê somente si mesmo e membros vinculados aos eventos sob sua coordenação.
-- - Membro básico vê somente a si mesmo.
-- - Usuários de outros ambientes recebem PERMISSION_DENIED.
CREATE OR REPLACE FUNCTION public.list_environment_members(
    p_congregation_id UUID
) RETURNS TABLE (
    user_id UUID,
    full_name TEXT,
    email TEXT,
    role public.member_role,
    status TEXT
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_is_admin BOOLEAN;
    v_is_coord BOOLEAN;
BEGIN
    IF v_uid IS NULL OR p_congregation_id IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_congregation_member(p_congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    v_is_admin := public.is_environment_admin(p_congregation_id);

    IF v_is_admin THEN
        RETURN QUERY
        SELECT cm.user_id, p.full_name, p.email, cm.role, cm.status
        FROM public.congregation_members cm
        JOIN public.profiles p ON p.id = cm.user_id
        WHERE cm.congregation_id = p_congregation_id
        ORDER BY p.full_name ASC;
        RETURN;
    END IF;

    v_is_coord := EXISTS (
        SELECT 1
        FROM public.access_assignments a
        WHERE a.congregation_id = p_congregation_id
          AND a.user_id = v_uid
          AND a.revoked_at IS NULL
          AND a.role = 'COORDINATOR'::public.invitation_role
    );

    IF v_is_coord THEN
        RETURN QUERY
        SELECT DISTINCT cm.user_id, p.full_name, p.email, cm.role, cm.status
        FROM public.congregation_members cm
        JOIN public.profiles p ON p.id = cm.user_id
        WHERE cm.congregation_id = p_congregation_id
          AND cm.status = 'ACTIVE'
          AND (
              cm.user_id = v_uid
              OR EXISTS (
                  SELECT 1
                  FROM public.access_assignments target_a
                  JOIN public.access_assignment_events target_e
                    ON target_e.assignment_id = target_a.id
                  WHERE target_a.congregation_id = p_congregation_id
                    AND target_a.user_id = cm.user_id
                    AND target_a.revoked_at IS NULL
                    AND public.is_event_coordinator(target_e.event_id)
              )
          )
        ORDER BY p.full_name ASC;
        RETURN;
    END IF;

    RETURN QUERY
    SELECT cm.user_id, p.full_name, p.email, cm.role, cm.status
    FROM public.congregation_members cm
    JOIN public.profiles p ON p.id = cm.user_id
    WHERE cm.congregation_id = p_congregation_id
      AND cm.user_id = v_uid;
END;
$$;

-- =====================================================================
-- 5. PROTEÇÃO DE AUDIT_LOGS (Seção 8)
-- =====================================================================

-- Garantir índices de consulta e isolamento em audit_logs
CREATE INDEX IF NOT EXISTS idx_audit_logs_congregation_created
    ON public.audit_logs(congregation_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_event_created
    ON public.audit_logs(event_id, created_at DESC);

-- Backfill seguro de congregation_id para logs vinculados a eventos
UPDATE public.audit_logs al
SET congregation_id = e.congregation_id
FROM public.events e
WHERE al.congregation_id IS NULL
  AND al.event_id = e.id;

-- Trigger BEFORE INSERT para garantir congregation_id sempre preenchido quando houver event_id
CREATE OR REPLACE FUNCTION public.trg_fill_audit_log_congregation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NEW.congregation_id IS NULL AND NEW.event_id IS NOT NULL THEN
        SELECT e.congregation_id
        INTO NEW.congregation_id
        FROM public.events e
        WHERE e.id = NEW.event_id;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_fill_audit_log_congregation ON public.audit_logs;
CREATE TRIGGER trg_fill_audit_log_congregation
    BEFORE INSERT ON public.audit_logs
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_fill_audit_log_congregation();

-- Nova política RLS para audit_logs:
-- - Logs de evento: Admin do ambiente ou Coordenador do evento (ou view_audit_log explícito).
-- - Logs globais (event_id IS NULL): SOMENTE Admin do ambiente correspondente.
-- - Logs sem evento e sem ambiente: nunca expostos.
DROP POLICY IF EXISTS "Authorized staff can view audit logs" ON public.audit_logs;
CREATE POLICY "Authorized staff can view audit logs"
    ON public.audit_logs FOR SELECT
    TO authenticated
    USING (
        (
            event_id IS NOT NULL
            AND (
                public.is_event_coordinator(event_id)
                OR public.has_event_permission(event_id, 'view_audit_log')
            )
        )
        OR (
            event_id IS NULL
            AND congregation_id IS NOT NULL
            AND public.is_environment_admin(congregation_id)
        )
    );

-- Atualizar create_environment_invitation para não gravar e-mail em texto livre em audit_logs
DO $inv_audit$
DECLARE
    crypto_schema TEXT;
BEGIN
    SELECT n.nspname INTO crypto_schema
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE p.proname = 'gen_random_bytes'
      AND pg_catalog.pg_get_function_identity_arguments(p.oid) = 'integer'
    ORDER BY CASE n.nspname
        WHEN 'extensions' THEN 0
        WHEN 'public' THEN 1
        ELSE 2
    END
    LIMIT 1;

    IF crypto_schema IS NULL THEN
        RAISE EXCEPTION 'pgcrypto gen_random_bytes(integer) não encontrado.';
    END IF;

    EXECUTE pg_catalog.format(
        $f$
CREATE OR REPLACE FUNCTION public.create_environment_invitation(
    p_email TEXT,
    p_congregation_id UUID,
    p_expires_in_days INTEGER DEFAULT 7,
    p_event_id UUID DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $fn$
DECLARE
    v_uid UUID := auth.uid();
    v_clean_email TEXT;
    v_invitation_id UUID;
    v_expires_at TIMESTAMPTZ;
    v_token TEXT;
    v_token_hash TEXT;
    v_event_congregation_id UUID;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_environment_admin(p_congregation_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    v_clean_email := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_email, '')));
    IF v_clean_email = ''
       OR pg_catalog.position('@' IN v_clean_email) = 0 THEN
        RAISE EXCEPTION 'INVALID_EMAIL';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.congregations AS c WHERE c.id = p_congregation_id
    ) THEN
        RAISE EXCEPTION 'CONGREGATION_NOT_FOUND';
    END IF;

    IF p_event_id IS NOT NULL THEN
        SELECT e.congregation_id INTO v_event_congregation_id
        FROM public.events AS e
        WHERE e.id = p_event_id;
        IF v_event_congregation_id IS NULL
           OR v_event_congregation_id <> p_congregation_id THEN
            RAISE EXCEPTION 'EVENT_NOT_FOUND';
        END IF;
    END IF;

    UPDATE public.invitations AS i
    SET status = 'REVOKED'
    WHERE pg_catalog.lower(pg_catalog.btrim(i.email)) = v_clean_email
      AND i.congregation_id = p_congregation_id
      AND i.invite_kind = 'ENVIRONMENT_MEMBERSHIP'
      AND i.status = 'PENDING'
      AND (
          (p_event_id IS NULL AND i.event_id IS NULL)
          OR (p_event_id IS NOT NULL AND i.event_id = p_event_id)
      );

    v_expires_at := pg_catalog.now()
        + ((pg_catalog.GREATEST(1, pg_catalog.LEAST(COALESCE(p_expires_in_days, 7), 30))
            || ' days')::INTERVAL);

    v_token := pg_catalog.encode(%I.gen_random_bytes(32), 'hex');
    v_token_hash := public._hash_invitation_token(v_token);

    INSERT INTO public.invitations (
        email,
        congregation_id,
        event_id,
        role,
        assigned_vehicle_id,
        status,
        expires_at,
        invited_by,
        invite_kind,
        token_hash
    ) VALUES (
        v_clean_email,
        p_congregation_id,
        p_event_id,
        'CAPTAIN_HELPER',
        NULL,
        'PENDING',
        v_expires_at,
        v_uid,
        'ENVIRONMENT_MEMBERSHIP',
        v_token_hash
    ) RETURNING id INTO v_invitation_id;

    -- Fase 1 (Seção 8): não registrar e-mail em texto livre nos logs de auditoria.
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
        p_congregation_id,
        p_event_id,
        v_uid,
        'ADMIN',
        'CREATE_ENVIRONMENT_INVITATION',
        'invitations',
        v_invitation_id,
        pg_catalog.jsonb_build_object(
            'invite_kind', 'ENVIRONMENT_MEMBERSHIP',
            'expires_at', v_expires_at,
            'initial_access', 'VIEW_ONLY_MEMBER'
        ),
        pg_catalog.jsonb_build_object('token_returned_once', true)
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'invitation_id', v_invitation_id,
        'email', v_clean_email,
        'congregation_id', p_congregation_id,
        'event_id', p_event_id,
        'expires_at', v_expires_at,
        'invite_kind', 'ENVIRONMENT_MEMBERSHIP',
        'token', v_token,
        'member_role_on_accept', 'MEMBER'
    );
END;
$fn$;
$f$,
        crypto_schema
    );
END;
$inv_audit$;

-- =====================================================================
-- 6. PROTEÇÃO DE EVENTS, PEOPLE E DEMAIS POLÍTICAS RLS (Seção 9)
-- =====================================================================

-- 6.1 Helper de autorização para cadastro mestre de pessoas (CPF/RG/nascimento)
CREATE OR REPLACE FUNCTION public.can_manage_congregation_people(
    p_congregation_id UUID
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
BEGIN
    IF v_uid IS NULL OR p_congregation_id IS NULL THEN
        RETURN false;
    END IF;

    IF public.is_environment_admin(p_congregation_id) THEN
        RETURN true;
    END IF;

    -- Coordenador ou ajudante autorizado a registrar/editar passagens em algum evento do ambiente
    RETURN EXISTS (
        SELECT 1
        FROM public.events e
        WHERE e.congregation_id = p_congregation_id
          AND (
              public.is_event_coordinator(e.id)
              OR public.has_event_permission(e.id, 'register_passages')
              OR public.has_event_permission(e.id, 'edit_passages')
              OR public.has_event_permission(e.id, 'manage_passages')
          )
    );
END;
$$;

-- 6.2 EVENTS: separação explícita SELECT / INSERT / UPDATE / DELETE (TO authenticated)
DROP POLICY IF EXISTS "Members of congregation can view events" ON public.events;
DROP POLICY IF EXISTS "Coordinators can manage events" ON public.events;
DROP POLICY IF EXISTS "events_select_authenticated" ON public.events;
DROP POLICY IF EXISTS "events_insert_admin_only" ON public.events;
DROP POLICY IF EXISTS "events_update_admin_or_coordinator" ON public.events;
DROP POLICY IF EXISTS "events_delete_admin_only" ON public.events;

CREATE POLICY "events_select_authenticated"
    ON public.events FOR SELECT
    TO authenticated
    USING (
        public.is_environment_admin(congregation_id)
        OR public.is_event_member(id)
        OR public.is_congregation_member(congregation_id)
    );

CREATE POLICY "events_insert_admin_only"
    ON public.events FOR INSERT
    TO authenticated
    WITH CHECK (public.is_environment_admin(congregation_id));

CREATE POLICY "events_update_admin_or_coordinator"
    ON public.events FOR UPDATE
    TO authenticated
    USING (
        public.is_environment_admin(congregation_id)
        OR public.is_event_coordinator(id)
    )
    WITH CHECK (
        public.is_environment_admin(congregation_id)
        OR public.is_event_coordinator(id)
    );

CREATE POLICY "events_delete_admin_only"
    ON public.events FOR DELETE
    TO authenticated
    USING (public.is_environment_admin(congregation_id));

-- Alinhar RPC create_transport_event: criação global sob autoridade do Administrador
CREATE OR REPLACE FUNCTION public.create_transport_event(
    p_theme TEXT,
    p_type public.event_type,
    p_start_date DATE,
    p_end_date DATE,
    p_daily_fare_cents INTEGER,
    p_minimum_paying_age INTEGER DEFAULT 6,
    p_passage_deadline TIMESTAMPTZ DEFAULT NULL,
    p_preliminary_list_deadline TIMESTAMPTZ DEFAULT NULL,
    p_final_list_deadline TIMESTAMPTZ DEFAULT NULL,
    p_congregation_id UUID DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_congregation_id UUID := p_congregation_id;
    v_event_id UUID;
    v_curr_date DATE;
    v_seq INTEGER := 1;
    v_day_label TEXT;
    v_cong_count INTEGER;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_end_date < p_start_date THEN
        RAISE EXCEPTION 'INVALID_EVENT_DATES';
    END IF;

    IF p_daily_fare_cents < 0 THEN
        RAISE EXCEPTION 'INVALID_AMOUNT';
    END IF;

    IF v_congregation_id IS NULL THEN
        SELECT pg_catalog.count(*) INTO v_cong_count
        FROM public.congregation_members
        WHERE user_id = v_uid
          AND role = 'ADMIN'::public.member_role
          AND status = 'ACTIVE';

        IF v_cong_count = 0 THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        ELSIF v_cong_count > 1 THEN
            RAISE EXCEPTION 'MULTIPLE_CONGREGATIONS_SPECIFY_ONE';
        ELSE
            SELECT congregation_id INTO v_congregation_id
            FROM public.congregation_members
            WHERE user_id = v_uid
              AND role = 'ADMIN'::public.member_role
              AND status = 'ACTIVE'
            LIMIT 1;
        END IF;
    ELSE
        IF NOT public.is_environment_admin(v_congregation_id) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    INSERT INTO public.events (
        congregation_id,
        type,
        theme,
        start_date,
        end_date,
        daily_fare_cents,
        minimum_paying_age,
        passage_deadline,
        preliminary_list_deadline,
        final_list_deadline,
        status,
        created_by
    ) VALUES (
        v_congregation_id,
        p_type,
        pg_catalog.btrim(p_theme),
        p_start_date,
        p_end_date,
        p_daily_fare_cents,
        p_minimum_paying_age,
        p_passage_deadline,
        p_preliminary_list_deadline,
        p_final_list_deadline,
        'OPEN'::public.event_status,
        v_uid
    ) RETURNING id INTO v_event_id;

    v_curr_date := p_start_date;
    WHILE v_curr_date <= p_end_date LOOP
        v_day_label := CASE pg_catalog.extract(DOW FROM v_curr_date)
            WHEN 0 THEN 'Domingo'
            WHEN 1 THEN 'Segunda-feira'
            WHEN 2 THEN 'Terça-feira'
            WHEN 3 THEN 'Quarta-feira'
            WHEN 4 THEN 'Quinta-feira'
            WHEN 5 THEN 'Sexta-feira'
            WHEN 6 THEN 'Sábado'
        END;

        INSERT INTO public.event_days (
            event_id,
            event_date,
            label,
            sequence_order
        ) VALUES (
            v_event_id,
            v_curr_date,
            v_day_label,
            v_seq
        );

        v_curr_date := v_curr_date + 1;
        v_seq := v_seq + 1;
    END LOOP;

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
        v_event_id,
        v_uid,
        'ADMIN',
        'CREATE_EVENT',
        'events',
        v_event_id,
        pg_catalog.jsonb_build_object(
            'theme', pg_catalog.btrim(p_theme),
            'start_date', p_start_date,
            'end_date', p_end_date,
            'daily_fare_cents', p_daily_fare_cents
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'event_id', v_event_id
    );
END;
$$;

-- 6.1b Helper de leitura escopada em public.people (Fase 1.1):
-- Garante que o Ajudante do Coordenador (mesmo com TODAS as 10 permissões operacionais
-- desabilitadas) visualize pagadores, passageiros e responsáveis vinculados às passagens
-- e listas dos eventos onde possui leitura financeira (view_financial_data), sem expor
-- pessoas de outros eventos/congregações e sem conceder escrita em public.people.
CREATE OR REPLACE FUNCTION public.can_view_person(
    p_person_id UUID,
    p_congregation_id UUID
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
BEGIN
    IF v_uid IS NULL OR p_person_id IS NULL OR p_congregation_id IS NULL THEN
        RETURN false;
    END IF;

    -- Autoridade de cadastro/edição já implica leitura no ambiente
    IF public.can_manage_congregation_people(p_congregation_id) THEN
        RETURN true;
    END IF;

    -- Leitura financeira obrigatória (ex.: Ajudante do Coordenador com 0/10 flags):
    -- estritamente restrita a pessoas vinculadas a passagens/passageiros/responsáveis
    -- de eventos da mesma congregação nos quais o usuário possui view_financial_data.
    IF EXISTS (
        SELECT 1
        FROM public.passages p
        JOIN public.events e ON e.id = p.event_id
        WHERE e.congregation_id = p_congregation_id
          AND p.payer_person_id = p_person_id
          AND public.has_event_permission(e.id, 'view_financial_data')
    ) THEN
        RETURN true;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.event_passengers ep
        JOIN public.events e ON e.id = ep.event_id
        WHERE e.congregation_id = p_congregation_id
          AND (ep.person_id = p_person_id OR ep.responsible_person_id = p_person_id)
          AND public.has_event_permission(e.id, 'view_financial_data')
    ) THEN
        RETURN true;
    END IF;

    RETURN false;
END;
$$;

-- 6.3 PEOPLE: separação explícita SELECT / INSERT / UPDATE / DELETE (TO authenticated)
-- Leitura escopada via can_view_person; escrita restrita a can_manage_congregation_people;
-- exclusão física restrita exclusivamente a ADMIN do ambiente.
DROP POLICY IF EXISTS "Congregation members can view people in congregation" ON public.people;
DROP POLICY IF EXISTS "Congregation members can insert/update people in congregation" ON public.people;
DROP POLICY IF EXISTS "people_select_authorized" ON public.people;
DROP POLICY IF EXISTS "people_insert_authorized" ON public.people;
DROP POLICY IF EXISTS "people_update_authorized" ON public.people;
DROP POLICY IF EXISTS "people_delete_admin_only" ON public.people;

CREATE POLICY "people_select_authorized"
    ON public.people FOR SELECT
    TO authenticated
    USING (public.can_view_person(id, congregation_id));

CREATE POLICY "people_insert_authorized"
    ON public.people FOR INSERT
    TO authenticated
    WITH CHECK (public.can_manage_congregation_people(congregation_id));

CREATE POLICY "people_update_authorized"
    ON public.people FOR UPDATE
    TO authenticated
    USING (public.can_manage_congregation_people(congregation_id))
    WITH CHECK (public.can_manage_congregation_people(congregation_id));

CREATE POLICY "people_delete_admin_only"
    ON public.people FOR DELETE
    TO authenticated
    USING (public.is_environment_admin(congregation_id));

-- 6.4 Reforço TO authenticated + WITH CHECK nas demais tabelas operacionais e financeiras
DROP POLICY IF EXISTS "Members can view their congregations" ON public.congregations;
CREATE POLICY "Members can view their congregations"
    ON public.congregations FOR SELECT
    TO authenticated
    USING (public.is_congregation_member(id));

DROP POLICY IF EXISTS "Members can view congregation members" ON public.congregation_members;
CREATE POLICY "Members can view congregation members"
    ON public.congregation_members FOR SELECT
    TO authenticated
    USING (user_id = auth.uid() OR public.is_environment_admin(congregation_id));

DROP POLICY IF EXISTS "Anyone who can view event can view its days" ON public.event_days;
CREATE POLICY "Anyone who can view event can view its days"
    ON public.event_days FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.events e
            WHERE e.id = event_days.event_id
              AND (
                  public.is_environment_admin(e.congregation_id)
                  OR public.is_event_member(e.id)
                  OR public.is_congregation_member(e.congregation_id)
              )
        )
    );

DROP POLICY IF EXISTS "Event staff can view vehicles" ON public.vehicles;
CREATE POLICY "Event staff can view vehicles"
    ON public.vehicles FOR SELECT
    TO authenticated
    USING (public.is_event_member(event_id));

DROP POLICY IF EXISTS "Staff with manage_vehicles can manage vehicles" ON public.vehicles;
CREATE POLICY "Staff with manage_vehicles can manage vehicles"
    ON public.vehicles FOR ALL
    TO authenticated
    USING (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'create_vehicles')
        OR public.has_event_permission(event_id, 'manage_vehicles')
    )
    WITH CHECK (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'create_vehicles')
        OR public.has_event_permission(event_id, 'manage_vehicles')
    );

DROP POLICY IF EXISTS "Event staff can view vehicle stops" ON public.vehicle_stops;
CREATE POLICY "Event staff can view vehicle stops"
    ON public.vehicle_stops FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.vehicles v
            WHERE v.id = vehicle_stops.vehicle_id
              AND public.is_event_member(v.event_id)
        )
    );

DROP POLICY IF EXISTS "Coordinators and vehicle managers can manage vehicle stops" ON public.vehicle_stops;
CREATE POLICY "Coordinators and vehicle managers can manage vehicle stops"
    ON public.vehicle_stops FOR ALL
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.vehicles v
            WHERE v.id = vehicle_stops.vehicle_id
              AND (
                  public.is_event_coordinator(v.event_id)
                  OR public.has_event_permission(v.event_id, 'create_vehicles')
                  OR public.has_event_permission(v.event_id, 'manage_vehicles')
              )
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.vehicles v
            WHERE v.id = vehicle_stops.vehicle_id
              AND (
                  public.is_event_coordinator(v.event_id)
                  OR public.has_event_permission(v.event_id, 'create_vehicles')
                  OR public.has_event_permission(v.event_id, 'manage_vehicles')
              )
        )
    );

DROP POLICY IF EXISTS "Event staff can view staff of their event" ON public.event_staff;
CREATE POLICY "Event staff can view staff of their event"
    ON public.event_staff FOR SELECT
    TO authenticated
    USING (public.is_event_member(event_id));

DROP POLICY IF EXISTS "Event coordinator can manage staff" ON public.event_staff;
CREATE POLICY "Event coordinator can manage staff"
    ON public.event_staff FOR ALL
    TO authenticated
    USING (public.is_event_coordinator(event_id))
    WITH CHECK (public.is_event_coordinator(event_id));

DROP POLICY IF EXISTS "Staff can view permissions of their event" ON public.event_staff_permissions;
CREATE POLICY "Staff can view permissions of their event"
    ON public.event_staff_permissions FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.event_staff es
            WHERE es.id = event_staff_permissions.event_staff_id
              AND public.is_event_member(es.event_id)
        )
    );

DROP POLICY IF EXISTS "Coordinator can manage permissions" ON public.event_staff_permissions;
CREATE POLICY "Coordinator can manage permissions"
    ON public.event_staff_permissions FOR ALL
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.event_staff es
            WHERE es.id = event_staff_permissions.event_staff_id
              AND public.is_event_coordinator(es.event_id)
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.event_staff es
            WHERE es.id = event_staff_permissions.event_staff_id
              AND public.is_event_coordinator(es.event_id)
        )
    );

DROP POLICY IF EXISTS "Event staff can view event passengers" ON public.event_passengers;
CREATE POLICY "Event staff can view event passengers"
    ON public.event_passengers FOR SELECT
    TO authenticated
    USING (public.is_event_member(event_id));

DROP POLICY IF EXISTS "Staff with manage_passengers can manage passengers" ON public.event_passengers;
DROP POLICY IF EXISTS "event_passengers_insert_authorized" ON public.event_passengers;
DROP POLICY IF EXISTS "event_passengers_update_authorized" ON public.event_passengers;
DROP POLICY IF EXISTS "event_passengers_delete_authorized" ON public.event_passengers;

CREATE POLICY "event_passengers_insert_authorized"
    ON public.event_passengers FOR INSERT
    TO authenticated
    WITH CHECK (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'register_passages')
    );

CREATE POLICY "event_passengers_update_authorized"
    ON public.event_passengers FOR UPDATE
    TO authenticated
    USING (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'edit_passages')
    )
    WITH CHECK (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'edit_passages')
    );

CREATE POLICY "event_passengers_delete_authorized"
    ON public.event_passengers FOR DELETE
    TO authenticated
    USING (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'delete_passages')
    );

DROP POLICY IF EXISTS "Event staff can view passenger days" ON public.passenger_days;
CREATE POLICY "Event staff can view passenger days"
    ON public.passenger_days FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.event_passengers ep
            WHERE ep.id = passenger_days.event_passenger_id
              AND public.is_event_member(ep.event_id)
        )
    );

-- Passages & Payments: leitura financeira obrigatória para Ajudante do Coordenador,
-- escrita de pagamentos estritamente bloqueada para Ajudante/Capitão (Seção 17).
DROP POLICY IF EXISTS "Authorized staff can view passages" ON public.passages;
CREATE POLICY "Authorized staff can view passages"
    ON public.passages FOR SELECT
    TO authenticated
    USING (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'view_financial_data')
    );

DROP POLICY IF EXISTS "Authorized staff can manage passages" ON public.passages;
CREATE POLICY "Authorized staff can manage passages"
    ON public.passages FOR INSERT
    TO authenticated
    WITH CHECK (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'register_passages')
    );

DROP POLICY IF EXISTS "passages_update_authorized" ON public.passages;
CREATE POLICY "passages_update_authorized"
    ON public.passages FOR UPDATE
    TO authenticated
    USING (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'edit_passages')
    )
    WITH CHECK (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'edit_passages')
    );

DROP POLICY IF EXISTS "passages_delete_authorized" ON public.passages;
CREATE POLICY "passages_delete_authorized"
    ON public.passages FOR DELETE
    TO authenticated
    USING (
        public.is_event_coordinator(event_id)
        OR public.has_event_permission(event_id, 'delete_passages')
    );

DROP POLICY IF EXISTS "Authorized staff can view passage passengers" ON public.passage_passengers;
CREATE POLICY "Authorized staff can view passage passengers"
    ON public.passage_passengers FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.passages p
            WHERE p.id = passage_passengers.passage_id
              AND (
                  public.is_event_coordinator(p.event_id)
                  OR public.has_event_permission(p.event_id, 'view_financial_data')
              )
        )
    );

DROP POLICY IF EXISTS "Only financial staff can view payments" ON public.payments;
CREATE POLICY "Only financial staff can view payments"
    ON public.payments FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.passages p
            WHERE p.id = payments.passage_id
              AND (
                  public.is_event_coordinator(p.event_id)
                  OR public.has_event_permission(p.event_id, 'view_financial_data')
              )
        )
    );

DROP POLICY IF EXISTS "Only financial staff can manage payments" ON public.payments;
DROP POLICY IF EXISTS "payments_insert_financial_only" ON public.payments;
DROP POLICY IF EXISTS "payments_update_financial_only" ON public.payments;
DROP POLICY IF EXISTS "payments_delete_financial_only" ON public.payments;

CREATE POLICY "payments_insert_financial_only"
    ON public.payments FOR INSERT
    TO authenticated
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.passages p
            WHERE p.id = payments.passage_id
              AND (
                  public.is_event_coordinator(p.event_id)
                  OR public.has_event_permission(p.event_id, 'manage_payments')
              )
        )
    );

CREATE POLICY "payments_update_financial_only"
    ON public.payments FOR UPDATE
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.passages p
            WHERE p.id = payments.passage_id
              AND (
                  public.is_event_coordinator(p.event_id)
                  OR public.has_event_permission(p.event_id, 'manage_payments')
              )
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.passages p
            WHERE p.id = payments.passage_id
              AND (
                  public.is_event_coordinator(p.event_id)
                  OR public.has_event_permission(p.event_id, 'manage_payments')
              )
        )
    );

CREATE POLICY "payments_delete_financial_only"
    ON public.payments FOR DELETE
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.passages p
            WHERE p.id = payments.passage_id
              AND (
                  public.is_event_coordinator(p.event_id)
                  OR public.has_event_permission(p.event_id, 'manage_payments')
              )
        )
    );

DROP POLICY IF EXISTS "Event staff can view allocations" ON public.passenger_allocations;
CREATE POLICY "Event staff can view allocations"
    ON public.passenger_allocations FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.passenger_days pd
            JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
            WHERE pd.id = passenger_allocations.passenger_day_id
              AND public.is_event_member(ep.event_id)
        )
    );

DROP POLICY IF EXISTS "Event staff can view check-ins" ON public.check_ins;
CREATE POLICY "Event staff can view check-ins"
    ON public.check_ins FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.event_days ed
            WHERE ed.id = check_ins.event_day_id
              AND public.is_event_member(ed.event_id)
        )
    );

DROP POLICY IF EXISTS "Users can view and manage their own notifications" ON public.notifications;
CREATE POLICY "Users can view and manage their own notifications"
    ON public.notifications FOR ALL
    TO authenticated
    USING (recipient_user_id = auth.uid())
    WITH CHECK (recipient_user_id = auth.uid());

DROP POLICY IF EXISTS "Users can manage their own notification devices" ON public.notification_devices;
CREATE POLICY "Users can manage their own notification devices"
    ON public.notification_devices FOR ALL
    TO authenticated
    USING (user_id = auth.uid())
    WITH CHECK (user_id = auth.uid());

-- =====================================================================
-- 7. CORREÇÃO DE CHECK-IN + SUPORTE A CHECK_IN_OUTCOME (Seções 11 e 16)
-- =====================================================================

CREATE OR REPLACE FUNCTION public.set_checkin_outcome(
    p_allocation_id UUID,
    p_trip_direction public.trip_direction,
    p_outcome public.check_in_outcome,
    p_confirm_early BOOLEAN DEFAULT false
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_alloc public.passenger_allocations%ROWTYPE;
    v_event_id UUID;
    v_congregation_id UUID;
    v_event_day_id UUID;
    v_passenger_id UUID;
    v_passenger_name TEXT;
    v_timezone TEXT;
    v_event_date DATE;
    v_today_event DATE;
    v_checkin_id UUID;
    v_captain_enabled BOOLEAN;
    v_helper_enabled BOOLEAN;
    v_has_captain_role BOOLEAN;
    v_has_helper_role BOOLEAN;
    v_has_higher_or_captain_role BOOLEAN;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_outcome IS NULL THEN
        RAISE EXCEPTION 'INVALID_CHECKIN_OUTCOME';
    END IF;

    SELECT * INTO v_alloc
    FROM public.passenger_allocations
    WHERE id = p_allocation_id
    FOR UPDATE;

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE'::public.allocation_status THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT pd.event_day_id, ep.event_id, ep.id, ep.full_name_snapshot
    INTO v_event_day_id, v_event_id, v_passenger_id, v_passenger_name
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    WHERE pd.id = v_alloc.passenger_day_id;

    SELECT ed.event_date, e.timezone, e.congregation_id,
           e.captain_checkin_enabled, e.helper_checkin_enabled
    INTO v_event_date, v_timezone, v_congregation_id,
         v_captain_enabled, v_helper_enabled
    FROM public.event_days ed
    JOIN public.events e ON e.id = ed.event_id
    WHERE ed.id = v_event_day_id;

    v_today_event := (pg_catalog.now() AT TIME ZONE COALESCE(v_timezone, 'America/Bahia'))::DATE;
    IF v_event_date > v_today_event THEN
        IF NOT COALESCE(p_confirm_early, false) THEN
            RAISE EXCEPTION 'EARLY_CHECKIN_BLOCKED';
        END IF;
        IF NOT public.is_event_coordinator(v_event_id) THEN
            RAISE EXCEPTION 'EARLY_CHECKIN_REQUIRES_COORDINATOR';
        END IF;
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role = 'BUS_CAPTAIN'::public.invitation_role
    ) INTO v_has_captain_role;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role = 'CAPTAIN_HELPER'::public.invitation_role
    ) INTO v_has_helper_role;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role IN (
            'BUS_CAPTAIN'::public.invitation_role,
            'COORDINATOR'::public.invitation_role,
            'COORDINATOR_HELPER'::public.invitation_role
        )
    ) INTO v_has_higher_or_captain_role;

    -- Capitão bloqueado quando flag do evento está desativada
    IF v_has_captain_role AND NOT COALESCE(v_captain_enabled, true)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.is_environment_admin(v_congregation_id) THEN
        RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_CAPTAIN';
    END IF;

    -- Correção Fase 1 (Seção 11): substituir no-op (NULL) por bloqueio efetivo
    -- quando o ajudante do capitão tem o toggle do evento desativado.
    IF v_has_helper_role AND NOT COALESCE(v_helper_enabled, false)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.is_environment_admin(v_congregation_id)
       AND NOT v_has_higher_or_captain_role THEN
        RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_HELPER';
    END IF;

    -- Autorização por veículo + operação (direção IDA/VOLTA não define operação)
    IF NOT public.can_operate_vehicle_check(
        v_event_id,
        v_alloc.vehicle_id,
        'perform_checkin'
    ) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    INSERT INTO public.check_ins (
        event_day_id,
        passenger_allocation_id,
        passenger_id,
        vehicle_id,
        trip_direction,
        outcome,
        performed_by,
        checked_in_at
    ) VALUES (
        v_event_day_id,
        v_alloc.id,
        v_passenger_id,
        v_alloc.vehicle_id,
        p_trip_direction,
        p_outcome,
        v_uid,
        pg_catalog.now()
    )
    ON CONFLICT (passenger_allocation_id, trip_direction) DO UPDATE SET
        outcome = EXCLUDED.outcome,
        checked_in_at = pg_catalog.now(),
        performed_by = v_uid
    RETURNING id INTO v_checkin_id;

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
        CASE
            WHEN p_outcome = 'ABSENT'::public.check_in_outcome THEN 'MARK_CHECKIN_ABSENT'
            ELSE 'PERFORM_CHECKIN'
        END,
        'check_ins',
        v_checkin_id,
        pg_catalog.jsonb_build_object(
            'passenger_id', v_passenger_id,
            'direction', p_trip_direction,
            'outcome', p_outcome,
            'vehicle_id', v_alloc.vehicle_id,
            'operation', 'perform_checkin',
            'auth_source', 'access_assignment_vehicles'
        ),
        pg_catalog.jsonb_build_object(
            'passenger_name', v_passenger_name,
            'early_checkin', (v_event_date > v_today_event)
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'checkin_id', v_checkin_id,
        'outcome', p_outcome
    );
END;
$$;

-- perform_checkin delega à implementação canônica com outcome = 'ATTENDED'
CREATE OR REPLACE FUNCTION public.perform_checkin(
    p_allocation_id UUID,
    p_trip_direction public.trip_direction,
    p_confirm_early BOOLEAN DEFAULT false
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    RETURN public.set_checkin_outcome(
        p_allocation_id,
        p_trip_direction,
        'ATTENDED'::public.check_in_outcome,
        p_confirm_early
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.revert_checkin(
    p_allocation_id UUID,
    p_trip_direction public.trip_direction
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_alloc public.passenger_allocations%ROWTYPE;
    v_event_id UUID;
    v_congregation_id UUID;
    v_passenger_name TEXT;
    v_captain_enabled BOOLEAN;
    v_helper_enabled BOOLEAN;
    v_has_captain_role BOOLEAN;
    v_has_helper_role BOOLEAN;
    v_has_higher_or_captain_role BOOLEAN;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_alloc
    FROM public.passenger_allocations
    WHERE id = p_allocation_id
    FOR UPDATE;

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE'::public.allocation_status THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT ep.event_id, e.congregation_id, ep.full_name_snapshot,
           e.captain_checkin_enabled, e.helper_checkin_enabled
    INTO v_event_id, v_congregation_id, v_passenger_name,
         v_captain_enabled, v_helper_enabled
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    JOIN public.events e ON e.id = ep.event_id
    WHERE pd.id = v_alloc.passenger_day_id;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role = 'BUS_CAPTAIN'::public.invitation_role
    ) INTO v_has_captain_role;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role = 'CAPTAIN_HELPER'::public.invitation_role
    ) INTO v_has_helper_role;

    SELECT EXISTS (
        SELECT 1 FROM public._active_access_roles_for_event(v_event_id) r
        WHERE r.role IN (
            'BUS_CAPTAIN'::public.invitation_role,
            'COORDINATOR'::public.invitation_role,
            'COORDINATOR_HELPER'::public.invitation_role
        )
    ) INTO v_has_higher_or_captain_role;

    IF v_has_captain_role AND NOT COALESCE(v_captain_enabled, true)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.is_environment_admin(v_congregation_id) THEN
        RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_CAPTAIN';
    END IF;

    IF v_has_helper_role AND NOT COALESCE(v_helper_enabled, false)
       AND NOT public.is_event_coordinator(v_event_id)
       AND NOT public.is_environment_admin(v_congregation_id)
       AND NOT v_has_higher_or_captain_role THEN
        RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_HELPER';
    END IF;

    -- Reverter registro (check-out / desfazer) usa perform_checkout independente da direção.
    IF NOT public.can_operate_vehicle_check(
        v_event_id,
        v_alloc.vehicle_id,
        'perform_checkout'
    ) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    DELETE FROM public.check_ins
    WHERE passenger_allocation_id = p_allocation_id
      AND trip_direction = p_trip_direction;

    INSERT INTO public.audit_logs (
        congregation_id,
        event_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        metadata
    ) VALUES (
        v_congregation_id,
        v_event_id,
        v_uid,
        'REVERT_CHECKIN',
        'check_ins',
        p_allocation_id,
        pg_catalog.jsonb_build_object(
            'passenger_name', v_passenger_name,
            'direction', p_trip_direction,
            'operation', 'perform_checkout',
            'auth_source', 'access_assignment_vehicles'
        )
    );

    RETURN pg_catalog.jsonb_build_object('success', true);
END;
$$;

-- =====================================================================
-- 8. PERMISSÕES, ALLOWLIST FECHADA E ESCOPO ALL_EVENTS (Seções 12 e 17)
-- =====================================================================

-- Helper interno: verifica se o chamador (não-admin) coordena TODOS os eventos
-- incluídos em uma atribuição específica/selecionada (jamais ALL_EVENTS).
CREATE OR REPLACE FUNCTION public._coordinator_covers_full_assignment(
    p_assignment_id UUID
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_scope TEXT;
    v_role public.invitation_role;
BEGIN
    SELECT a.scope_kind, a.role
    INTO v_scope, v_role
    FROM public.access_assignments a
    WHERE a.id = p_assignment_id;

    IF v_scope IS NULL OR v_scope = 'ALL_EVENTS' OR v_role = 'COORDINATOR'::public.invitation_role THEN
        RETURN false;
    END IF;

    -- Deve existir ao menos um evento vinculado e TODOS devem estar sob coordenação do chamador
    IF NOT EXISTS (
        SELECT 1 FROM public.access_assignment_events aae
        WHERE aae.assignment_id = p_assignment_id
    ) THEN
        RETURN false;
    END IF;

    RETURN NOT EXISTS (
        SELECT 1 FROM public.access_assignment_events aae
        WHERE aae.assignment_id = p_assignment_id
          AND NOT public.is_event_coordinator(aae.event_id)
    );
END;
$$;

-- Garantir leitura financeira obrigatória e vedar escrita financeira (manage_payments)
-- para COORDINATOR_HELPER em ambos os modelos (novo e legado).
CREATE OR REPLACE FUNCTION public.has_event_permission(
    p_event_id UUID,
    p_permission TEXT
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_cong UUID;
    v_role public.invitation_role;
    v_perm TEXT := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_permission, '')));
    v_assignment_id UUID;
BEGIN
    IF v_uid IS NULL OR p_event_id IS NULL OR v_perm = '' THEN
        RETURN false;
    END IF;

    SELECT congregation_id INTO v_cong FROM public.events WHERE id = p_event_id;
    IF v_cong IS NULL THEN
        RETURN false;
    END IF;

    IF public.is_environment_admin(v_cong) THEN
        RETURN true;
    END IF;

    IF public.is_event_coordinator(p_event_id) THEN
        RETURN true;
    END IF;

    FOR v_role, v_assignment_id IN
        SELECT r.role, r.assignment_id
        FROM public._active_access_roles_for_event(p_event_id) r
    LOOP
        IF v_role = 'COORDINATOR_HELPER'::public.invitation_role THEN
            -- Leitura financeira e de comprovantes/passagens: SEMPRE true (Seção 17)
            IF v_perm IN (
                'view_financial_data',
                'view_receipts',
                'view_passages',
                'view_passenger_lists',
                'view_event'
            ) THEN
                RETURN true;
            END IF;

            -- Escrita financeira NUNCA é concedida ao Ajudante do Coordenador
            IF v_perm IN ('manage_payments', 'manage_event', 'manage_event_staff') THEN
                RETURN false;
            END IF;

            IF EXISTS (
                SELECT 1 FROM public.access_assignment_permissions ap
                WHERE ap.assignment_id = v_assignment_id
                  AND ap.is_granted = true
                  AND (
                      ap.permission = v_perm
                      OR (v_perm = 'manage_passages' AND ap.permission IN (
                          'register_passages', 'edit_passages', 'delete_passages'
                      ))
                      OR (v_perm = 'manage_vehicles' AND ap.permission = 'create_vehicles')
                      OR (v_perm = 'edit_passenger_list' AND ap.permission = 'allocate_passengers')
                      OR (v_perm = 'export_lists' AND ap.permission = 'export_data')
                  )
            ) THEN
                RETURN true;
            END IF;
        ELSIF v_role IN (
            'BUS_CAPTAIN'::public.invitation_role,
            'CAPTAIN_HELPER'::public.invitation_role
        ) THEN
            IF v_perm IN (
                'view_financial_data',
                'view_receipts',
                'manage_payments',
                'perform_checkin',
                'perform_checkout'
            ) THEN
                RETURN false;
            END IF;
            IF v_perm IN (
                'view_event',
                'view_passages',
                'view_passenger_lists',
                'export_data',
                'export_lists'
            ) THEN
                RETURN true;
            END IF;
        END IF;
    END LOOP;

    -- Sem fallback para event_staff quando o usuário já ingressou no modelo access_assignments
    IF public.has_entered_access_assignment_model(v_cong) THEN
        RETURN false;
    END IF;

    SELECT es.role INTO v_role
    FROM public.event_staff es
    WHERE es.event_id = p_event_id AND es.user_id = v_uid
    LIMIT 1;

    IF v_role IS NULL THEN
        RETURN false;
    END IF;

    IF v_role = 'COORDINATOR_HELPER'::public.invitation_role THEN
        IF v_perm IN (
            'view_financial_data',
            'view_receipts',
            'view_passages',
            'view_passenger_lists',
            'view_event'
        ) THEN
            RETURN true;
        END IF;
        -- Mesmo no legado: não conceder manage_payments ao Ajudante do Coordenador
        IF v_perm IN ('manage_payments', 'manage_event', 'manage_event_staff') THEN
            RETURN false;
        END IF;
    END IF;

    IF v_role IN (
        'BUS_CAPTAIN'::public.invitation_role,
        'CAPTAIN_HELPER'::public.invitation_role
    ) THEN
        IF v_perm IN (
            'view_financial_data',
            'view_receipts',
            'manage_payments',
            'perform_checkin',
            'perform_checkout'
        ) THEN
            RETURN false;
        END IF;
        IF v_perm IN (
            'view_event',
            'view_passages',
            'view_passenger_lists',
            'export_data',
            'export_lists'
        ) THEN
            RETURN true;
        END IF;
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1
        FROM public.event_staff es
        JOIN public.event_staff_permissions esp ON esp.event_staff_id = es.id
        WHERE es.event_id = p_event_id
          AND es.user_id = v_uid
          AND esp.permission = v_perm
          AND esp.is_granted = true
    );
END;
$$;

-- Allowlist fechada em set_access_assignment_permission + proteção ALL_EVENTS
CREATE OR REPLACE FUNCTION public.set_access_assignment_permission(
    p_assignment_id UUID,
    p_permission TEXT,
    p_is_granted BOOLEAN
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_row public.access_assignments%ROWTYPE;
    v_perm TEXT := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_permission, '')));
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Leitura financeira obrigatória nunca pode ser desativada/configurada por esta RPC
    IF v_perm IN (
        'view_financial_data',
        'view_receipts',
        'view_passages',
        'view_passenger_lists'
    ) THEN
        RAISE EXCEPTION 'VIEW_FINANCIAL_NOT_CONFIGURABLE';
    END IF;

    SELECT * INTO v_row
    FROM public.access_assignments
    WHERE id = p_assignment_id
    FOR UPDATE;

    IF v_row.id IS NULL OR v_row.revoked_at IS NOT NULL THEN
        RAISE EXCEPTION 'ASSIGNMENT_NOT_FOUND';
    END IF;

    IF v_row.user_id = v_uid THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_SELF';
    END IF;

    IF v_row.role NOT IN (
        'COORDINATOR_HELPER'::public.invitation_role,
        'CAPTAIN_HELPER'::public.invitation_role
    ) THEN
        RAISE EXCEPTION 'PERMISSIONS_NOT_APPLICABLE';
    END IF;

    -- Allowlist fechada das 10 permissões operacionais da Etapa C (e flags de check para CAPTAIN_HELPER)
    IF v_row.role = 'COORDINATOR_HELPER'::public.invitation_role THEN
        IF v_perm NOT IN (
            'register_passages',
            'edit_passages',
            'delete_passages',
            'create_vehicles',
            'allocate_passengers',
            'export_data',
            'perform_checkin',
            'perform_checkout',
            'designate_captain',
            'designate_helper'
        ) THEN
            RAISE EXCEPTION 'INVALID_PERMISSION_KEY';
        END IF;
    ELSIF v_row.role = 'CAPTAIN_HELPER'::public.invitation_role THEN
        IF v_perm NOT IN ('perform_checkin', 'perform_checkout') THEN
            RAISE EXCEPTION 'INVALID_PERMISSION_KEY';
        END IF;
    END IF;

    -- Somente Admin altera ALL_EVENTS; Coordenador precisa cobrir TODOS os eventos da atribuição
    IF NOT public.is_environment_admin(v_row.congregation_id) THEN
        IF NOT public._coordinator_covers_full_assignment(p_assignment_id) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    INSERT INTO public.access_assignment_permissions (
        assignment_id, permission, is_granted
    ) VALUES (p_assignment_id, v_perm, COALESCE(p_is_granted, false))
    ON CONFLICT (assignment_id, permission) DO UPDATE
        SET is_granted = EXCLUDED.is_granted;

    RETURN pg_catalog.jsonb_build_object('success', true);
END;
$$;

-- Endurecer assign_event_access com a mesma allowlist fechada e validação de veículos/escopo
CREATE OR REPLACE FUNCTION public.assign_event_access(
    p_congregation_id UUID,
    p_user_id UUID,
    p_role public.invitation_role,
    p_scope_kind TEXT,
    p_event_ids UUID[] DEFAULT NULL,
    p_permissions JSONB DEFAULT '{}'::JSONB,
    p_vehicle_ids UUID[] DEFAULT NULL,
    p_check_in_authorized BOOLEAN DEFAULT false,
    p_check_out_authorized BOOLEAN DEFAULT false
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_assignment_id UUID;
    v_scope TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_scope_kind, '')));
    v_event_id UUID;
    v_vehicle_id UUID;
    v_veh_event UUID;
    v_perm TEXT;
    v_perm_norm TEXT;
    v_granted BOOLEAN;
    v_is_admin BOOLEAN;
    v_can_coord BOOLEAN := false;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_user_id IS NULL OR p_user_id = v_uid THEN
        RAISE EXCEPTION 'CANNOT_ASSIGN_SELF';
    END IF;

    IF p_role NOT IN (
        'COORDINATOR'::public.invitation_role,
        'COORDINATOR_HELPER'::public.invitation_role,
        'BUS_CAPTAIN'::public.invitation_role,
        'CAPTAIN_HELPER'::public.invitation_role
    ) THEN
        RAISE EXCEPTION 'INVALID_ROLE';
    END IF;

    IF v_scope NOT IN ('ALL_EVENTS', 'SELECTED_EVENTS', 'SPECIFIC_EVENT') THEN
        RAISE EXCEPTION 'INVALID_SCOPE';
    END IF;

    v_is_admin := public.is_environment_admin(p_congregation_id);
    IF NOT v_is_admin THEN
        -- Somente Admin concede COORDINATOR ou escopo ALL_EVENTS
        IF p_role = 'COORDINATOR'::public.invitation_role OR v_scope = 'ALL_EVENTS' THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
        IF p_event_ids IS NULL OR pg_catalog.array_length(p_event_ids, 1) IS NULL THEN
            RAISE EXCEPTION 'EVENT_SCOPE_REQUIRED';
        END IF;
        FOREACH v_event_id IN ARRAY p_event_ids LOOP
            IF NOT public.is_event_coordinator(v_event_id) THEN
                RAISE EXCEPTION 'PERMISSION_DENIED';
            END IF;
            IF (SELECT e.congregation_id FROM public.events e WHERE e.id = v_event_id)
               IS DISTINCT FROM p_congregation_id THEN
                RAISE EXCEPTION 'EVENT_NOT_FOUND';
            END IF;
        END LOOP;
        v_can_coord := true;
    END IF;

    IF NOT v_is_admin AND NOT v_can_coord THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.congregation_members cm
        WHERE cm.congregation_id = p_congregation_id
          AND cm.user_id = p_user_id
          AND cm.status = 'ACTIVE'
    ) THEN
        RAISE EXCEPTION 'TARGET_NOT_MEMBER';
    END IF;

    IF v_scope IN ('SELECTED_EVENTS', 'SPECIFIC_EVENT') THEN
        IF p_event_ids IS NULL OR pg_catalog.array_length(p_event_ids, 1) IS NULL THEN
            RAISE EXCEPTION 'EVENT_SCOPE_REQUIRED';
        END IF;
        IF v_scope = 'SPECIFIC_EVENT' AND pg_catalog.array_length(p_event_ids, 1) <> 1 THEN
            RAISE EXCEPTION 'SPECIFIC_EVENT_REQUIRES_ONE';
        END IF;
        FOREACH v_event_id IN ARRAY p_event_ids LOOP
            IF (SELECT e.congregation_id FROM public.events e WHERE e.id = v_event_id)
               IS DISTINCT FROM p_congregation_id THEN
                RAISE EXCEPTION 'EVENT_NOT_FOUND';
            END IF;
        END LOOP;
    END IF;

    -- Validar allowlist de permissões antes de inserir
    IF p_permissions IS NOT NULL AND pg_catalog.jsonb_typeof(p_permissions) = 'object' THEN
        FOR v_perm IN SELECT pg_catalog.jsonb_object_keys(p_permissions)
        LOOP
            v_perm_norm := pg_catalog.lower(pg_catalog.btrim(COALESCE(v_perm, '')));
            IF v_perm_norm IN (
                'view_financial_data', 'view_receipts', 'view_passages', 'view_passenger_lists'
            ) THEN
                RAISE EXCEPTION 'VIEW_FINANCIAL_NOT_CONFIGURABLE';
            END IF;
            IF p_role = 'COORDINATOR_HELPER'::public.invitation_role THEN
                IF v_perm_norm NOT IN (
                    'register_passages', 'edit_passages', 'delete_passages',
                    'create_vehicles', 'allocate_passengers', 'export_data',
                    'perform_checkin', 'perform_checkout',
                    'designate_captain', 'designate_helper'
                ) THEN
                    RAISE EXCEPTION 'INVALID_PERMISSION_KEY';
                END IF;
            ELSIF p_role = 'CAPTAIN_HELPER'::public.invitation_role THEN
                IF v_perm_norm NOT IN ('perform_checkin', 'perform_checkout') THEN
                    RAISE EXCEPTION 'INVALID_PERMISSION_KEY';
                END IF;
            ELSE
                RAISE EXCEPTION 'PERMISSIONS_NOT_APPLICABLE';
            END IF;
        END LOOP;
    END IF;

    -- Validar veículos pertencem ao ambiente e ao escopo de eventos
    IF p_vehicle_ids IS NOT NULL AND pg_catalog.array_length(p_vehicle_ids, 1) IS NOT NULL THEN
        IF p_role NOT IN (
            'BUS_CAPTAIN'::public.invitation_role,
            'CAPTAIN_HELPER'::public.invitation_role
        ) THEN
            RAISE EXCEPTION 'VEHICLES_NOT_APPLICABLE';
        END IF;
        FOREACH v_vehicle_id IN ARRAY p_vehicle_ids LOOP
            SELECT v.event_id INTO v_veh_event
            FROM public.vehicles v
            WHERE v.id = v_vehicle_id;

            IF v_veh_event IS NULL THEN
                RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
            END IF;

            IF (SELECT e.congregation_id FROM public.events e WHERE e.id = v_veh_event)
               IS DISTINCT FROM p_congregation_id THEN
                RAISE EXCEPTION 'VEHICLE_WRONG_ENVIRONMENT';
            END IF;

            IF v_scope <> 'ALL_EVENTS' AND NOT (v_veh_event = ANY(p_event_ids)) THEN
                RAISE EXCEPTION 'VEHICLE_NOT_IN_ASSIGNMENT_SCOPE';
            END IF;
        END LOOP;
    END IF;

    INSERT INTO public.access_assignments (
        congregation_id,
        user_id,
        role,
        scope_kind,
        check_in_authorized,
        check_out_authorized,
        created_by
    ) VALUES (
        p_congregation_id,
        p_user_id,
        p_role,
        v_scope,
        CASE
            WHEN p_role = 'CAPTAIN_HELPER'::public.invitation_role
            THEN COALESCE(p_check_in_authorized, false)
            ELSE false
        END,
        CASE
            WHEN p_role = 'CAPTAIN_HELPER'::public.invitation_role
            THEN COALESCE(p_check_out_authorized, false)
            ELSE false
        END,
        v_uid
    ) RETURNING id INTO v_assignment_id;

    IF v_scope IN ('SELECTED_EVENTS', 'SPECIFIC_EVENT') THEN
        FOREACH v_event_id IN ARRAY p_event_ids LOOP
            INSERT INTO public.access_assignment_events (assignment_id, event_id)
            VALUES (v_assignment_id, v_event_id)
            ON CONFLICT DO NOTHING;
        END LOOP;
    END IF;

    IF p_permissions IS NOT NULL AND pg_catalog.jsonb_typeof(p_permissions) = 'object' THEN
        FOR v_perm IN SELECT pg_catalog.jsonb_object_keys(p_permissions)
        LOOP
            v_perm_norm := pg_catalog.lower(pg_catalog.btrim(v_perm));
            v_granted := COALESCE((p_permissions ->> v_perm)::BOOLEAN, false);
            INSERT INTO public.access_assignment_permissions (
                assignment_id, permission, is_granted
            ) VALUES (v_assignment_id, v_perm_norm, v_granted)
            ON CONFLICT (assignment_id, permission) DO UPDATE
                SET is_granted = EXCLUDED.is_granted;
        END LOOP;
    END IF;

    IF p_vehicle_ids IS NOT NULL THEN
        FOREACH v_vehicle_id IN ARRAY p_vehicle_ids LOOP
            INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
            VALUES (v_assignment_id, v_vehicle_id)
            ON CONFLICT DO NOTHING;
        END LOOP;
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'assignment_id', v_assignment_id
    );
END;
$$;

-- Endurecer revoke_event_access, set_access_assignment_vehicles e set_captain_helper_check_flags:
-- Coordenador precisa cobrir TODOS os eventos da atribuição e nunca ALL_EVENTS.
CREATE OR REPLACE FUNCTION public.revoke_event_access(
    p_assignment_id UUID
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_row public.access_assignments%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_row
    FROM public.access_assignments
    WHERE id = p_assignment_id
    FOR UPDATE;

    IF v_row.id IS NULL THEN
        RAISE EXCEPTION 'ASSIGNMENT_NOT_FOUND';
    END IF;

    IF v_row.user_id = v_uid THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_SELF';
    END IF;

    IF NOT public.is_environment_admin(v_row.congregation_id) THEN
        IF NOT public._coordinator_covers_full_assignment(p_assignment_id) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    UPDATE public.access_assignments
    SET revoked_at = pg_catalog.now(), updated_at = pg_catalog.now()
    WHERE id = p_assignment_id;

    RETURN pg_catalog.jsonb_build_object('success', true, 'assignment_id', p_assignment_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.set_access_assignment_vehicles(
    p_assignment_id UUID,
    p_vehicle_ids UUID[]
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_row public.access_assignments%ROWTYPE;
    v_vehicle_id UUID;
    v_veh_event UUID;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_row
    FROM public.access_assignments
    WHERE id = p_assignment_id
    FOR UPDATE;

    IF v_row.id IS NULL OR v_row.revoked_at IS NOT NULL THEN
        RAISE EXCEPTION 'ASSIGNMENT_NOT_FOUND';
    END IF;

    IF v_row.user_id = v_uid THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_SELF';
    END IF;

    IF v_row.role NOT IN (
        'BUS_CAPTAIN'::public.invitation_role,
        'CAPTAIN_HELPER'::public.invitation_role
    ) THEN
        RAISE EXCEPTION 'VEHICLES_NOT_APPLICABLE';
    END IF;

    IF NOT public.is_environment_admin(v_row.congregation_id) THEN
        IF NOT public._coordinator_covers_full_assignment(p_assignment_id) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    IF p_vehicle_ids IS NOT NULL THEN
        FOREACH v_vehicle_id IN ARRAY p_vehicle_ids LOOP
            SELECT v.event_id INTO v_veh_event
            FROM public.vehicles v
            WHERE v.id = v_vehicle_id;

            IF v_veh_event IS NULL THEN
                RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
            END IF;

            IF (SELECT e.congregation_id FROM public.events e WHERE e.id = v_veh_event)
               IS DISTINCT FROM v_row.congregation_id THEN
                RAISE EXCEPTION 'VEHICLE_WRONG_ENVIRONMENT';
            END IF;

            IF v_row.scope_kind <> 'ALL_EVENTS'
               AND NOT EXISTS (
                   SELECT 1 FROM public.access_assignment_events aae
                   WHERE aae.assignment_id = p_assignment_id
                     AND aae.event_id = v_veh_event
               ) THEN
                RAISE EXCEPTION 'VEHICLE_NOT_IN_ASSIGNMENT_SCOPE';
            END IF;
        END LOOP;
    END IF;

    DELETE FROM public.access_assignment_vehicles
    WHERE assignment_id = p_assignment_id;

    IF p_vehicle_ids IS NOT NULL THEN
        FOREACH v_vehicle_id IN ARRAY p_vehicle_ids LOOP
            INSERT INTO public.access_assignment_vehicles (assignment_id, vehicle_id)
            VALUES (p_assignment_id, v_vehicle_id)
            ON CONFLICT DO NOTHING;
        END LOOP;
    END IF;

    RETURN pg_catalog.jsonb_build_object('success', true, 'assignment_id', p_assignment_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.set_captain_helper_check_flags(
    p_assignment_id UUID,
    p_check_in_authorized BOOLEAN,
    p_check_out_authorized BOOLEAN
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_row public.access_assignments%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_row
    FROM public.access_assignments
    WHERE id = p_assignment_id
    FOR UPDATE;

    IF v_row.id IS NULL OR v_row.revoked_at IS NOT NULL THEN
        RAISE EXCEPTION 'ASSIGNMENT_NOT_FOUND';
    END IF;

    IF v_row.user_id = v_uid THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_SELF';
    END IF;

    IF v_row.role <> 'CAPTAIN_HELPER'::public.invitation_role THEN
        RAISE EXCEPTION 'FLAGS_ONLY_FOR_CAPTAIN_HELPER';
    END IF;

    IF NOT public.is_environment_admin(v_row.congregation_id) THEN
        IF NOT public._coordinator_covers_full_assignment(p_assignment_id) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    UPDATE public.access_assignments
    SET check_in_authorized = COALESCE(p_check_in_authorized, false),
        check_out_authorized = COALESCE(p_check_out_authorized, false),
        updated_at = pg_catalog.now()
    WHERE id = p_assignment_id;

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'assignment_id', p_assignment_id,
        'check_in_authorized', COALESCE(p_check_in_authorized, false),
        'check_out_authorized', COALESCE(p_check_out_authorized, false)
    );
END;
$$;

-- =====================================================================
-- 9. ATUALIZAÇÃO DE RPCs OPERACIONAIS COM REGRAS COLO + PARADA (Seções 14 e 15)
-- =====================================================================

-- 9.1 RPC atômica e segura para atualizar stop_id de passenger_allocations (Seção 14)
CREATE OR REPLACE FUNCTION public.update_allocation_stop(
    p_allocation_id UUID,
    p_stop_id UUID DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_alloc public.passenger_allocations%ROWTYPE;
    v_event_id UUID;
    v_congregation_id UUID;
    v_event_status public.event_status;
    v_passenger_name TEXT;
    v_stop_vehicle_id UUID;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_alloc
    FROM public.passenger_allocations
    WHERE id = p_allocation_id
    FOR UPDATE;

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE'::public.allocation_status THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT ep.event_id, e.congregation_id, e.status, ep.full_name_snapshot
    INTO v_event_id, v_congregation_id, v_event_status, v_passenger_name
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    JOIN public.events e ON e.id = ep.event_id
    WHERE pd.id = v_alloc.passenger_day_id;

    IF v_event_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF v_event_status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- Permissão de alocação (Admin / Coordenador / allocate_passengers / edit_passenger_list)
    IF NOT public.is_event_coordinator(v_event_id)
       AND NOT public.has_event_permission(v_event_id, 'allocate_passengers')
       AND NOT public.has_event_permission(v_event_id, 'edit_passenger_list') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Validar que o veículo pertence ao evento da alocação
    IF NOT EXISTS (
        SELECT 1 FROM public.vehicles v
        WHERE v.id = v_alloc.vehicle_id
          AND v.event_id = v_event_id
    ) THEN
        RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
    END IF;

    -- Quando stop_id não é nulo, validar pertencimento estrito ao veículo/evento
    IF p_stop_id IS NOT NULL THEN
        SELECT vs.vehicle_id INTO v_stop_vehicle_id
        FROM public.vehicle_stops vs
        WHERE vs.id = p_stop_id;

        IF v_stop_vehicle_id IS NULL OR v_stop_vehicle_id <> v_alloc.vehicle_id THEN
            RAISE EXCEPTION 'STOP_NOT_FOUND_FOR_VEHICLE';
        END IF;
    END IF;

    UPDATE public.passenger_allocations
    SET stop_id = p_stop_id
    WHERE id = p_allocation_id;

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
        'UPDATE_ALLOCATION_STOP',
        'passenger_allocations',
        p_allocation_id,
        pg_catalog.jsonb_build_object('stop_id', v_alloc.stop_id),
        pg_catalog.jsonb_build_object('stop_id', p_stop_id),
        pg_catalog.jsonb_build_object(
            'vehicle_id', v_alloc.vehicle_id,
            'passenger_name', v_passenger_name
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'allocation_id', p_allocation_id,
        'stop_id', p_stop_id
    );
END;
$$;

-- 9.2 allocate_passenger (3 args): COLO não ocupa assento na contagem de capacidade
CREATE OR REPLACE FUNCTION public.allocate_passenger(
    p_passenger_day_id UUID,
    p_vehicle_id UUID,
    p_stop_id UUID DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_event_id UUID;
    v_congregation_id UUID;
    v_event_day_id UUID;
    v_vehicle_event_id UUID;
    v_event_status public.event_status;
    v_vehicle_status public.vehicle_status;
    v_local_capacity INTEGER;
    v_current_seat_count INTEGER;
    v_next_position INTEGER;
    v_allocation_id UUID;
    v_passenger_name TEXT;
    v_passenger_category public.passenger_category;
    v_vehicle_name TEXT;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT ep.event_id, e.congregation_id, pd.event_day_id,
           ep.full_name_snapshot, ep.category, e.status
    INTO v_event_id, v_congregation_id, v_event_day_id,
         v_passenger_name, v_passenger_category, v_event_status
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    JOIN public.events e ON e.id = ep.event_id
    WHERE pd.id = p_passenger_day_id;

    IF v_event_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF v_event_status IN ('ARCHIVED'::public.event_status, 'COMPLETED'::public.event_status) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    IF NOT public.has_event_permission(v_event_id, 'allocate_passengers')
       AND NOT public.has_event_permission(v_event_id, 'edit_passenger_list')
       AND NOT public.is_event_coordinator(v_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT v.event_id, v.local_capacity, v.name, v.status
    INTO v_vehicle_event_id, v_local_capacity, v_vehicle_name, v_vehicle_status
    FROM public.vehicles v
    WHERE v.id = p_vehicle_id
    FOR UPDATE;

    IF v_vehicle_event_id IS NULL OR v_vehicle_event_id <> v_event_id THEN
        RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
    END IF;

    IF v_vehicle_status <> 'ACTIVE'::public.vehicle_status THEN
        RAISE EXCEPTION 'VEHICLE_INACTIVE';
    END IF;

    IF p_stop_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.vehicle_stops vs
        WHERE vs.id = p_stop_id AND vs.vehicle_id = p_vehicle_id
    ) THEN
        RAISE EXCEPTION 'STOP_NOT_FOUND_FOR_VEHICLE';
    END IF;

    -- Contar apenas alocações ativas que ocupam assento (COLO não ocupa assento)
    IF public.passenger_occupies_seat(v_passenger_category) THEN
        SELECT pg_catalog.count(*)
        INTO v_current_seat_count
        FROM public.passenger_allocations pa
        JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
        JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
        WHERE pa.vehicle_id = p_vehicle_id
          AND pa.status = 'ACTIVE'::public.allocation_status
          AND pd.event_day_id = v_event_day_id
          AND public.passenger_occupies_seat(ep.category);

        IF v_current_seat_count >= v_local_capacity THEN
            RAISE EXCEPTION 'VEHICLE_FULL';
        END IF;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.passenger_allocations pa
        WHERE pa.passenger_day_id = p_passenger_day_id
          AND pa.status = 'ACTIVE'::public.allocation_status
    ) THEN
        RAISE EXCEPTION 'PASSENGER_ALREADY_ALLOCATED';
    END IF;

    SELECT COALESCE(pg_catalog.max(pa.position), 0) + 1
    INTO v_next_position
    FROM public.passenger_allocations pa
    JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
    WHERE pa.vehicle_id = p_vehicle_id
      AND pd.event_day_id = v_event_day_id;

    INSERT INTO public.passenger_allocations (
        passenger_day_id,
        vehicle_id,
        position,
        status,
        stop_id,
        assigned_by
    ) VALUES (
        p_passenger_day_id,
        p_vehicle_id,
        v_next_position,
        'ACTIVE'::public.allocation_status,
        p_stop_id,
        v_uid
    ) RETURNING id INTO v_allocation_id;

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
        'ALLOCATE_PASSENGER',
        'passenger_allocations',
        v_allocation_id,
        pg_catalog.jsonb_build_object(
            'vehicle_id', p_vehicle_id,
            'position', v_next_position,
            'stop_id', p_stop_id,
            'category', v_passenger_category
        ),
        pg_catalog.jsonb_build_object(
            'passenger_name', v_passenger_name,
            'vehicle_name', v_vehicle_name
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'allocation_id', v_allocation_id,
        'position', v_next_position
    );
END;
$$;

-- 9.3 relocate_passenger (3 args): COLO não ocupa assento na contagem do destino
CREATE OR REPLACE FUNCTION public.relocate_passenger(
    p_current_allocation_id UUID,
    p_target_vehicle_id UUID,
    p_stop_id UUID DEFAULT NULL
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_old_alloc public.passenger_allocations%ROWTYPE;
    v_passenger_day_id UUID;
    v_event_day_id UUID;
    v_event_id UUID;
    v_congregation_id UUID;
    v_source_vehicle_id UUID;
    v_target_capacity INTEGER;
    v_target_status public.vehicle_status;
    v_target_seat_count INTEGER;
    v_next_position INTEGER;
    v_new_allocation_id UUID;
    v_passenger_name TEXT;
    v_passenger_category public.passenger_category;
    v_source_vehicle_name TEXT;
    v_target_vehicle_name TEXT;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_old_alloc
    FROM public.passenger_allocations
    WHERE id = p_current_allocation_id
    FOR UPDATE;

    IF v_old_alloc.id IS NULL OR v_old_alloc.status <> 'ACTIVE'::public.allocation_status THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    v_source_vehicle_id := v_old_alloc.vehicle_id;
    v_passenger_day_id := v_old_alloc.passenger_day_id;

    IF v_source_vehicle_id = p_target_vehicle_id THEN
        RAISE EXCEPTION 'CANNOT_RELOCATE_TO_SAME_VEHICLE';
    END IF;

    SELECT ep.event_id, e.congregation_id, pd.event_day_id,
           ep.full_name_snapshot, ep.category
    INTO v_event_id, v_congregation_id, v_event_day_id,
         v_passenger_name, v_passenger_category
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    JOIN public.events e ON e.id = ep.event_id
    WHERE pd.id = v_passenger_day_id;

    IF NOT public.has_event_permission(v_event_id, 'allocate_passengers')
       AND NOT public.has_event_permission(v_event_id, 'edit_passenger_list')
       AND NOT public.is_event_coordinator(v_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Bloqueio em ordem determinística de UUID para evitar deadlocks
    IF v_source_vehicle_id < p_target_vehicle_id THEN
        PERFORM 1 FROM public.vehicles WHERE id = v_source_vehicle_id FOR UPDATE;
        PERFORM 1 FROM public.vehicles WHERE id = p_target_vehicle_id FOR UPDATE;
    ELSE
        PERFORM 1 FROM public.vehicles WHERE id = p_target_vehicle_id FOR UPDATE;
        PERFORM 1 FROM public.vehicles WHERE id = v_source_vehicle_id FOR UPDATE;
    END IF;

    SELECT v.name INTO v_source_vehicle_name
    FROM public.vehicles v WHERE v.id = v_source_vehicle_id;

    SELECT v.local_capacity, v.name, v.status
    INTO v_target_capacity, v_target_vehicle_name, v_target_status
    FROM public.vehicles v
    WHERE v.id = p_target_vehicle_id AND v.event_id = v_event_id;

    IF v_target_capacity IS NULL THEN
        RAISE EXCEPTION 'TARGET_VEHICLE_NOT_FOUND';
    END IF;

    IF v_target_status <> 'ACTIVE'::public.vehicle_status THEN
        RAISE EXCEPTION 'TARGET_VEHICLE_INACTIVE';
    END IF;

    IF p_stop_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.vehicle_stops vs
        WHERE vs.id = p_stop_id AND vs.vehicle_id = p_target_vehicle_id
    ) THEN
        RAISE EXCEPTION 'STOP_NOT_FOUND_FOR_VEHICLE';
    END IF;

    IF public.passenger_occupies_seat(v_passenger_category) THEN
        SELECT pg_catalog.count(*)
        INTO v_target_seat_count
        FROM public.passenger_allocations pa
        JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
        JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
        WHERE pa.vehicle_id = p_target_vehicle_id
          AND pa.status = 'ACTIVE'::public.allocation_status
          AND pd.event_day_id = v_event_day_id
          AND public.passenger_occupies_seat(ep.category);

        IF v_target_seat_count >= v_target_capacity THEN
            RAISE EXCEPTION 'VEHICLE_FULL';
        END IF;
    END IF;

    UPDATE public.passenger_allocations
    SET status = 'RELOCATED'::public.allocation_status,
        relocated_at = pg_catalog.now(),
        relocated_by = v_uid
    WHERE id = v_old_alloc.id;

    SELECT COALESCE(pg_catalog.max(pa.position), 0) + 1
    INTO v_next_position
    FROM public.passenger_allocations pa
    JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
    WHERE pa.vehicle_id = p_target_vehicle_id
      AND pd.event_day_id = v_event_day_id;

    INSERT INTO public.passenger_allocations (
        passenger_day_id,
        vehicle_id,
        position,
        status,
        stop_id,
        assigned_by,
        relocated_from_allocation_id
    ) VALUES (
        v_passenger_day_id,
        p_target_vehicle_id,
        v_next_position,
        'ACTIVE'::public.allocation_status,
        p_stop_id,
        v_uid,
        v_old_alloc.id
    ) RETURNING id INTO v_new_allocation_id;

    UPDATE public.passenger_allocations
    SET relocated_to_allocation_id = v_new_allocation_id
    WHERE id = v_old_alloc.id;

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
        'RELOCATE_PASSENGER',
        'passenger_allocations',
        v_new_allocation_id,
        pg_catalog.jsonb_build_object(
            'allocation_id', v_old_alloc.id,
            'vehicle_id', v_source_vehicle_id
        ),
        pg_catalog.jsonb_build_object(
            'allocation_id', v_new_allocation_id,
            'vehicle_id', p_target_vehicle_id,
            'position', v_next_position,
            'stop_id', p_stop_id
        ),
        pg_catalog.jsonb_build_object(
            'passenger_name', v_passenger_name,
            'source_vehicle_name', v_source_vehicle_name,
            'target_vehicle_name', v_target_vehicle_name
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'new_allocation_id', v_new_allocation_id,
        'position', v_next_position
    );
END;
$$;

-- 9.4 create_passage_group: reproduzir regra COLO (idade/isenção/obrigatórios) e rejeitar novo EXEMPT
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
    v_resp_person_id UUID;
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

    FOR v_pax IN SELECT * FROM pg_catalog.jsonb_array_elements(p_passengers) LOOP
        v_birth := NULL;
        v_resp_person_id := NULL;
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

        IF NULLIF(pg_catalog.btrim(COALESCE(v_pax->>'responsible_person_id', '')), '') IS NOT NULL THEN
            v_resp_person_id := public.try_parse_uuid(v_pax->>'responsible_person_id');
            IF v_resp_person_id IS NOT NULL AND NOT EXISTS (
                SELECT 1 FROM public.people rp
                WHERE rp.id = v_resp_person_id AND rp.congregation_id = v_congregation_id
            ) THEN
                v_resp_person_id := NULL;
            END IF;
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
            v_resp_person_id,
            v_pax->>'responsible_name',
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
            'passengers_count', pg_catalog.jsonb_array_length(p_passengers)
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

-- 9.5 update_passage_group: alinhar COLO, responsible_person_id, edit_passages e search_path=''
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
    v_pax JSONB;
    v_birth DATE;
    v_category_text TEXT;
    v_category public.passenger_category;
    v_event_pax_id UUID;
    v_person_id UUID;
    v_resp_person_id UUID;
    v_day_id TEXT;
    v_day_uuid UUID;
    v_kept_pax_ids UUID[] := ARRAY[]::UUID[];
    v_blocked_count INTEGER;
    v_removed_pax_id UUID;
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

    SELECT congregation_id INTO v_congregation_id
    FROM public.events WHERE id = p_event_id;

    UPDATE public.passages
    SET buyer_name_snapshot = pg_catalog.btrim(p_buyer_name),
        updated_at = pg_catalog.now()
    WHERE id = p_passage_id;

    FOR v_pax IN SELECT * FROM pg_catalog.jsonb_array_elements(p_passengers) LOOP
        v_event_pax_id := NULL;
        v_birth := NULL;
        v_resp_person_id := NULL;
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

        IF NULLIF(pg_catalog.btrim(COALESCE(v_pax->>'responsible_person_id', '')), '') IS NOT NULL THEN
            v_resp_person_id := public.try_parse_uuid(v_pax->>'responsible_person_id');
            IF v_resp_person_id IS NOT NULL AND NOT EXISTS (
                SELECT 1 FROM public.people rp
                WHERE rp.id = v_resp_person_id AND rp.congregation_id = v_congregation_id
            ) THEN
                v_resp_person_id := NULL;
            END IF;
        END IF;

        v_event_pax_id := public.try_parse_uuid(v_pax->>'id');

        IF v_event_pax_id IS NOT NULL THEN
            IF NOT EXISTS (
                SELECT 1 FROM public.passage_passengers pp
                JOIN public.event_passengers ep ON ep.id = pp.event_passenger_id
                WHERE pp.passage_id = p_passage_id
                  AND ep.event_id = p_event_id
                  AND ep.id = v_event_pax_id
            ) THEN
                RAISE EXCEPTION 'PASSENGER_DOES_NOT_BELONG_TO_PASSAGE';
            END IF;

            UPDATE public.event_passengers
            SET full_name_snapshot = pg_catalog.btrim(v_pax->>'name'),
                document_type_snapshot = v_pax->>'document_type',
                document_number_snapshot = v_pax->>'document_number',
                birth_date_snapshot = v_birth,
                category = v_category,
                responsible_person_id = v_resp_person_id,
                responsible_name_snapshot = v_pax->>'responsible_name',
                updated_at = pg_catalog.now()
            WHERE id = v_event_pax_id;

            SELECT pg_catalog.count(*) INTO v_blocked_count
            FROM public.passenger_days pd
            LEFT JOIN public.passenger_allocations pa ON pa.passenger_day_id = pd.id
            LEFT JOIN public.check_ins ci ON ci.passenger_allocation_id = pa.id
            WHERE pd.event_passenger_id = v_event_pax_id
              AND NOT (pd.event_day_id::TEXT IN (
                  SELECT pg_catalog.jsonb_array_elements_text(v_pax->'day_ids')
              ))
              AND (pa.id IS NOT NULL OR ci.id IS NOT NULL);

            IF v_blocked_count > 0 THEN
                RAISE EXCEPTION 'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY';
            END IF;

            DELETE FROM public.passenger_days
            WHERE event_passenger_id = v_event_pax_id
              AND NOT (event_day_id::TEXT IN (
                  SELECT pg_catalog.jsonb_array_elements_text(v_pax->'day_ids')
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

            v_kept_pax_ids := pg_catalog.array_append(v_kept_pax_ids, v_event_pax_id);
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
                v_resp_person_id,
                v_pax->>'responsible_name',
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

            v_kept_pax_ids := pg_catalog.array_append(v_kept_pax_ids, v_event_pax_id);
        END IF;
    END LOOP;

    FOR v_removed_pax_id IN
        SELECT pp.event_passenger_id
        FROM public.passage_passengers pp
        WHERE pp.passage_id = p_passage_id
          AND NOT (pp.event_passenger_id = ANY(v_kept_pax_ids))
    LOOP
        SELECT pg_catalog.count(*) INTO v_blocked_count
        FROM public.passenger_days pd
        LEFT JOIN public.passenger_allocations pa ON pa.passenger_day_id = pd.id
        LEFT JOIN public.check_ins ci ON ci.passenger_allocation_id = pa.id
        WHERE pd.event_passenger_id = v_removed_pax_id
          AND (pa.id IS NOT NULL OR ci.id IS NOT NULL);

        IF v_blocked_count > 0 THEN
            RAISE EXCEPTION 'REMOVED_PASSENGER_HAS_OPERATIONAL_RECORDS';
        END IF;

        DELETE FROM public.passage_passengers WHERE passage_id = p_passage_id AND event_passenger_id = v_removed_pax_id;
        DELETE FROM public.passenger_days WHERE event_passenger_id = v_removed_pax_id;
        DELETE FROM public.event_passengers WHERE id = v_removed_pax_id;
    END LOOP;

    RETURN pg_catalog.jsonb_build_object('success', true);
END;
$$;

-- =====================================================================
-- 10. STORAGE PRIVADO E COMPROVANTES FINANCEIROS (Seção 13)
-- =====================================================================

-- Validação canônica de acesso a paths em storage.objects do bucket payment-receipts
-- Formato exigido: <event_uuid>/<payment_uuid>/<filename>
CREATE OR REPLACE FUNCTION public.can_access_receipt_storage_path(
    p_object_name TEXT,
    p_action TEXT
) RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_name TEXT := COALESCE(p_object_name, '');
    v_action TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_action, '')));
    v_event_id UUID;
    v_payment_id UUID;
    v_file_part TEXT;
    v_real_event_id UUID;
BEGIN
    IF v_uid IS NULL OR v_name = '' THEN
        RETURN false;
    END IF;

    -- Bloquear traversal ou caminhos malformados
    IF pg_catalog.position('..' IN v_name) > 0 OR pg_catalog.left(v_name, 1) = '/' THEN
        RETURN false;
    END IF;

    v_event_id := public.try_parse_uuid(pg_catalog.split_part(v_name, '/', 1));
    v_payment_id := public.try_parse_uuid(pg_catalog.split_part(v_name, '/', 2));
    v_file_part := pg_catalog.btrim(pg_catalog.split_part(v_name, '/', 3));

    IF v_event_id IS NULL OR v_payment_id IS NULL OR v_file_part = '' THEN
        RETURN false;
    END IF;

    -- Confirmar que o pagamento pertence realmente ao evento informado no prefixo
    SELECT p.event_id
    INTO v_real_event_id
    FROM public.payments pay
    JOIN public.passages p ON p.id = pay.passage_id
    WHERE pay.id = v_payment_id;

    IF v_real_event_id IS NULL OR v_real_event_id <> v_event_id THEN
        RETURN false;
    END IF;

    IF v_action = 'SELECT' THEN
        -- Admin, Coordenador e Ajudante do Coordenador (view_receipts/view_financial_data)
        -- Capitão e membro básico recebem false.
        RETURN public.is_event_coordinator(v_event_id)
            OR public.has_event_permission(v_event_id, 'view_receipts')
            OR public.has_event_permission(v_event_id, 'view_financial_data');
    ELSIF v_action = 'INSERT' THEN
        -- Upload restrito a autoridade financeira (Admin / Coordenador / manage_payments)
        RETURN public.is_event_coordinator(v_event_id)
            OR public.has_event_permission(v_event_id, 'manage_payments');
    ELSIF v_action = 'DELETE' THEN
        RETURN public.is_event_coordinator(v_event_id);
    END IF;

    RETURN false;
END;
$$;

-- Políticas de storage.objects (TO authenticated, sem cast inseguro)
DROP POLICY IF EXISTS "Only financial staff can select payment receipts in storage" ON storage.objects;
CREATE POLICY "Only financial staff can select payment receipts in storage"
    ON storage.objects FOR SELECT
    TO authenticated
    USING (
        bucket_id = 'payment-receipts'
        AND public.can_access_receipt_storage_path(name, 'SELECT')
    );

DROP POLICY IF EXISTS "Financial staff can upload payment receipts to storage" ON storage.objects;
CREATE POLICY "Financial staff can upload payment receipts to storage"
    ON storage.objects FOR INSERT
    TO authenticated
    WITH CHECK (
        bucket_id = 'payment-receipts'
        AND public.can_access_receipt_storage_path(name, 'INSERT')
    );

DROP POLICY IF EXISTS "Coordinators can delete payment receipts from storage" ON storage.objects;
CREATE POLICY "Coordinators can delete payment receipts from storage"
    ON storage.objects FOR DELETE
    TO authenticated
    USING (
        bucket_id = 'payment-receipts'
        AND public.can_access_receipt_storage_path(name, 'DELETE')
    );

-- Políticas de public.payment_receipts (SELECT + INSERT + DELETE restritos, TO authenticated)
DROP POLICY IF EXISTS "Only financial staff can view receipts" ON public.payment_receipts;
CREATE POLICY "Only financial staff can view receipts"
    ON public.payment_receipts FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1
            FROM public.payments pay
            JOIN public.passages p ON p.id = pay.passage_id
            WHERE pay.id = payment_receipts.payment_id
              AND (
                  public.is_event_coordinator(p.event_id)
                  OR public.has_event_permission(p.event_id, 'view_receipts')
                  OR public.has_event_permission(p.event_id, 'view_financial_data')
              )
        )
    );

DROP POLICY IF EXISTS "Financial staff can insert receipt metadata" ON public.payment_receipts;
CREATE POLICY "Financial staff can insert receipt metadata"
    ON public.payment_receipts FOR INSERT
    TO authenticated
    WITH CHECK (
        uploaded_by = auth.uid()
        AND mime_type IN ('image/jpeg', 'image/png', 'image/webp', 'application/pdf')
        AND EXISTS (
            SELECT 1
            FROM public.payments pay
            JOIN public.passages p ON p.id = pay.passage_id
            WHERE pay.id = payment_receipts.payment_id
              AND pg_catalog.left(
                  payment_receipts.storage_path,
                  pg_catalog.length(p.event_id::TEXT || '/' || pay.id::TEXT || '/')
              ) = (p.event_id::TEXT || '/' || pay.id::TEXT || '/')
              AND (
                  public.is_event_coordinator(p.event_id)
                  OR public.has_event_permission(p.event_id, 'manage_payments')
              )
        )
    );

DROP POLICY IF EXISTS "Coordinators can delete receipt metadata" ON public.payment_receipts;
CREATE POLICY "Coordinators can delete receipt metadata"
    ON public.payment_receipts FOR DELETE
    TO authenticated
    USING (
        EXISTS (
            SELECT 1
            FROM public.payments pay
            JOIN public.passages p ON p.id = pay.passage_id
            WHERE pay.id = payment_receipts.payment_id
              AND public.is_event_coordinator(p.event_id)
        )
    );

-- =====================================================================
-- 11. AUDITORIA DE DEFAULT ACLs, PRIVILÉGIOS E rls_auto_enable (Seção 10)
-- =====================================================================

-- 11.1 Remover privilégios amplos de PUBLIC e anon sobre tabelas, views e sequências atuais
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC, anon;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC, anon;

-- 11.2 Reconstruir privilégios de menor privilégio para authenticated
-- (RLS continua exigido em todas as tabelas)
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM authenticated;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM authenticated;

GRANT SELECT, INSERT, UPDATE ON public.profiles TO authenticated;
GRANT SELECT ON public.congregations TO authenticated;
GRANT SELECT ON public.congregation_members TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.people TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.events TO authenticated;
GRANT SELECT ON public.event_days TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.vehicles TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.vehicle_stops TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.event_staff TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.event_staff_permissions TO authenticated;
GRANT SELECT ON public.invitations TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.event_passengers TO authenticated;
GRANT SELECT ON public.passenger_days TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.passages TO authenticated;
GRANT SELECT ON public.passage_passengers TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.payments TO authenticated;
GRANT SELECT, INSERT, DELETE ON public.payment_receipts TO authenticated;
GRANT SELECT ON public.passenger_allocations TO authenticated;
GRANT SELECT ON public.check_ins TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.notifications TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.notification_devices TO authenticated;
GRANT SELECT ON public.audit_logs TO authenticated;
GRANT SELECT ON public.access_assignments TO authenticated;
GRANT SELECT ON public.access_assignment_events TO authenticated;
GRANT SELECT ON public.access_assignment_permissions TO authenticated;
GRANT SELECT ON public.access_assignment_vehicles TO authenticated;

GRANT SELECT ON public.passage_financial_summary TO authenticated, service_role;
GRANT SELECT ON public.vehicle_daily_capacity_summary TO authenticated, service_role;
GRANT SELECT ON public.passenger_operational_list TO authenticated, service_role;

GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated;

-- 11.3 Default ACLs para objetos futuros (postgres + supabase_admin quando disponível)
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC, anon;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM PUBLIC, anon;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon;

DO $def_acl$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'postgres') THEN
        BEGIN
            EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC, anon';
            EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON SEQUENCES FROM PUBLIC, anon';
            EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon';
        EXCEPTION WHEN insufficient_privilege THEN
            RAISE NOTICE 'Sem privilégio para alterar default ACL de postgres neste ambiente.';
        END;
    END IF;

    IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_admin') THEN
        BEGIN
            EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC, anon';
            EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public REVOKE ALL ON SEQUENCES FROM PUBLIC, anon';
            EXECUTE 'ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon';
        EXCEPTION WHEN insufficient_privilege THEN
            RAISE NOTICE 'Sem privilégio para alterar default ACL de supabase_admin neste ambiente.';
        END;
    END IF;
END;
$def_acl$;

-- 11.4 Revogar EXECUTE em public.rls_auto_enable() sem desativar o event trigger ensure_rls
DO $rls_auto$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname = 'rls_auto_enable'
          AND pg_catalog.pg_get_function_identity_arguments(p.oid) = ''
    ) THEN
        EXECUTE 'REVOKE ALL ON FUNCTION public.rls_auto_enable() FROM PUBLIC, anon, authenticated';
    END IF;
END;
$rls_auto$;

-- =====================================================================
-- 12. REVOKE / GRANT EXPLÍCITOS DAS FUNÇÕES DESTA MIGRATION
-- =====================================================================

-- Funções puras de domínio e utilitário UUID
REVOKE ALL ON FUNCTION public.try_parse_uuid(TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_colo_fare_exempt(DATE, DATE, INTEGER) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.is_paying_passenger(public.passenger_category, DATE, DATE, INTEGER) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.passenger_occupies_seat(public.passenger_category) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.try_parse_uuid(TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_colo_fare_exempt(DATE, DATE, INTEGER) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_paying_passenger(public.passenger_category, DATE, DATE, INTEGER) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.passenger_occupies_seat(public.passenger_category) TO authenticated, service_role;

-- Helpers internos / triggers (jamais executáveis diretamente pelo app)
REVOKE ALL ON FUNCTION public.trg_fill_audit_log_congregation() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._coordinator_covers_full_assignment(UUID) FROM PUBLIC, anon, authenticated;

-- Helpers usados por policies RLS
REVOKE ALL ON FUNCTION public.can_manage_congregation_people(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.can_view_person(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.can_access_receipt_storage_path(TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_manage_congregation_people(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_view_person(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_access_receipt_storage_path(TEXT, TEXT) TO authenticated, service_role;

-- RPCs autenticadas
REVOKE ALL ON FUNCTION public.set_checkin_outcome(UUID, public.trip_direction, public.check_in_outcome, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.perform_checkin(UUID, public.trip_direction, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revert_checkin(UUID, public.trip_direction) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.update_allocation_stop(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.allocate_passenger(UUID, UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.relocate_passenger(UUID, UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_passage_group(UUID, TEXT, INTEGER, public.payment_method, JSONB, TEXT, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.update_passage_group(UUID, UUID, TEXT, public.payment_method, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_transport_event(TEXT, public.event_type, DATE, DATE, INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_environment_members(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.has_event_permission(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_access_assignment_permission(UUID, TEXT, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.assign_event_access(UUID, UUID, public.invitation_role, TEXT, UUID[], JSONB, UUID[], BOOLEAN, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_event_access(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_access_assignment_vehicles(UUID, UUID[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_captain_helper_check_flags(UUID, BOOLEAN, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_environment_invitation(TEXT, UUID, INTEGER, UUID) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.set_checkin_outcome(UUID, public.trip_direction, public.check_in_outcome, BOOLEAN) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.perform_checkin(UUID, public.trip_direction, BOOLEAN) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.revert_checkin(UUID, public.trip_direction) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_allocation_stop(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.allocate_passenger(UUID, UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.relocate_passenger(UUID, UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_passage_group(UUID, TEXT, INTEGER, public.payment_method, JSONB, TEXT, BOOLEAN) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_passage_group(UUID, UUID, TEXT, public.payment_method, JSONB) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_transport_event(TEXT, public.event_type, DATE, DATE, INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_environment_members(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.has_event_permission(UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_access_assignment_permission(UUID, TEXT, BOOLEAN) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.assign_event_access(UUID, UUID, public.invitation_role, TEXT, UUID[], JSONB, UUID[], BOOLEAN, BOOLEAN) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.revoke_event_access(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_access_assignment_vehicles(UUID, UUID[]) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_captain_helper_check_flags(UUID, BOOLEAN, BOOLEAN) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_environment_invitation(TEXT, UUID, INTEGER, UUID) TO authenticated, service_role;
