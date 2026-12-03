-- =====================================================================
-- Etapa D.2A: Segurança SQL de veículos e paradas
--
-- Objetivos:
-- 1. Endurecer `public.upsert_vehicle_with_stops`:
--    - SECURITY DEFINER com SET search_path = '' e qualificação explícita.
--    - Valida auth.uid() (PERMISSION_DENIED).
--    - Lock transacional FOR SHARE em `public.events` (EVENT_NOT_FOUND).
--    - Diferencia permissões:
--        * criação (p_vehicle_id IS NULL): Admin, Coordenador ou `create_vehicles`.
--        * edição (p_vehicle_id IS NOT NULL): Admin, Coordenador ou `manage_vehicles`.
--    - Bloqueia eventos ARCHIVED ou COMPLETED (EVENT_NOT_ACCEPTING_OPERATIONS).
--    - Valida nome não vazio (INVALID_VEHICLE_NAME), tipo, capacidades e payload
--      de paradas; impede contorno entre criação e edição.
--    - Preserva lock FOR UPDATE em `public.vehicles`, validação de capacidade
--      (CAPACITY_LESS_THAN_OCCUPANCY) e proteção de paradas com passageiros
--      (STOP_HAS_PASSENGERS), preservando também histórico de alocações.
--    - Registra auditoria completa em `public.audit_logs` com congregation_id,
--      actor_role real, before_data e after_data.
-- 2. Proteção contra exclusões físicas em `public.vehicles` e `public.vehicle_stops`:
--    - Revoga DELETE para PUBLIC, anon e authenticated.
--    - Remove policies FOR ALL e substitui por policies específicas sem DELETE.
--    - Instala triggers defensivos BEFORE DELETE para impedir exclusões físicas
--      diretas e cascatas destrutivas sobre alocações, check-ins e vínculos.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Endurecimento de `public.upsert_vehicle_with_stops`
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.upsert_vehicle_with_stops(
    p_vehicle_id UUID,
    p_event_id UUID,
    p_name TEXT,
    p_type public.vehicle_type,
    p_physical_capacity INTEGER,
    p_local_capacity INTEGER,
    p_stops JSONB DEFAULT '[]'::JSONB,
    p_reassign_stops JSONB DEFAULT '{}'::JSONB
) RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_event public.events%ROWTYPE;
    v_existing_veh public.vehicles%ROWTYPE;
    v_vehicle_id UUID := p_vehicle_id;
    v_is_create BOOLEAN := (p_vehicle_id IS NULL);
    v_is_admin BOOLEAN := false;
    v_is_coordinator BOOLEAN := false;
    v_actor_role TEXT;
    v_trimmed_name TEXT;
    v_stops_json JSONB;
    v_reassign_json JSONB;
    v_stop JSONB;
    v_stop_name TEXT;
    v_stop_seq INTEGER;
    v_stop_id UUID;
    v_old_stop_key TEXT;
    v_old_stop_id UUID;
    v_new_stop_text TEXT;
    v_new_stop_id UUID;
    v_kept_stop_ids UUID[] := ARRAY[]::UUID[];
    v_max_occupancy INTEGER := 0;
    v_blocked_count INTEGER := 0;
    v_historical_stop_refs INTEGER := 0;
    v_before_stops JSONB;
    v_after_stops JSONB;
    v_before_data JSONB := NULL;
    v_after_data JSONB;
    v_now TIMESTAMPTZ := pg_catalog.now();
BEGIN
    -- 1. Sessão obrigatória
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- 2. Existência e lock transacional do evento
    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    SELECT *
    INTO v_event
    FROM public.events AS e
    WHERE e.id = p_event_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    -- 3. Autorização diferenciada: criação (`create_vehicles`) vs edição (`manage_vehicles`)
    v_is_admin := public.is_environment_admin(v_event.congregation_id);
    v_is_coordinator := public.is_event_coordinator(p_event_id);

    IF v_is_create THEN
        IF NOT (
            v_is_admin
            OR v_is_coordinator
            OR public.has_event_permission(p_event_id, 'create_vehicles')
        ) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    ELSE
        IF NOT (
            v_is_admin
            OR v_is_coordinator
            OR public.has_event_permission(p_event_id, 'manage_vehicles')
        ) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    -- 4. Bloqueio de mutação em eventos encerrados ou arquivados
    IF v_event.status IN (
        'ARCHIVED'::public.event_status,
        'COMPLETED'::public.event_status
    ) THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    -- 5. Validações de entrada
    v_trimmed_name := pg_catalog.btrim(COALESCE(p_name, ''));
    IF v_trimmed_name = '' THEN
        RAISE EXCEPTION 'INVALID_VEHICLE_NAME';
    END IF;

    IF p_type IS NULL THEN
        RAISE EXCEPTION 'INVALID_VEHICLE_TYPE';
    END IF;

    IF p_physical_capacity IS NULL
       OR p_local_capacity IS NULL
       OR p_local_capacity <= 0
       OR p_local_capacity > p_physical_capacity THEN
        RAISE EXCEPTION 'INVALID_CAPACITY';
    END IF;

    v_stops_json := COALESCE(p_stops, '[]'::JSONB);
    IF pg_catalog.jsonb_typeof(v_stops_json) <> 'array' THEN
        RAISE EXCEPTION 'INVALID_STOPS_PAYLOAD';
    END IF;

    v_reassign_json := COALESCE(p_reassign_stops, '{}'::JSONB);
    IF pg_catalog.jsonb_typeof(v_reassign_json) <> 'object' THEN
        RAISE EXCEPTION 'INVALID_REASSIGN_STOPS_PAYLOAD';
    END IF;

    -- Pré-validar paradas antes de qualquer alteração
    FOR v_stop IN SELECT * FROM pg_catalog.jsonb_array_elements(v_stops_json) LOOP
        IF pg_catalog.jsonb_typeof(v_stop) <> 'object' THEN
            RAISE EXCEPTION 'INVALID_STOPS_PAYLOAD';
        END IF;

        v_stop_name := pg_catalog.btrim(COALESCE(v_stop->>'name', ''));
        IF v_stop_name = '' THEN
            RAISE EXCEPTION 'INVALID_STOP_NAME';
        END IF;

        BEGIN
            v_stop_seq := (v_stop->>'sequence')::INTEGER;
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'INVALID_STOP_SEQUENCE';
        END;

        IF v_stop_seq IS NULL OR v_stop_seq <= 0 THEN
            RAISE EXCEPTION 'INVALID_STOP_SEQUENCE';
        END IF;
    END LOOP;

    -- 6. Edição (lock FOR UPDATE + sem fallback para INSERT) vs Criação
    IF NOT v_is_create THEN
        SELECT *
        INTO v_existing_veh
        FROM public.vehicles AS v
        WHERE v.id = v_vehicle_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
        END IF;

        IF v_existing_veh.event_id <> p_event_id THEN
            RAISE EXCEPTION 'VEHICLE_DOES_NOT_BELONG_TO_EVENT';
        END IF;

        -- Snapshot anterior para auditoria
        SELECT COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'id', s.id,
                    'name', s.name,
                    'reference', s.reference,
                    'sequence', s.sequence
                )
                ORDER BY s.sequence, s.id
            ),
            '[]'::JSONB
        )
        INTO v_before_stops
        FROM public.vehicle_stops AS s
        WHERE s.vehicle_id = v_vehicle_id;

        v_before_data := pg_catalog.jsonb_build_object(
            'id', v_existing_veh.id,
            'event_id', v_existing_veh.event_id,
            'name', v_existing_veh.name,
            'type', v_existing_veh.type::TEXT,
            'physical_capacity', v_existing_veh.physical_capacity,
            'local_capacity', v_existing_veh.local_capacity,
            'status', v_existing_veh.status::TEXT,
            'stops_count', pg_catalog.jsonb_array_length(v_before_stops),
            'stops', v_before_stops
        );

        -- Proteção: impedir reduzir a capacidade local abaixo da ocupação ativa em qualquer dia
        SELECT COALESCE(pg_catalog.max(occ), 0)::INTEGER
        INTO v_max_occupancy
        FROM (
            SELECT pg_catalog.count(*)::INTEGER AS occ
            FROM public.passenger_allocations AS pa
            JOIN public.passenger_days AS pd ON pd.id = pa.passenger_day_id
            WHERE pa.vehicle_id = v_vehicle_id
              AND pa.status = 'ACTIVE'::public.allocation_status
            GROUP BY pd.event_day_id
        ) AS sub;

        IF p_local_capacity < v_max_occupancy THEN
            RAISE EXCEPTION 'CAPACITY_LESS_THAN_OCCUPANCY';
        END IF;

        UPDATE public.vehicles
        SET name = v_trimmed_name,
            type = p_type,
            physical_capacity = p_physical_capacity,
            local_capacity = p_local_capacity,
            updated_at = v_now
        WHERE id = v_vehicle_id;
    ELSE
        INSERT INTO public.vehicles (
            event_id,
            type,
            name,
            physical_capacity,
            local_capacity,
            status,
            created_by
        ) VALUES (
            p_event_id,
            p_type,
            v_trimmed_name,
            p_physical_capacity,
            p_local_capacity,
            'ACTIVE'::public.vehicle_status,
            v_uid
        ) RETURNING id INTO v_vehicle_id;
    END IF;

    -- 7. Reatribuições de paradas (somente alocações ATIVAS deste veículo; preserva histórico)
    FOR v_old_stop_key, v_new_stop_text IN
        SELECT * FROM pg_catalog.jsonb_each_text(v_reassign_json)
    LOOP
        BEGIN
            v_old_stop_id := v_old_stop_key::UUID;
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'OLD_STOP_DOES_NOT_BELONG_TO_VEHICLE';
        END;

        BEGIN
            v_new_stop_id := v_new_stop_text::UUID;
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'NEW_STOP_DOES_NOT_BELONG_TO_VEHICLE';
        END;

        IF NOT EXISTS (
            SELECT 1
            FROM public.vehicle_stops AS s
            WHERE s.id = v_old_stop_id
              AND s.vehicle_id = v_vehicle_id
        ) THEN
            RAISE EXCEPTION 'OLD_STOP_DOES_NOT_BELONG_TO_VEHICLE';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM public.vehicle_stops AS s
            WHERE s.id = v_new_stop_id
              AND s.vehicle_id = v_vehicle_id
        ) THEN
            RAISE EXCEPTION 'NEW_STOP_DOES_NOT_BELONG_TO_VEHICLE';
        END IF;

        UPDATE public.passenger_allocations
        SET stop_id = v_new_stop_id
        WHERE stop_id = v_old_stop_id
          AND vehicle_id = v_vehicle_id
          AND status = 'ACTIVE'::public.allocation_status;
    END LOOP;

    -- 8. Upsert de pontos de parada
    FOR v_stop IN SELECT * FROM pg_catalog.jsonb_array_elements(v_stops_json) LOOP
        v_stop_id := NULL;
        IF v_stop->>'id' IS NOT NULL AND v_stop->>'id' <> '' THEN
            BEGIN
                v_stop_id := (v_stop->>'id')::UUID;
            EXCEPTION WHEN OTHERS THEN
                v_stop_id := NULL;
            END;
        END IF;

        IF v_stop_id IS NOT NULL
           AND EXISTS (
               SELECT 1
               FROM public.vehicle_stops AS s
               WHERE s.id = v_stop_id
                 AND s.vehicle_id = v_vehicle_id
           ) THEN
            UPDATE public.vehicle_stops
            SET name = pg_catalog.btrim(v_stop->>'name'),
                reference = NULLIF(pg_catalog.btrim(COALESCE(v_stop->>'reference', '')), ''),
                sequence = (v_stop->>'sequence')::INTEGER,
                updated_at = v_now
            WHERE id = v_stop_id;

            v_kept_stop_ids := pg_catalog.array_append(v_kept_stop_ids, v_stop_id);
        ELSE
            INSERT INTO public.vehicle_stops (
                vehicle_id,
                name,
                reference,
                sequence
            ) VALUES (
                v_vehicle_id,
                pg_catalog.btrim(v_stop->>'name'),
                NULLIF(pg_catalog.btrim(COALESCE(v_stop->>'reference', '')), ''),
                (v_stop->>'sequence')::INTEGER
            ) RETURNING id INTO v_stop_id;

            v_kept_stop_ids := pg_catalog.array_append(v_kept_stop_ids, v_stop_id);
        END IF;
    END LOOP;

    -- 9. Bloquear remoção de paradas com passageiros ativos não reatribuídos
    SELECT pg_catalog.count(*)::INTEGER
    INTO v_blocked_count
    FROM public.passenger_allocations AS pa
    WHERE pa.vehicle_id = v_vehicle_id
      AND pa.status = 'ACTIVE'::public.allocation_status
      AND pa.stop_id IS NOT NULL
      AND NOT (pa.stop_id = ANY(v_kept_stop_ids));

    IF v_blocked_count > 0 THEN
        RAISE EXCEPTION 'STOP_HAS_PASSENGERS';
    END IF;

    -- Bloquear remoção de paradas referenciadas por alocações históricas
    -- (impede que ON DELETE SET NULL apague stop_id em registros históricos)
    SELECT pg_catalog.count(*)::INTEGER
    INTO v_historical_stop_refs
    FROM public.passenger_allocations AS pa
    WHERE pa.vehicle_id = v_vehicle_id
      AND pa.status <> 'ACTIVE'::public.allocation_status
      AND pa.stop_id IS NOT NULL
      AND NOT (pa.stop_id = ANY(v_kept_stop_ids));

    IF v_historical_stop_refs > 0 THEN
        RAISE EXCEPTION 'STOP_HAS_PASSENGERS';
    END IF;

    -- Remover somente paradas sem qualquer vínculo de alocação, sob autorização
    -- estritamente escopada à transação desta RPC SECURITY DEFINER
    PERFORM pg_catalog.set_config('sct.allow_vehicle_stop_delete', 'true', true);
    DELETE FROM public.vehicle_stops
    WHERE vehicle_id = v_vehicle_id
      AND NOT (id = ANY(v_kept_stop_ids));
    PERFORM pg_catalog.set_config('sct.allow_vehicle_stop_delete', 'false', true);

    -- 10. Auditoria completa (congregation_id, actor_role real, before_data e after_data)
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'id', s.id,
                'name', s.name,
                'reference', s.reference,
                'sequence', s.sequence
            )
            ORDER BY s.sequence, s.id
        ),
        '[]'::JSONB
    )
    INTO v_after_stops
    FROM public.vehicle_stops AS s
    WHERE s.vehicle_id = v_vehicle_id;

    v_after_data := pg_catalog.jsonb_build_object(
        'id', v_vehicle_id,
        'event_id', p_event_id,
        'name', v_trimmed_name,
        'type', p_type::TEXT,
        'physical_capacity', p_physical_capacity,
        'local_capacity', p_local_capacity,
        'status', COALESCE(v_existing_veh.status::TEXT, 'ACTIVE'),
        'stops_count', pg_catalog.jsonb_array_length(v_after_stops),
        'stops', v_after_stops
    );

    v_actor_role := CASE
        WHEN v_is_admin THEN 'ADMIN'
        WHEN v_is_coordinator THEN 'COORDINATOR'
        ELSE 'COORDINATOR_HELPER'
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
        p_event_id,
        v_uid,
        v_actor_role,
        CASE WHEN v_is_create THEN 'CREATE_VEHICLE' ELSE 'UPDATE_VEHICLE' END,
        'vehicles',
        v_vehicle_id,
        v_before_data,
        v_after_data,
        pg_catalog.jsonb_build_object(
            'operation', CASE WHEN v_is_create THEN 'CREATE' ELSE 'UPDATE' END
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'vehicle_id', v_vehicle_id
    );
END;
$$;

COMMENT ON FUNCTION public.upsert_vehicle_with_stops(
    UUID, UUID, TEXT, public.vehicle_type, INTEGER, INTEGER, JSONB, JSONB
) IS
    'Etapa D.2A: criação/edição transacional de veículos e paradas com '
    'permissões diferenciadas (create_vehicles vs manage_vehicles), bloqueio '
    'em eventos ARCHIVED/COMPLETED, lock FOR SHARE/FOR UPDATE, proteção de '
    'capacidade e paradas com alocações ativas ou históricas, e auditoria completa.';

REVOKE ALL ON FUNCTION public.upsert_vehicle_with_stops(
    UUID, UUID, TEXT, public.vehicle_type, INTEGER, INTEGER, JSONB, JSONB
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.upsert_vehicle_with_stops(
    UUID, UUID, TEXT, public.vehicle_type, INTEGER, INTEGER, JSONB, JSONB
) TO authenticated, service_role;

-- ---------------------------------------------------------------------
-- 2. Proteção contra exclusões físicas em `public.vehicles`
-- ---------------------------------------------------------------------
-- Camada 1: revogar DELETE direto e substituir a policy FOR ALL por
-- policies específicas sem DELETE (impede exclusão física via PostgREST
-- e evita ON DELETE CASCADE sobre vehicle_stops, passenger_allocations,
-- check_ins e access_assignment_vehicles, além de ON DELETE SET NULL em
-- event_staff e invitations).
REVOKE DELETE ON public.vehicles FROM PUBLIC, anon, authenticated;

DROP POLICY IF EXISTS "Staff with manage_vehicles can manage vehicles" ON public.vehicles;
DROP POLICY IF EXISTS "vehicles_insert_authorized" ON public.vehicles;
DROP POLICY IF EXISTS "vehicles_update_authorized" ON public.vehicles;
DROP POLICY IF EXISTS "vehicles_delete_authorized" ON public.vehicles;

CREATE POLICY "vehicles_insert_authorized"
    ON public.vehicles FOR INSERT
    TO authenticated
    WITH CHECK (
        EXISTS (
            SELECT 1
            FROM public.events AS e
            WHERE e.id = vehicles.event_id
              AND e.status NOT IN (
                  'ARCHIVED'::public.event_status,
                  'COMPLETED'::public.event_status
              )
              AND (
                  public.is_environment_admin(e.congregation_id)
                  OR public.is_event_coordinator(e.id)
                  OR public.has_event_permission(e.id, 'create_vehicles')
              )
        )
    );

CREATE POLICY "vehicles_update_authorized"
    ON public.vehicles FOR UPDATE
    TO authenticated
    USING (
        EXISTS (
            SELECT 1
            FROM public.events AS e
            WHERE e.id = vehicles.event_id
              AND e.status NOT IN (
                  'ARCHIVED'::public.event_status,
                  'COMPLETED'::public.event_status
              )
              AND (
                  public.is_environment_admin(e.congregation_id)
                  OR public.is_event_coordinator(e.id)
                  OR public.has_event_permission(e.id, 'manage_vehicles')
              )
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1
            FROM public.events AS e
            WHERE e.id = vehicles.event_id
              AND e.status NOT IN (
                  'ARCHIVED'::public.event_status,
                  'COMPLETED'::public.event_status
              )
              AND (
                  public.is_environment_admin(e.congregation_id)
                  OR public.is_event_coordinator(e.id)
                  OR public.has_event_permission(e.id, 'manage_vehicles')
              )
        )
    );

-- Camada 2: trigger defensivo BEFORE DELETE em `public.vehicles`.
-- - Bloqueia sempre em contexto `authenticated`/`anon`.
-- - Mesmo fora de contexto autenticado, bloqueia exclusão física se o
--   veículo possuir paradas, alocações, check-ins, vínculos de autorização
--   ou equipe/convites vinculados, salvo manutenção explícita de DBA com
--   `SET LOCAL sct.allow_vehicle_physical_delete = 'true'`.
CREATE OR REPLACE FUNCTION public.prevent_physical_vehicle_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_jwt_role TEXT := COALESCE(pg_catalog.current_setting('request.jwt.claim.role', true), '');
    v_allow_maintenance TEXT := COALESCE(pg_catalog.current_setting('sct.allow_vehicle_physical_delete', true), '');
    v_has_protected_records BOOLEAN := false;
BEGIN
    IF current_user IN ('authenticated', 'anon')
       OR v_jwt_role IN ('authenticated', 'anon') THEN
        RAISE EXCEPTION 'VEHICLE_PHYSICAL_DELETE_FORBIDDEN'
            USING ERRCODE = '42501';
    END IF;

    IF v_allow_maintenance = 'true' THEN
        RETURN OLD;
    END IF;

    SELECT (
        EXISTS (
            SELECT 1
            FROM public.vehicle_stops AS vs
            WHERE vs.vehicle_id = OLD.id
        )
        OR EXISTS (
            SELECT 1
            FROM public.passenger_allocations AS pa
            WHERE pa.vehicle_id = OLD.id
        )
        OR EXISTS (
            SELECT 1
            FROM public.check_ins AS ci
            WHERE ci.vehicle_id = OLD.id
        )
        OR EXISTS (
            SELECT 1
            FROM public.access_assignment_vehicles AS aav
            WHERE aav.vehicle_id = OLD.id
        )
        OR EXISTS (
            SELECT 1
            FROM public.event_staff AS es
            WHERE es.assigned_vehicle_id = OLD.id
        )
        OR EXISTS (
            SELECT 1
            FROM public.invitations AS inv
            WHERE inv.assigned_vehicle_id = OLD.id
        )
    ) INTO v_has_protected_records;

    IF v_has_protected_records THEN
        RAISE EXCEPTION 'VEHICLE_PHYSICAL_DELETE_FORBIDDEN'
            USING ERRCODE = 'P0001';
    END IF;

    RETURN OLD;
END;
$$;

COMMENT ON FUNCTION public.prevent_physical_vehicle_delete() IS
    'Etapa D.2A: impede exclusão física direta de public.vehicles por '
    'usuários authenticated/anon e bloqueia cascata acidental sobre paradas, '
    'alocações, check-ins, vínculos de autorização, equipe ou convites.';

REVOKE ALL ON FUNCTION public.prevent_physical_vehicle_delete()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_prevent_physical_vehicle_delete ON public.vehicles;
CREATE TRIGGER trg_prevent_physical_vehicle_delete
    BEFORE DELETE ON public.vehicles
    FOR EACH ROW
    EXECUTE FUNCTION public.prevent_physical_vehicle_delete();

-- ---------------------------------------------------------------------
-- 3. Proteção contra exclusões físicas em `public.vehicle_stops`
-- ---------------------------------------------------------------------
-- Camada 1: revogar DELETE direto e substituir a policy FOR ALL por
-- policies específicas sem DELETE (remoção controlada de parada sem
-- vínculos ocorre apenas via RPC `upsert_vehicle_with_stops`).
REVOKE DELETE ON public.vehicle_stops FROM PUBLIC, anon, authenticated;

DROP POLICY IF EXISTS "Coordinators and vehicle managers can manage vehicle stops" ON public.vehicle_stops;
DROP POLICY IF EXISTS "vehicle_stops_insert_authorized" ON public.vehicle_stops;
DROP POLICY IF EXISTS "vehicle_stops_update_authorized" ON public.vehicle_stops;
DROP POLICY IF EXISTS "vehicle_stops_delete_authorized" ON public.vehicle_stops;

CREATE POLICY "vehicle_stops_insert_authorized"
    ON public.vehicle_stops FOR INSERT
    TO authenticated
    WITH CHECK (
        EXISTS (
            SELECT 1
            FROM public.vehicles AS v
            JOIN public.events AS e ON e.id = v.event_id
            WHERE v.id = vehicle_stops.vehicle_id
              AND e.status NOT IN (
                  'ARCHIVED'::public.event_status,
                  'COMPLETED'::public.event_status
              )
              AND (
                  public.is_environment_admin(e.congregation_id)
                  OR public.is_event_coordinator(e.id)
                  OR public.has_event_permission(e.id, 'create_vehicles')
                  OR public.has_event_permission(e.id, 'manage_vehicles')
              )
        )
    );

CREATE POLICY "vehicle_stops_update_authorized"
    ON public.vehicle_stops FOR UPDATE
    TO authenticated
    USING (
        EXISTS (
            SELECT 1
            FROM public.vehicles AS v
            JOIN public.events AS e ON e.id = v.event_id
            WHERE v.id = vehicle_stops.vehicle_id
              AND e.status NOT IN (
                  'ARCHIVED'::public.event_status,
                  'COMPLETED'::public.event_status
              )
              AND (
                  public.is_environment_admin(e.congregation_id)
                  OR public.is_event_coordinator(e.id)
                  OR public.has_event_permission(e.id, 'manage_vehicles')
              )
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1
            FROM public.vehicles AS v
            JOIN public.events AS e ON e.id = v.event_id
            WHERE v.id = vehicle_stops.vehicle_id
              AND e.status NOT IN (
                  'ARCHIVED'::public.event_status,
                  'COMPLETED'::public.event_status
              )
              AND (
                  public.is_environment_admin(e.congregation_id)
                  OR public.is_event_coordinator(e.id)
                  OR public.has_event_permission(e.id, 'manage_vehicles')
              )
        )
    );

-- Camada 2: trigger defensivo BEFORE DELETE em `public.vehicle_stops`.
-- - Nunca permite DELETE quando current_user é authenticated/anon.
-- - Em contexto JWT authenticated/anon, só permite quando executado pela
--   RPC controlada `upsert_vehicle_with_stops` (current_user = owner +
--   sct.allow_vehicle_stop_delete = 'true').
-- - Bloqueia sempre a remoção de parada referenciada por qualquer alocação
--   (ativa ou histórica), impedindo que ON DELETE SET NULL altere histórico,
--   salvo manutenção explícita de DBA (`sct.allow_vehicle_physical_delete`).
CREATE OR REPLACE FUNCTION public.prevent_physical_vehicle_stop_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_jwt_role TEXT := COALESCE(pg_catalog.current_setting('request.jwt.claim.role', true), '');
    v_allow_rpc_delete TEXT := COALESCE(pg_catalog.current_setting('sct.allow_vehicle_stop_delete', true), '');
    v_allow_maintenance TEXT := COALESCE(pg_catalog.current_setting('sct.allow_vehicle_physical_delete', true), '');
BEGIN
    IF current_user IN ('authenticated', 'anon') THEN
        RAISE EXCEPTION 'VEHICLE_STOP_PHYSICAL_DELETE_FORBIDDEN'
            USING ERRCODE = '42501';
    END IF;

    IF v_jwt_role IN ('authenticated', 'anon')
       AND v_allow_rpc_delete <> 'true' THEN
        RAISE EXCEPTION 'VEHICLE_STOP_PHYSICAL_DELETE_FORBIDDEN'
            USING ERRCODE = '42501';
    END IF;

    IF v_allow_maintenance = 'true' THEN
        RETURN OLD;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.passenger_allocations AS pa
        WHERE pa.stop_id = OLD.id
    ) THEN
        RAISE EXCEPTION 'STOP_HAS_PASSENGERS'
            USING ERRCODE = 'P0001';
    END IF;

    RETURN OLD;
END;
$$;

COMMENT ON FUNCTION public.prevent_physical_vehicle_stop_delete() IS
    'Etapa D.2A: impede exclusão física direta de public.vehicle_stops por '
    'usuários authenticated/anon e bloqueia remoção de paradas vinculadas a '
    'alocações ativas ou históricas (evitando alteração via ON DELETE SET NULL).';

REVOKE ALL ON FUNCTION public.prevent_physical_vehicle_stop_delete()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_prevent_physical_vehicle_stop_delete ON public.vehicle_stops;
CREATE TRIGGER trg_prevent_physical_vehicle_stop_delete
    BEFORE DELETE ON public.vehicle_stops
    FOR EACH ROW
    EXECUTE FUNCTION public.prevent_physical_vehicle_stop_delete();
