-- =====================================================================
-- SISTEMA DE GESTÃO LOGÍSTICA DE TRANSPORTE PARA ASSEMBLEIAS E CONGRESSOS
-- MIGRATION 20261110000000_stops_and_captain_restrictions.sql
-- BACKEND SUPABASE: SEGURANÇA, PONTOS DE PARADA, RESTRIÇÕES DE CAPITÃO,
-- STORAGE PRIVADO, INTEGRIDADE TRANSACIONAL E GESTÃO DE EQUIPE
-- =====================================================================

-- 1. EXTENSÃO DA TABELA EVENTS (TOGGLES DE CHECK-IN E FUSO HORÁRIO)
ALTER TABLE public.events 
    ADD COLUMN IF NOT EXISTS captain_checkin_enabled BOOLEAN NOT NULL DEFAULT true,
    ADD COLUMN IF NOT EXISTS helper_checkin_enabled BOOLEAN NOT NULL DEFAULT false;

-- 2. EXTENSÃO DA TABELA PASSAGES (FLAG DEADLINE_BYPASS)
ALTER TABLE public.passages
    ADD COLUMN IF NOT EXISTS deadline_bypass BOOLEAN NOT NULL DEFAULT false;

-- 3. EXTENSÃO DA TABELA EVENT_STAFF (VÍNCULO EXPLÍCITO COM CADASTRO DE PESSOA)
ALTER TABLE public.event_staff
    ADD COLUMN IF NOT EXISTS person_id UUID REFERENCES public.people(id) ON DELETE SET NULL;

ALTER TABLE public.event_staff ALTER COLUMN user_id DROP NOT NULL;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'check_event_staff_identity'
    ) THEN
        ALTER TABLE public.event_staff ADD CONSTRAINT check_event_staff_identity CHECK (user_id IS NOT NULL OR person_id IS NOT NULL);
    END IF;
END $$;

ALTER TABLE public.event_staff DROP CONSTRAINT IF EXISTS unique_event_staff_user;
CREATE UNIQUE INDEX IF NOT EXISTS unique_event_staff_user ON public.event_staff(event_id, user_id) WHERE user_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS unique_event_staff_person ON public.event_staff(event_id, person_id) WHERE person_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_event_staff_person ON public.event_staff(person_id);
CREATE INDEX IF NOT EXISTS idx_event_staff_vehicle ON public.event_staff(assigned_vehicle_id);

-- 4. TABELA DE PONTOS DE PARADA POR VEÍCULO
-- A constraint unique é DEFERRABLE para permitir reordenação atômica sem colisões transitórias
CREATE TABLE IF NOT EXISTS public.vehicle_stops (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    vehicle_id UUID NOT NULL REFERENCES public.vehicles(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    reference TEXT,
    sequence INTEGER NOT NULL DEFAULT 1 CHECK (sequence > 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT unique_vehicle_stop_sequence UNIQUE (vehicle_id, sequence) DEFERRABLE INITIALLY DEFERRED
);

CREATE INDEX IF NOT EXISTS idx_vehicle_stops_vehicle ON public.vehicle_stops(vehicle_id);

-- 5. ATRIBUIÇÃO DE PONTO DE PARADA NA ALOCAÇÃO
ALTER TABLE public.passenger_allocations 
    ADD COLUMN IF NOT EXISTS stop_id UUID REFERENCES public.vehicle_stops(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS idx_allocations_stop ON public.passenger_allocations(stop_id);

-- 6. RLS POLICIES REFORÇADAS PARA VEHICLE_STOPS
ALTER TABLE public.vehicle_stops ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Event staff can view vehicle stops" ON public.vehicle_stops;
CREATE POLICY "Event staff can view vehicle stops"
    ON public.vehicle_stops FOR SELECT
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
    USING (
        EXISTS (
            SELECT 1 FROM public.vehicles v
            WHERE v.id = vehicle_stops.vehicle_id
              AND (
                  public.is_event_coordinator(v.event_id) OR
                  public.has_event_permission(v.event_id, 'manage_vehicles')
              )
        )
    );

-- 7. REFORÇO DE SEGURANÇA: STORAGE PRIVADO E DADOS FINANCEIROS
-- Atualiza bucket privado e allowed_mime_types no conflito
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'payment-receipts',
    'payment-receipts',
    false,
    10485760, -- 10MB
    ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
)
ON CONFLICT (id) DO UPDATE SET 
    public = false,
    file_size_limit = 10485760,
    allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf'];

-- Políticas do bucket: apenas coordenador e equipe financeira autorizada
DROP POLICY IF EXISTS "Only financial staff can select payment receipts in storage" ON storage.objects;
CREATE POLICY "Only financial staff can select payment receipts in storage"
    ON storage.objects FOR SELECT
    USING (
        bucket_id = 'payment-receipts' AND (
            public.is_event_coordinator((split_part(name, '/', 1))::UUID) OR
            public.has_event_permission((split_part(name, '/', 1))::UUID, 'view_receipts') OR
            public.has_event_permission((split_part(name, '/', 1))::UUID, 'view_financial_data')
        )
    );

-- Upload restrito estritamente a quem gerencia pagamentos (NÃO conceder a quem só tem manage_passages)
DROP POLICY IF EXISTS "Financial staff can upload payment receipts to storage" ON storage.objects;
CREATE POLICY "Financial staff can upload payment receipts to storage"
    ON storage.objects FOR INSERT
    WITH CHECK (
        bucket_id = 'payment-receipts' AND (
            public.is_event_coordinator((split_part(name, '/', 1))::UUID) OR
            public.has_event_permission((split_part(name, '/', 1))::UUID, 'manage_payments')
        )
    );

DROP POLICY IF EXISTS "Coordinators can delete payment receipts from storage" ON storage.objects;
CREATE POLICY "Coordinators can delete payment receipts from storage"
    ON storage.objects FOR DELETE
    USING (
        bucket_id = 'payment-receipts' AND
        public.is_event_coordinator((split_part(name, '/', 1))::UUID)
    );

-- 8. SINCRONIZAÇÃO EM TEMPO REAL (REALTIME)
ALTER PUBLICATION supabase_realtime ADD TABLE public.vehicle_stops;
ALTER PUBLICATION supabase_realtime ADD TABLE public.events;
ALTER PUBLICATION supabase_realtime ADD TABLE public.event_days;
ALTER PUBLICATION supabase_realtime ADD TABLE public.passages;
ALTER PUBLICATION supabase_realtime ADD TABLE public.payments;

-- =====================================================================
-- 9. FUNÇÕES RPC TRANSACIONAIS COM VALIDAÇÃO E SEGURANÇA RIGOROSAS
-- =====================================================================

-- 9.1 CRIAR EVENTO DE TRANSPORTE
CREATE OR REPLACE FUNCTION public.create_transport_event(
    p_theme TEXT,
    p_type event_type,
    p_start_date DATE,
    p_end_date DATE,
    p_daily_fare_cents INTEGER,
    p_minimum_paying_age INTEGER DEFAULT 6,
    p_passage_deadline TIMESTAMPTZ DEFAULT NULL,
    p_preliminary_list_deadline TIMESTAMPTZ DEFAULT NULL,
    p_final_list_deadline TIMESTAMPTZ DEFAULT NULL,
    p_congregation_id UUID DEFAULT NULL
) RETURNS JSONB AS $$
DECLARE
    v_congregation_id UUID := p_congregation_id;
    v_event_id UUID;
    v_curr_date DATE;
    v_seq INTEGER := 1;
    v_day_label TEXT;
    v_cong_count INTEGER;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_end_date < p_start_date THEN
        RAISE EXCEPTION 'INVALID_EVENT_DATES';
    END IF;

    IF p_daily_fare_cents < 0 THEN
        RAISE EXCEPTION 'INVALID_AMOUNT';
    END IF;

    -- Se congregação não foi especificada, verificar vínculos ativos do usuário
    IF v_congregation_id IS NULL THEN
        SELECT COUNT(*) INTO v_cong_count
        FROM public.congregation_members
        WHERE user_id = auth.uid()
          AND role IN ('ADMIN', 'COORDINATOR')
          AND status = 'ACTIVE';

        IF v_cong_count = 0 THEN
            RAISE EXCEPTION 'COORDINATOR_MEMBERSHIP_REQUIRED';
        ELSIF v_cong_count > 1 THEN
            RAISE EXCEPTION 'MULTIPLE_CONGREGATIONS_SPECIFY_ONE';
        ELSE
            SELECT congregation_id INTO v_congregation_id
            FROM public.congregation_members
            WHERE user_id = auth.uid()
              AND role IN ('ADMIN', 'COORDINATOR')
              AND status = 'ACTIVE'
            LIMIT 1;
        END IF;
    ELSE
        -- Validar autorização na congregação informada
        IF NOT EXISTS (
            SELECT 1 FROM public.congregation_members
            WHERE congregation_id = v_congregation_id
              AND user_id = auth.uid()
              AND role IN ('ADMIN', 'COORDINATOR')
              AND status = 'ACTIVE'
        ) THEN
            RAISE EXCEPTION 'PERMISSION_DENIED';
        END IF;
    END IF;

    -- Inserir evento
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
        trim(p_theme),
        p_start_date,
        p_end_date,
        p_daily_fare_cents,
        p_minimum_paying_age,
        p_passage_deadline,
        p_preliminary_list_deadline,
        p_final_list_deadline,
        'OPEN',
        auth.uid()
    ) RETURNING id INTO v_event_id;

    -- Gerar dias do evento sequencialmente
    v_curr_date := p_start_date;
    WHILE v_curr_date <= p_end_date LOOP
        v_day_label := 'Dia ' || v_seq || ' (' || to_char(v_curr_date, 'DD/MM') || ')';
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

    -- Vincular criador como coordenador do evento
    INSERT INTO public.event_staff (
        event_id,
        user_id,
        role
    ) VALUES (
        v_event_id,
        auth.uid(),
        'COORDINATOR'
    ) ON CONFLICT (event_id, user_id) DO UPDATE SET role = 'COORDINATOR';

    -- Trilha de auditoria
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
        auth.uid(),
        'COORDINATOR',
        'CREATE_EVENT',
        'events',
        v_event_id,
        jsonb_build_object(
            'theme', p_theme,
            'start_date', p_start_date,
            'end_date', p_end_date,
            'daily_fare_cents', p_daily_fare_cents
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'event_id', v_event_id
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 9.2 ATUALIZAR EVENTO DE TRANSPORTE COM REORDENAÇÃO SEGURA DE DIAS
CREATE OR REPLACE FUNCTION public.update_transport_event(
    p_event_id UUID,
    p_theme TEXT,
    p_type event_type,
    p_start_date DATE,
    p_end_date DATE,
    p_daily_fare_cents INTEGER,
    p_minimum_paying_age INTEGER,
    p_passage_deadline TIMESTAMPTZ,
    p_preliminary_list_deadline TIMESTAMPTZ,
    p_final_list_deadline TIMESTAMPTZ,
    p_captain_checkin_enabled BOOLEAN,
    p_helper_checkin_enabled BOOLEAN,
    p_status event_status
) RETURNS JSONB AS $$
DECLARE
    v_event public.events%ROWTYPE;
    v_curr_date DATE;
    v_seq INTEGER := 1;
    v_day_label TEXT;
    v_blocked_count INTEGER;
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

    -- Deletar dias removidos que não possuem passageiros
    DELETE FROM public.event_days
    WHERE event_id = p_event_id
      AND (event_date < p_start_date OR event_date > p_end_date);

    -- Atualização de sequência em duas etapas para evitar violação de unique (event_id, sequence_order)
    UPDATE public.event_days
    SET sequence_order = -sequence_order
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
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 9.3 ARQUIVAR EVENTO DE TRANSPORTE
CREATE OR REPLACE FUNCTION public.archive_transport_event(
    p_event_id UUID
) RETURNS JSONB AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    UPDATE public.events
    SET status = 'ARCHIVED',
        updated_at = now()
    WHERE id = p_event_id;

    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id
    ) VALUES (
        p_event_id,
        auth.uid(),
        'COORDINATOR',
        'ARCHIVE_EVENT',
        'events',
        p_event_id
    );

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 9.4 UPSERT VEÍCULO COM VALIDAÇÃO DE CAPACIDADE, PARADAS E REORDENAÇÃO SEGURA
CREATE OR REPLACE FUNCTION public.upsert_vehicle_with_stops(
    p_vehicle_id UUID,
    p_event_id UUID,
    p_name TEXT,
    p_type vehicle_type,
    p_physical_capacity INTEGER,
    p_local_capacity INTEGER,
    p_stops JSONB DEFAULT '[]'::JSONB,
    p_reassign_stops JSONB DEFAULT '{}'::JSONB
) RETURNS JSONB AS $$
DECLARE
    v_existing_veh public.vehicles%ROWTYPE;
    v_vehicle_id UUID := p_vehicle_id;
    v_stop JSONB;
    v_stop_id UUID;
    v_old_stop_key TEXT;
    v_new_stop_id UUID;
    v_kept_stop_ids UUID[] := ARRAY[]::UUID[];
    v_max_occupancy INTEGER := 0;
    v_blocked_count INTEGER;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id) AND 
       NOT public.has_event_permission(p_event_id, 'manage_vehicles') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_local_capacity <= 0 OR p_local_capacity > p_physical_capacity THEN
        RAISE EXCEPTION 'INVALID_CAPACITY';
    END IF;

    -- Se for veículo existente, bloqueia e valida propriedade no evento
    IF v_vehicle_id IS NOT NULL THEN
        SELECT * INTO v_existing_veh
        FROM public.vehicles
        WHERE id = v_vehicle_id
        FOR UPDATE;

        IF v_existing_veh.id IS NULL THEN
            RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
        END IF;

        IF v_existing_veh.event_id <> p_event_id THEN
            RAISE EXCEPTION 'VEHICLE_DOES_NOT_BELONG_TO_EVENT';
        END IF;

        -- Proteção: impedir reduzir a capacidade abaixo do número de passageiros já alocados em qualquer dia
        SELECT COALESCE(MAX(occ), 0) INTO v_max_occupancy FROM (
            SELECT COUNT(*) AS occ
            FROM public.passenger_allocations pa
            JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
            WHERE pa.vehicle_id = v_vehicle_id AND pa.status = 'ACTIVE'
            GROUP BY pd.event_day_id
        ) sub;

        IF p_local_capacity < v_max_occupancy THEN
            RAISE EXCEPTION 'CAPACITY_LESS_THAN_OCCUPANCY';
        END IF;

        UPDATE public.vehicles
        SET name = trim(p_name),
            type = p_type,
            physical_capacity = p_physical_capacity,
            local_capacity = p_local_capacity,
            updated_at = now()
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
            trim(p_name),
            p_physical_capacity,
            p_local_capacity,
            'ACTIVE',
            auth.uid()
        ) RETURNING id INTO v_vehicle_id;
    END IF;

    -- Processar reatribuições de paradas (somente para alocações deste veículo)
    FOR v_old_stop_key, v_new_stop_id IN SELECT * FROM jsonb_each_text(p_reassign_stops) LOOP
        -- Validar se parada antiga pertence a este veículo
        IF NOT EXISTS (SELECT 1 FROM public.vehicle_stops WHERE id = v_old_stop_key::UUID AND vehicle_id = v_vehicle_id) THEN
            RAISE EXCEPTION 'OLD_STOP_DOES_NOT_BELONG_TO_VEHICLE';
        END IF;
        -- Validar se parada nova pertence a este veículo
        IF NOT EXISTS (SELECT 1 FROM public.vehicle_stops WHERE id = v_new_stop_id AND vehicle_id = v_vehicle_id) THEN
            RAISE EXCEPTION 'NEW_STOP_DOES_NOT_BELONG_TO_VEHICLE';
        END IF;

        UPDATE public.passenger_allocations
        SET stop_id = v_new_stop_id
        WHERE stop_id = v_old_stop_key::UUID
          AND vehicle_id = v_vehicle_id;
    END LOOP;

    -- Processar pontos de parada
    FOR v_stop IN SELECT * FROM jsonb_array_elements(p_stops) LOOP
        v_stop_id := NULL;
        IF v_stop->>'id' IS NOT NULL AND v_stop->>'id' <> '' THEN
            BEGIN
                v_stop_id := (v_stop->>'id')::UUID;
            EXCEPTION WHEN OTHERS THEN
                v_stop_id := NULL;
            END;
        END IF;

        IF v_stop_id IS NOT NULL AND EXISTS (SELECT 1 FROM public.vehicle_stops WHERE id = v_stop_id AND vehicle_id = v_vehicle_id) THEN
            UPDATE public.vehicle_stops
            SET name = trim(v_stop->>'name'),
                reference = NULLIF(trim(v_stop->>'reference'), ''),
                sequence = (v_stop->>'sequence')::INTEGER,
                updated_at = now()
            WHERE id = v_stop_id;
            v_kept_stop_ids := array_append(v_kept_stop_ids, v_stop_id);
        ELSE
            INSERT INTO public.vehicle_stops (
                vehicle_id,
                name,
                reference,
                sequence
            ) VALUES (
                v_vehicle_id,
                trim(v_stop->>'name'),
                NULLIF(trim(v_stop->>'reference'), ''),
                (v_stop->>'sequence')::INTEGER
            ) RETURNING id INTO v_stop_id;
            v_kept_stop_ids := array_append(v_kept_stop_ids, v_stop_id);
        END IF;
    END LOOP;

    -- Bloquear remoção de paradas antigas que ainda tenham passageiros ativos não reatribuídos
    SELECT COUNT(*)
    INTO v_blocked_count
    FROM public.passenger_allocations pa
    WHERE pa.vehicle_id = v_vehicle_id
      AND pa.status = 'ACTIVE'
      AND pa.stop_id IS NOT NULL
      AND NOT (pa.stop_id = ANY(v_kept_stop_ids));

    IF v_blocked_count > 0 THEN
        RAISE EXCEPTION 'STOP_HAS_PASSENGERS';
    END IF;

    -- Deletar paradas não mantidas
    DELETE FROM public.vehicle_stops
    WHERE vehicle_id = v_vehicle_id
      AND NOT (id = ANY(v_kept_stop_ids));

    -- Auditoria
    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        after_data
    ) VALUES (
        p_event_id,
        auth.uid(),
        'UPSERT_VEHICLE',
        'vehicles',
        v_vehicle_id,
        jsonb_build_object(
            'name', p_name,
            'physical_capacity', p_physical_capacity,
            'local_capacity', p_local_capacity,
            'stops_count', array_length(v_kept_stop_ids, 1)
        )
    );

    RETURN jsonb_build_object('success', true, 'vehicle_id', v_vehicle_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 9.5 SUBSTITUIR DIAS DO PASSAGEIRO COM VALIDAÇÃO DE EVENTO E HISTÓRICO
CREATE OR REPLACE FUNCTION public.replace_passenger_days(
    p_event_passenger_id UUID,
    p_day_ids UUID[]
) RETURNS JSONB AS $$
DECLARE
    v_event_id UUID;
    v_valid_days_count INTEGER;
    v_blocked_count INTEGER;
    v_day_id UUID;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_day_ids IS NULL OR array_length(p_day_ids, 1) = 0 THEN
        RAISE EXCEPTION 'DAY_IDS_EMPTY';
    END IF;

    SELECT event_id INTO v_event_id
    FROM public.event_passengers
    WHERE id = p_event_passenger_id;

    IF v_event_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF NOT public.is_event_coordinator(v_event_id) AND 
       NOT public.has_event_permission(v_event_id, 'manage_passengers') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Verificar se todos os dias pertencem ao evento do passageiro
    SELECT COUNT(DISTINCT id) INTO v_valid_days_count
    FROM public.event_days
    WHERE event_id = v_event_id AND id = ANY(p_day_ids);

    IF v_valid_days_count <> array_length(p_day_ids, 1) THEN
        RAISE EXCEPTION 'INVALID_EVENT_DAYS';
    END IF;

    -- Bloquear remoção que apague alocações ou check-ins históricos por efeito cascata
    SELECT COUNT(*)
    INTO v_blocked_count
    FROM public.passenger_days pd
    LEFT JOIN public.passenger_allocations pa ON pa.passenger_day_id = pd.id
    LEFT JOIN public.check_ins ci ON ci.passenger_allocation_id = pa.id
    WHERE pd.event_passenger_id = p_event_passenger_id
      AND NOT (pd.event_day_id = ANY(p_day_ids))
      AND (pa.id IS NOT NULL OR ci.id IS NOT NULL);

    IF v_blocked_count > 0 THEN
        RAISE EXCEPTION 'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY';
    END IF;

    -- Deletar dias antigos sem histórico operacional
    DELETE FROM public.passenger_days
    WHERE event_passenger_id = p_event_passenger_id
      AND NOT (event_day_id = ANY(p_day_ids));

    -- Inserir novos dias
    FOREACH v_day_id IN ARRAY p_day_ids LOOP
        INSERT INTO public.passenger_days (
            event_passenger_id,
            event_day_id
        ) VALUES (
            p_event_passenger_id,
            v_day_id
        ) ON CONFLICT (event_passenger_id, event_day_id) DO NOTHING;
    END LOOP;

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 9.6 CRIAR GRUPO DE PASSAGENS E PASSAGEIROS (CÁLCULO FINANCEIRO SEGURO NO SERVIDOR)
CREATE OR REPLACE FUNCTION public.create_passage_group(
    p_event_id UUID,
    p_buyer_name TEXT,
    p_paid_cents INTEGER,
    p_payment_method payment_method,
    p_passengers JSONB,
    p_notes TEXT DEFAULT NULL,
    p_confirm_bypass BOOLEAN DEFAULT false
) RETURNS JSONB AS $$
DECLARE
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
    v_age INTEGER;
    v_is_exempt BOOLEAN;
    v_day_count INTEGER;
    v_expected_cents INTEGER := 0;
    v_day_uuid UUID;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_paid_cents < 0 THEN
        RAISE EXCEPTION 'INVALID_AMOUNT';
    END IF;

    IF p_passengers IS NULL OR jsonb_array_length(p_passengers) = 0 THEN
        RAISE EXCEPTION 'PASSENGERS_REQUIRED';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id) AND 
       NOT public.has_event_permission(p_event_id, 'manage_passages') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT congregation_id, passage_deadline, daily_fare_cents, minimum_paying_age, start_date
    INTO v_congregation_id, v_deadline, v_daily_fare, v_min_age, v_event_start
    FROM public.events
    WHERE id = p_event_id;

    IF v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    -- Validação de prazo: bypass exige papel de COORDENADOR e autorização explícita
    IF v_deadline IS NOT NULL AND now() > v_deadline THEN
        IF NOT p_confirm_bypass THEN
            RAISE EXCEPTION 'DEADLINE_PASSED';
        END IF;
        IF NOT public.is_event_coordinator(p_event_id) THEN
            RAISE EXCEPTION 'DEADLINE_BYPASS_REQUIRES_COORDINATOR';
        END IF;
    END IF;

    -- Criar ou localizar comprador no cadastro mestre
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
            trim(p_buyer_name),
            public.normalize_text(p_buyer_name)
        ) RETURNING id INTO v_buyer_person_id;
    END IF;

    -- Inserir grupo de passagens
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
        trim(p_buyer_name),
        'ACTIVE',
        p_confirm_bypass,
        auth.uid()
    ) RETURNING id INTO v_passage_id;

    -- Processar cada passageiro
    FOR v_pax IN SELECT * FROM jsonb_array_elements(p_passengers) LOOP
        v_birth := NULL;
        IF v_pax->>'birth_date' IS NOT NULL AND v_pax->>'birth_date' <> '' THEN
            v_birth := (v_pax->>'birth_date')::DATE;
        END IF;

        -- Validar todos os dias contra o evento
        IF v_pax->'day_ids' IS NOT NULL THEN
            FOR v_day_id IN SELECT * FROM jsonb_array_elements_text(v_pax->'day_ids') LOOP
                v_day_uuid := v_day_id::UUID;
                IF NOT EXISTS (SELECT 1 FROM public.event_days WHERE id = v_day_uuid AND event_id = p_event_id) THEN
                    RAISE EXCEPTION 'DAY_DOES_NOT_BELONG_TO_EVENT';
                END IF;
            END LOOP;
        END IF;

        -- Cálculo financeiro estrito no servidor
        v_day_count := COALESCE(jsonb_array_length(v_pax->'day_ids'), 0);
        IF v_birth IS NOT NULL THEN
            v_age := public.calculate_age_on_date(v_birth, v_event_start);
        ELSE
            v_age := NULL;
        END IF;

        v_is_exempt := (v_age IS NOT NULL AND v_age < v_min_age) OR (v_pax->>'category' = 'EXEMPT');
        IF NOT v_is_exempt THEN
            v_expected_cents := v_expected_cents + (v_day_count * v_daily_fare);
        END IF;

        -- Localizar ou criar pessoa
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
                trim(v_pax->>'name'),
                public.normalize_text(v_pax->>'name'),
                v_pax->>'document_type',
                v_pax->>'document_number',
                v_birth
            ) RETURNING id INTO v_person_id;
        END IF;

        -- Inserir passageiro do evento
        INSERT INTO public.event_passengers (
            event_id,
            person_id,
            full_name_snapshot,
            document_type_snapshot,
            document_number_snapshot,
            birth_date_snapshot,
            category,
            responsible_name_snapshot,
            status
        ) VALUES (
            p_event_id,
            v_person_id,
            trim(v_pax->>'name'),
            v_pax->>'document_type',
            v_pax->>'document_number',
            v_birth,
            (v_pax->>'category')::passenger_category,
            v_pax->>'responsible_name',
            'ACTIVE'
        ) RETURNING id INTO v_event_pax_id;

        -- Inserir dias
        IF v_pax->'day_ids' IS NOT NULL THEN
            FOR v_day_id IN SELECT * FROM jsonb_array_elements_text(v_pax->'day_ids') LOOP
                INSERT INTO public.passenger_days (
                    event_passenger_id,
                    event_day_id
                ) VALUES (
                    v_event_pax_id,
                    v_day_id::UUID
                ) ON CONFLICT (event_passenger_id, event_day_id) DO NOTHING;
            END LOOP;
        END IF;

        -- Vincular passageiro à passagem
        INSERT INTO public.passage_passengers (
            passage_id,
            event_passenger_id
        ) VALUES (
            v_passage_id,
            v_event_pax_id
        );
    END LOOP;

    -- Inserir pagamento inicial se fornecido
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
            auth.uid()
        );
    END IF;

    -- Auditoria
    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        after_data,
        metadata
    ) VALUES (
        p_event_id,
        auth.uid(),
        'CREATE_PASSAGE_GROUP',
        'passages',
        v_passage_id,
        jsonb_build_object(
            'buyer', p_buyer_name,
            'paid_cents', p_paid_cents,
            'expected_cents', v_expected_cents,
            'passengers_count', jsonb_array_length(p_passengers)
        ),
        jsonb_build_object(
            'deadline_bypass', p_confirm_bypass
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'passage_id', v_passage_id,
        'expected_cents', v_expected_cents
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 9.7 ATUALIZAR GRUPO DE PASSAGENS COM SUPORTE A NOVOS, MODIFICADOS E REMOVIDOS
CREATE OR REPLACE FUNCTION public.update_passage_group(
    p_passage_id UUID,
    p_event_id UUID,
    p_buyer_name TEXT,
    p_payment_method payment_method,
    p_passengers JSONB
) RETURNS JSONB AS $$
DECLARE
    v_passage public.passages%ROWTYPE;
    v_congregation_id UUID;
    v_pax JSONB;
    v_birth DATE;
    v_event_pax_id UUID;
    v_person_id UUID;
    v_day_id TEXT;
    v_day_uuid UUID;
    v_kept_pax_ids UUID[] := ARRAY[]::UUID[];
    v_blocked_count INTEGER;
    v_removed_pax_id UUID;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Bloquear passagem para edição
    SELECT * INTO v_passage
    FROM public.passages
    WHERE id = p_passage_id AND event_id = p_event_id
    FOR UPDATE;

    IF v_passage.id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id) AND 
       NOT public.has_event_permission(p_event_id, 'manage_passages') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT congregation_id INTO v_congregation_id
    FROM public.events WHERE id = p_event_id;

    UPDATE public.passages
    SET buyer_name_snapshot = trim(p_buyer_name),
        updated_at = now()
    WHERE id = p_passage_id;

    -- Processar passageiros da lista
    FOR v_pax IN SELECT * FROM jsonb_array_elements(p_passengers) LOOP
        -- Reinicialização estrita de variável a cada iteração
        v_event_pax_id := NULL;
        v_birth := NULL;
        IF v_pax->>'birth_date' IS NOT NULL AND v_pax->>'birth_date' <> '' THEN
            v_birth := (v_pax->>'birth_date')::DATE;
        END IF;

        -- Validar se dias pertencem ao evento
        IF v_pax->'day_ids' IS NOT NULL THEN
            FOR v_day_id IN SELECT * FROM jsonb_array_elements_text(v_pax->'day_ids') LOOP
                v_day_uuid := v_day_id::UUID;
                IF NOT EXISTS (SELECT 1 FROM public.event_days WHERE id = v_day_uuid AND event_id = p_event_id) THEN
                    RAISE EXCEPTION 'DAY_DOES_NOT_BELONG_TO_EVENT';
                END IF;
            END LOOP;
        END IF;

        IF v_pax->>'id' IS NOT NULL AND v_pax->>'id' <> '' THEN
            BEGIN
                v_event_pax_id := (v_pax->>'id')::UUID;
            EXCEPTION WHEN OTHERS THEN
                v_event_pax_id := NULL;
            END;
        END IF;

        -- Se for passageiro existente, validar vínculo com a passagem e o evento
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
            SET full_name_snapshot = trim(v_pax->>'name'),
                document_type_snapshot = v_pax->>'document_type',
                document_number_snapshot = v_pax->>'document_number',
                birth_date_snapshot = v_birth,
                category = (v_pax->>'category')::passenger_category,
                responsible_name_snapshot = v_pax->>'responsible_name',
                updated_at = now()
            WHERE id = v_event_pax_id;

            -- Bloquear remoção de dias com histórico operacional
            SELECT COUNT(*) INTO v_blocked_count
            FROM public.passenger_days pd
            LEFT JOIN public.passenger_allocations pa ON pa.passenger_day_id = pd.id
            LEFT JOIN public.check_ins ci ON ci.passenger_allocation_id = pa.id
            WHERE pd.event_passenger_id = v_event_pax_id
              AND NOT (pd.event_day_id::TEXT IN (SELECT jsonb_array_elements_text(v_pax->'day_ids')))
              AND (pa.id IS NOT NULL OR ci.id IS NOT NULL);

            IF v_blocked_count > 0 THEN
                RAISE EXCEPTION 'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY';
            END IF;

            -- Sincronizar dias
            DELETE FROM public.passenger_days
            WHERE event_passenger_id = v_event_pax_id
              AND NOT (event_day_id::TEXT IN (SELECT jsonb_array_elements_text(v_pax->'day_ids')));

            IF v_pax->'day_ids' IS NOT NULL THEN
                FOR v_day_id IN SELECT * FROM jsonb_array_elements_text(v_pax->'day_ids') LOOP
                    INSERT INTO public.passenger_days (
                        event_passenger_id,
                        event_day_id
                    ) VALUES (
                        v_event_pax_id,
                        v_day_id::UUID
                    ) ON CONFLICT (event_passenger_id, event_day_id) DO NOTHING;
                END LOOP;
            END IF;

            v_kept_pax_ids := array_append(v_kept_pax_ids, v_event_pax_id);
        ELSE
            -- Inserção de novo passageiro adicionado durante a edição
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
                    trim(v_pax->>'name'),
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
                responsible_name_snapshot,
                status
            ) VALUES (
                p_event_id,
                v_person_id,
                trim(v_pax->>'name'),
                v_pax->>'document_type',
                v_pax->>'document_number',
                v_birth,
                (v_pax->>'category')::passenger_category,
                v_pax->>'responsible_name',
                'ACTIVE'
            ) RETURNING id INTO v_event_pax_id;

            IF v_pax->'day_ids' IS NOT NULL THEN
                FOR v_day_id IN SELECT * FROM jsonb_array_elements_text(v_pax->'day_ids') LOOP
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

            v_kept_pax_ids := array_append(v_kept_pax_ids, v_event_pax_id);
        END IF;
    END LOOP;

    -- Processar passageiros removidos da passagem
    FOR v_removed_pax_id IN 
        SELECT pp.event_passenger_id 
        FROM public.passage_passengers pp
        WHERE pp.passage_id = p_passage_id
          AND NOT (pp.event_passenger_id = ANY(v_kept_pax_ids))
    LOOP
        -- Se o passageiro removido possui alocações ou check-ins, não pode ser deletado silenciosamente
        SELECT COUNT(*) INTO v_blocked_count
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

    -- Pagamentos NÃO são apagados nem recriados (preservados integralmente)

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 9.8 ALLOCATE_PASSENGER COM BLOQUEIO DETERMINÍSTICO E VALIDAÇÃO DE ESTADO
CREATE OR REPLACE FUNCTION public.allocate_passenger(
    p_passenger_day_id UUID,
    p_vehicle_id UUID,
    p_stop_id UUID DEFAULT NULL
) RETURNS JSONB AS $$
DECLARE
    v_event_id UUID;
    v_vehicle_event_id UUID;
    v_event_status event_status;
    v_vehicle_status vehicle_status;
    v_local_capacity INTEGER;
    v_current_active_count INTEGER;
    v_next_position INTEGER;
    v_allocation_id UUID;
    v_caller_role TEXT;
    v_passenger_name TEXT;
    v_vehicle_name TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Validar passenger_day e evento
    SELECT ep.event_id, ep.full_name_snapshot, e.status
    INTO v_event_id, v_passenger_name, v_event_status
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    JOIN public.events e ON e.id = ep.event_id
    WHERE pd.id = p_passenger_day_id;

    IF v_event_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_NOT_FOUND';
    END IF;

    IF v_event_status IN ('ARCHIVED', 'COMPLETED') THEN
        RAISE EXCEPTION 'EVENT_NOT_ACCEPTING_OPERATIONS';
    END IF;

    IF NOT public.has_event_permission(v_event_id, 'edit_passenger_list') AND 
       NOT public.is_event_coordinator(v_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Bloquear veículo com FOR UPDATE antes de ler capacidade
    SELECT v.event_id, v.local_capacity, v.name, v.status
    INTO v_vehicle_event_id, v_local_capacity, v_vehicle_name, v_vehicle_status
    FROM public.vehicles v
    WHERE v.id = p_vehicle_id
    FOR UPDATE;

    IF v_vehicle_event_id IS NULL OR v_vehicle_event_id <> v_event_id THEN
        RAISE EXCEPTION 'VEHICLE_NOT_FOUND';
    END IF;

    IF v_vehicle_status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'VEHICLE_INACTIVE';
    END IF;

    IF p_stop_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.vehicle_stops WHERE id = p_stop_id AND vehicle_id = p_vehicle_id
    ) THEN
        RAISE EXCEPTION 'STOP_NOT_FOUND_FOR_VEHICLE';
    END IF;

    -- Verificar ocupação ativa no dia
    SELECT COUNT(*)
    INTO v_current_active_count
    FROM public.passenger_allocations pa
    JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
    WHERE pa.vehicle_id = p_vehicle_id
      AND pa.status = 'ACTIVE'
      AND pd.event_day_id = (SELECT event_day_id FROM public.passenger_days WHERE id = p_passenger_day_id);

    IF v_current_active_count >= v_local_capacity THEN
        RAISE EXCEPTION 'VEHICLE_FULL';
    END IF;

    -- Verificar índice parcial único
    IF EXISTS (
        SELECT 1 FROM public.passenger_allocations 
        WHERE passenger_day_id = p_passenger_day_id AND status = 'ACTIVE'
    ) THEN
        RAISE EXCEPTION 'PASSENGER_ALREADY_ALLOCATED';
    END IF;

    SELECT COALESCE(MAX(position), 0) + 1
    INTO v_next_position
    FROM public.passenger_allocations
    WHERE vehicle_id = p_vehicle_id
      AND passenger_day_id IN (
          SELECT id FROM public.passenger_days 
          WHERE event_day_id = (SELECT event_day_id FROM public.passenger_days WHERE id = p_passenger_day_id)
      );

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
        'ACTIVE',
        p_stop_id,
        auth.uid()
    ) RETURNING id INTO v_allocation_id;

    SELECT role::TEXT INTO v_caller_role
    FROM public.event_staff
    WHERE event_id = v_event_id AND user_id = auth.uid();

    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        after_data,
        metadata
    ) VALUES (
        v_event_id,
        auth.uid(),
        v_caller_role,
        'ALLOCATE_PASSENGER',
        'passenger_allocations',
        v_allocation_id,
        jsonb_build_object(
            'vehicle_id', p_vehicle_id,
            'position', v_next_position,
            'stop_id', p_stop_id
        ),
        jsonb_build_object(
            'passenger_name', v_passenger_name,
            'vehicle_name', v_vehicle_name
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'allocation_id', v_allocation_id,
        'position', v_next_position
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 9.9 RELOCATE_PASSENGER: RESOLUÇÃO DE CONFLITO COM ÍNDICE ÚNICO E BLOQUEIO DETERMINÍSTICO
CREATE OR REPLACE FUNCTION public.relocate_passenger(
    p_current_allocation_id UUID,
    p_target_vehicle_id UUID,
    p_stop_id UUID DEFAULT NULL
) RETURNS JSONB AS $$
DECLARE
    v_old_alloc public.passenger_allocations%ROWTYPE;
    v_passenger_day_id UUID;
    v_event_id UUID;
    v_source_vehicle_id UUID;
    v_target_capacity INTEGER;
    v_target_status vehicle_status;
    v_target_active_count INTEGER;
    v_next_position INTEGER;
    v_new_allocation_id UUID;
    v_caller_role TEXT;
    v_passenger_name TEXT;
    v_source_vehicle_name TEXT;
    v_target_vehicle_name TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_old_alloc
    FROM public.passenger_allocations
    WHERE id = p_current_allocation_id FOR UPDATE;

    IF v_old_alloc.id IS NULL OR v_old_alloc.status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    v_source_vehicle_id := v_old_alloc.vehicle_id;
    v_passenger_day_id := v_old_alloc.passenger_day_id;

    IF v_source_vehicle_id = p_target_vehicle_id THEN
        RAISE EXCEPTION 'CANNOT_RELOCATE_TO_SAME_VEHICLE';
    END IF;

    SELECT ep.event_id, ep.full_name_snapshot
    INTO v_event_id, v_passenger_name
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    WHERE pd.id = v_passenger_day_id;

    IF NOT public.has_event_permission(v_event_id, 'edit_passenger_list') AND 
       NOT public.is_event_coordinator(v_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Adquirir bloqueios nos dois veículos em ordem determinística de UUID (previne deadlocks concorrentes)
    IF v_source_vehicle_id < p_target_vehicle_id THEN
        PERFORM 1 FROM public.vehicles WHERE id = v_source_vehicle_id FOR UPDATE;
        PERFORM 1 FROM public.vehicles WHERE id = p_target_vehicle_id FOR UPDATE;
    ELSE
        PERFORM 1 FROM public.vehicles WHERE id = p_target_vehicle_id FOR UPDATE;
        PERFORM 1 FROM public.vehicles WHERE id = v_source_vehicle_id FOR UPDATE;
    END IF;

    -- Ler dados e capacidade do veículo de destino APÓS o bloqueio
    SELECT v.local_capacity, v.name, v.status
    INTO v_target_capacity, v_target_vehicle_name, v_target_status
    FROM public.vehicles v
    WHERE v.id = p_target_vehicle_id AND v.event_id = v_event_id;

    IF v_target_capacity IS NULL THEN
        RAISE EXCEPTION 'TARGET_VEHICLE_NOT_FOUND';
    END IF;

    IF v_target_status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'TARGET_VEHICLE_INACTIVE';
    END IF;

    IF p_stop_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.vehicle_stops WHERE id = p_stop_id AND vehicle_id = p_target_vehicle_id
    ) THEN
        RAISE EXCEPTION 'STOP_NOT_FOUND_FOR_VEHICLE';
    END IF;

    SELECT COUNT(*)
    INTO v_target_active_count
    FROM public.passenger_allocations pa
    JOIN public.passenger_days pd ON pd.id = pa.passenger_day_id
    WHERE pa.vehicle_id = p_target_vehicle_id
      AND pa.status = 'ACTIVE'
      AND pd.event_day_id = (SELECT event_day_id FROM public.passenger_days WHERE id = v_passenger_day_id);

    IF v_target_active_count >= v_target_capacity THEN
        RAISE EXCEPTION 'VEHICLE_FULL';
    END IF;

    -- CORREÇÃO CRÍTICA DO ÍNDICE ÚNICO idx_unique_active_passenger_day_allocation:
    -- 1º Atualizar a alocação anterior para RELOCATED (liberando a unicidade ativa)
    UPDATE public.passenger_allocations
    SET status = 'RELOCATED',
        relocated_at = now(),
        relocated_by = auth.uid()
    WHERE id = v_old_alloc.id;

    SELECT COALESCE(MAX(position), 0) + 1
    INTO v_next_position
    FROM public.passenger_allocations
    WHERE vehicle_id = p_target_vehicle_id
      AND passenger_day_id IN (
          SELECT id FROM public.passenger_days 
          WHERE event_day_id = (SELECT event_day_id FROM public.passenger_days WHERE id = v_passenger_day_id)
      );

    -- 2º Inserir a nova alocação como ACTIVE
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
        'ACTIVE',
        p_stop_id,
        auth.uid(),
        v_old_alloc.id
    ) RETURNING id INTO v_new_allocation_id;

    -- 3º Atualizar o apontamento na alocação antiga
    UPDATE public.passenger_allocations
    SET relocated_to_allocation_id = v_new_allocation_id
    WHERE id = v_old_alloc.id;

    -- Trilha de auditoria
    SELECT role::TEXT INTO v_caller_role
    FROM public.event_staff
    WHERE event_id = v_event_id AND user_id = auth.uid();

    SELECT name INTO v_source_vehicle_name FROM public.vehicles WHERE id = v_source_vehicle_id;

    INSERT INTO public.audit_logs (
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
        v_event_id,
        auth.uid(),
        v_caller_role,
        'RELOCATE_PASSENGER',
        'passenger_allocations',
        v_new_allocation_id,
        jsonb_build_object('source_allocation_id', v_old_alloc.id, 'source_vehicle_id', v_source_vehicle_id),
        jsonb_build_object('target_allocation_id', v_new_allocation_id, 'target_vehicle_id', p_target_vehicle_id, 'stop_id', p_stop_id),
        jsonb_build_object('passenger_name', v_passenger_name, 'source_vehicle', v_source_vehicle_name, 'target_vehicle', v_target_vehicle_name)
    );

    RETURN jsonb_build_object(
        'success', true,
        'new_allocation_id', v_new_allocation_id,
        'position', v_next_position
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 9.10 PERFORM_CHECKIN: RESTRIÇÃO RIGOROSA DE CAPITÃO/AJUDANTE E CHECK-IN ANTECIPADO
CREATE OR REPLACE FUNCTION public.perform_checkin(
    p_allocation_id UUID,
    p_trip_direction trip_direction,
    p_confirm_early BOOLEAN DEFAULT false
) RETURNS JSONB AS $$
DECLARE
    v_alloc public.passenger_allocations%ROWTYPE;
    v_event_id UUID;
    v_event_day_id UUID;
    v_event_date DATE;
    v_timezone TEXT;
    v_today_event DATE;
    v_passenger_id UUID;
    v_checkin_id UUID;
    v_passenger_name TEXT;
    v_caller_role invitation_role;
    v_assigned_vehicle_id UUID;
    v_captain_enabled BOOLEAN;
    v_helper_enabled BOOLEAN;
    v_is_authorized BOOLEAN := false;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Bloqueio da alocação com FOR UPDATE
    SELECT * INTO v_alloc
    FROM public.passenger_allocations
    WHERE id = p_allocation_id
    FOR UPDATE;

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'CHECKIN_NOT_ALLOWED_INACTIVE_ALLOCATION';
    END IF;

    SELECT ep.event_id, ep.id, ep.full_name_snapshot, pd.event_day_id, ed.event_date, e.timezone
    INTO v_event_id, v_passenger_id, v_passenger_name, v_event_day_id, v_event_date, v_timezone
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    JOIN public.event_days ed ON ed.id = pd.event_day_id
    JOIN public.events e ON e.id = ep.event_id
    WHERE pd.id = v_alloc.passenger_day_id;

    -- Validar check-in antecipado com fuso horário local do evento
    v_today_event := (now() AT TIME ZONE COALESCE(v_timezone, 'America/Bahia'))::DATE;
    IF v_event_date > v_today_event THEN
        IF NOT p_confirm_early THEN
            RAISE EXCEPTION 'EARLY_CHECKIN_BLOCKED';
        END IF;
        IF NOT public.is_event_coordinator(v_event_id) THEN
            RAISE EXCEPTION 'EARLY_CHECKIN_REQUIRES_COORDINATOR';
        END IF;
    END IF;

    SELECT captain_checkin_enabled, helper_checkin_enabled
    INTO v_captain_enabled, v_helper_enabled
    FROM public.events
    WHERE id = v_event_id;

    SELECT role, assigned_vehicle_id
    INTO v_caller_role, v_assigned_vehicle_id
    FROM public.event_staff
    WHERE event_id = v_event_id AND user_id = auth.uid();

    -- Regras obrigatórias de autorização:
    -- Coordenador: acesso geral
    IF public.is_event_coordinator(v_event_id) THEN
        v_is_authorized := true;
    ELSIF v_caller_role = 'BUS_CAPTAIN' THEN
        IF NOT v_captain_enabled THEN
            RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_CAPTAIN';
        END IF;
        -- Capitão com veículo nulo NÃO pode operar em nenhum veículo
        IF v_assigned_vehicle_id IS NULL OR v_assigned_vehicle_id <> v_alloc.vehicle_id THEN
            RAISE EXCEPTION 'CAPTAIN_NOT_ASSIGNED_TO_THIS_VEHICLE';
        END IF;
        v_is_authorized := true;
    ELSIF v_caller_role = 'CAPTAIN_HELPER' THEN
        IF NOT v_helper_enabled THEN
            RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_HELPER';
        END IF;
        -- Ajudante com veículo nulo NÃO pode operar em nenhum veículo
        IF v_assigned_vehicle_id IS NULL OR v_assigned_vehicle_id <> v_alloc.vehicle_id THEN
            RAISE EXCEPTION 'HELPER_NOT_ASSIGNED_TO_THIS_VEHICLE';
        END IF;
        v_is_authorized := true;
    ELSIF public.has_event_permission(v_event_id, 'perform_checkin') THEN
        -- Permissão genérica só se aplica se o usuário não for capitão/ajudante restrito
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('BUS_CAPTAIN', 'CAPTAIN_HELPER') THEN
            v_is_authorized := true;
        END IF;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Upsert idempotente de check-in
    INSERT INTO public.check_ins (
        event_day_id,
        passenger_allocation_id,
        passenger_id,
        vehicle_id,
        trip_direction,
        performed_by,
        checked_in_at
    ) VALUES (
        v_event_day_id,
        v_alloc.id,
        v_passenger_id,
        v_alloc.vehicle_id,
        p_trip_direction,
        auth.uid(),
        now()
    )
    ON CONFLICT (passenger_allocation_id, trip_direction) DO UPDATE SET
        checked_in_at = now(),
        performed_by = auth.uid()
    RETURNING id INTO v_checkin_id;

    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        after_data,
        metadata
    ) VALUES (
        v_event_id,
        auth.uid(),
        v_caller_role::TEXT,
        'PERFORM_CHECKIN',
        'check_ins',
        v_checkin_id,
        jsonb_build_object(
            'passenger_id', v_passenger_id,
            'direction', p_trip_direction,
            'vehicle_id', v_alloc.vehicle_id
        ),
        jsonb_build_object(
            'passenger_name', v_passenger_name,
            'early_checkin', (v_event_date > v_today_event)
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'checkin_id', v_checkin_id
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 9.11 REVERTER CHECK-IN COM RESTRIÇÕES IDÊNTICAS E EXIGÊNCIA DE ALOCAÇÃO ATIVA
CREATE OR REPLACE FUNCTION public.revert_checkin(
    p_allocation_id UUID,
    p_trip_direction trip_direction
) RETURNS JSONB AS $$
DECLARE
    v_alloc public.passenger_allocations%ROWTYPE;
    v_event_id UUID;
    v_passenger_name TEXT;
    v_caller_role invitation_role;
    v_assigned_vehicle_id UUID;
    v_captain_enabled BOOLEAN;
    v_helper_enabled BOOLEAN;
    v_is_authorized BOOLEAN := false;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT * INTO v_alloc
    FROM public.passenger_allocations
    WHERE id = p_allocation_id
    FOR UPDATE;

    IF v_alloc.id IS NULL OR v_alloc.status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'ALLOCATION_NOT_FOUND_OR_INACTIVE';
    END IF;

    SELECT ep.event_id, ep.full_name_snapshot
    INTO v_event_id, v_passenger_name
    FROM public.passenger_days pd
    JOIN public.event_passengers ep ON ep.id = pd.event_passenger_id
    WHERE pd.id = v_alloc.passenger_day_id;

    SELECT captain_checkin_enabled, helper_checkin_enabled
    INTO v_captain_enabled, v_helper_enabled
    FROM public.events
    WHERE id = v_event_id;

    SELECT role, assigned_vehicle_id
    INTO v_caller_role, v_assigned_vehicle_id
    FROM public.event_staff
    WHERE event_id = v_event_id AND user_id = auth.uid();

    IF public.is_event_coordinator(v_event_id) THEN
        v_is_authorized := true;
    ELSIF v_caller_role = 'BUS_CAPTAIN' THEN
        IF NOT v_captain_enabled THEN
            RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_CAPTAIN';
        END IF;
        IF v_assigned_vehicle_id IS NULL OR v_assigned_vehicle_id <> v_alloc.vehicle_id THEN
            RAISE EXCEPTION 'CAPTAIN_NOT_ASSIGNED_TO_THIS_VEHICLE';
        END IF;
        v_is_authorized := true;
    ELSIF v_caller_role = 'CAPTAIN_HELPER' THEN
        IF NOT v_helper_enabled THEN
            RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_HELPER';
        END IF;
        IF v_assigned_vehicle_id IS NULL OR v_assigned_vehicle_id <> v_alloc.vehicle_id THEN
            RAISE EXCEPTION 'HELPER_NOT_ASSIGNED_TO_THIS_VEHICLE';
        END IF;
        v_is_authorized := true;
    ELSIF public.has_event_permission(v_event_id, 'perform_checkin') THEN
        IF v_caller_role IS NULL OR v_caller_role NOT IN ('BUS_CAPTAIN', 'CAPTAIN_HELPER') THEN
            v_is_authorized := true;
        END IF;
    END IF;

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    DELETE FROM public.check_ins
    WHERE passenger_allocation_id = p_allocation_id
      AND trip_direction = p_trip_direction;

    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        actor_role,
        action,
        entity_type,
        entity_id,
        metadata
    ) VALUES (
        v_event_id,
        auth.uid(),
        v_caller_role::TEXT,
        'REVERT_CHECKIN',
        'check_ins',
        p_allocation_id,
        jsonb_build_object(
            'passenger_name', v_passenger_name,
            'direction', p_trip_direction
        )
    );

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- =====================================================================
-- 10. GESTÃO DE EQUIPE, CAPITÃES E AJUDANTES (SEÇÃO 6)
-- =====================================================================

-- 10.1 DESIGNAR CAPITÃO E AJUDANTE DO VEÍCULO (1 CAPITÃO E 1 AJUDANTE POR VEÍCULO)
CREATE OR REPLACE FUNCTION public.assign_vehicle_staff(
    p_event_id UUID,
    p_vehicle_id UUID,
    p_captain_user_id UUID DEFAULT NULL,
    p_helper_user_id UUID DEFAULT NULL,
    p_captain_person_id UUID DEFAULT NULL,
    p_helper_person_id UUID DEFAULT NULL
) RETURNS JSONB AS $$
DECLARE
    v_veh public.vehicles%ROWTYPE;
    v_cap_user_id UUID := p_captain_user_id;
    v_help_user_id UUID := p_helper_user_id;
    v_cap_person_id UUID := p_captain_person_id;
    v_help_person_id UUID := p_helper_person_id;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    -- Validar se o veículo pertence ao evento
    SELECT * INTO v_veh FROM public.vehicles WHERE id = p_vehicle_id AND event_id = p_event_id;
    IF v_veh.id IS NULL THEN
        RAISE EXCEPTION 'VEHICLE_NOT_FOUND_IN_EVENT';
    END IF;

    -- Tentar resolver person_id caso apenas user_id tenha sido passado
    IF v_cap_user_id IS NOT NULL AND v_cap_person_id IS NULL THEN
        SELECT person_id INTO v_cap_person_id FROM public.profiles WHERE id = v_cap_user_id;
    END IF;
    IF v_help_user_id IS NOT NULL AND v_help_person_id IS NULL THEN
        SELECT person_id INTO v_help_person_id FROM public.profiles WHERE id = v_help_user_id;
    END IF;

    -- Tentar resolver user_id caso apenas person_id tenha sido passado
    IF v_cap_person_id IS NOT NULL AND v_cap_user_id IS NULL THEN
        SELECT id INTO v_cap_user_id FROM public.profiles WHERE person_id = v_cap_person_id LIMIT 1;
    END IF;
    IF v_help_person_id IS NOT NULL AND v_help_user_id IS NULL THEN
        SELECT id INTO v_help_user_id FROM public.profiles WHERE person_id = v_help_person_id LIMIT 1;
    END IF;

    -- Não permitir que o mesmo indivíduo seja capitão e ajudante simultaneamente
    IF (v_cap_user_id IS NOT NULL AND v_help_user_id IS NOT NULL AND v_cap_user_id = v_help_user_id) OR
       (v_cap_person_id IS NOT NULL AND v_help_person_id IS NOT NULL AND v_cap_person_id = v_help_person_id) THEN
        RAISE EXCEPTION 'SAME_USER_CANNOT_BE_CAPTAIN_AND_HELPER';
    END IF;

    -- Desvincular capitães anteriores deste veículo
    UPDATE public.event_staff
    SET assigned_vehicle_id = NULL
    WHERE event_id = p_event_id
      AND assigned_vehicle_id = p_vehicle_id
      AND role = 'BUS_CAPTAIN';

    -- Desvincular ajudantes anteriores deste veículo
    UPDATE public.event_staff
    SET assigned_vehicle_id = NULL
    WHERE event_id = p_event_id
      AND assigned_vehicle_id = p_vehicle_id
      AND role = 'CAPTAIN_HELPER';

    -- Atribuir novo capitão (se informado)
    IF v_cap_user_id IS NOT NULL OR v_cap_person_id IS NOT NULL THEN
        DELETE FROM public.event_staff
        WHERE event_id = p_event_id
          AND ((v_cap_user_id IS NOT NULL AND user_id = v_cap_user_id) OR
               (v_cap_person_id IS NOT NULL AND person_id = v_cap_person_id));

        INSERT INTO public.event_staff (
            event_id,
            user_id,
            person_id,
            role,
            assigned_vehicle_id
        ) VALUES (
            p_event_id,
            v_cap_user_id,
            v_cap_person_id,
            'BUS_CAPTAIN',
            p_vehicle_id
        );
    END IF;

    -- Atribuir novo ajudante (se informado)
    IF v_help_user_id IS NOT NULL OR v_help_person_id IS NOT NULL THEN
        DELETE FROM public.event_staff
        WHERE event_id = p_event_id
          AND ((v_help_user_id IS NOT NULL AND user_id = v_help_user_id) OR
               (v_help_person_id IS NOT NULL AND person_id = v_help_person_id));

        INSERT INTO public.event_staff (
            event_id,
            user_id,
            person_id,
            role,
            assigned_vehicle_id
        ) VALUES (
            p_event_id,
            v_help_user_id,
            v_help_person_id,
            'CAPTAIN_HELPER',
            p_vehicle_id
        );
    END IF;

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
        'ASSIGN_VEHICLE_STAFF',
        'vehicles',
        p_vehicle_id,
        jsonb_build_object(
            'captain_user_id', v_cap_user_id,
            'captain_person_id', v_cap_person_id,
            'helper_user_id', v_help_user_id,
            'helper_person_id', v_help_person_id
        )
    );

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 10.2 CONSULTAR EQUIPE DO EVENTO COM VEÍCULOS E DETALHES
CREATE OR REPLACE FUNCTION public.get_event_team_details(
    p_event_id UUID
) RETURNS TABLE (
    user_id UUID,
    full_name TEXT,
    email TEXT,
    role invitation_role,
    assigned_vehicle_id UUID,
    assigned_vehicle_name TEXT,
    person_id UUID,
    can_manage_allocations BOOLEAN,
    can_view_financial BOOLEAN
) AS $$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_event_member(p_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    RETURN QUERY
    SELECT 
        es.user_id,
        COALESCE(p.full_name, peo.full_name, p.email, 'Membro da Equipe') AS full_name,
        COALESCE(p.email, '') AS email,
        es.role,
        es.assigned_vehicle_id,
        v.name AS assigned_vehicle_name,
        es.person_id,
        COALESCE((SELECT is_granted FROM public.event_staff_permissions esp WHERE esp.event_staff_id = es.id AND esp.permission = 'can_manage_allocations'), true) AS can_manage_allocations,
        COALESCE((SELECT is_granted FROM public.event_staff_permissions esp WHERE esp.event_staff_id = es.id AND esp.permission = 'can_view_financial'), false) AS can_view_financial
    FROM public.event_staff es
    LEFT JOIN public.profiles p ON p.id = es.user_id
    LEFT JOIN public.people peo ON peo.id = es.person_id
    LEFT JOIN public.vehicles v ON v.id = es.assigned_vehicle_id
    WHERE es.event_id = p_event_id
    ORDER BY 
        CASE es.role 
            WHEN 'COORDINATOR' THEN 1
            WHEN 'COORDINATOR_HELPER' THEN 2
            WHEN 'BUS_CAPTAIN' THEN 3
            ELSE 4
        END,
        COALESCE(p.full_name, peo.full_name);
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, pg_temp;

-- 10.3 ATUALIZAR PERMISSÕES ESPECÍFICAS DE MEMBRO DA EQUIPE
CREATE OR REPLACE FUNCTION public.update_staff_permissions(
    p_event_id UUID,
    p_user_id UUID,
    p_permissions JSONB
) RETURNS JSONB AS $$
DECLARE
    v_staff_id UUID;
    v_perm_key TEXT;
    v_perm_val BOOLEAN;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT id INTO v_staff_id
    FROM public.event_staff
    WHERE event_id = p_event_id AND user_id = p_user_id;

    IF v_staff_id IS NULL THEN
        RAISE EXCEPTION 'STAFF_MEMBER_NOT_FOUND';
    END IF;

    FOR v_perm_key, v_perm_val IN SELECT * FROM jsonb_each(p_permissions) LOOP
        INSERT INTO public.event_staff_permissions (
            event_staff_id,
            permission,
            is_granted,
            granted_by
        ) VALUES (
            v_staff_id,
            v_perm_key,
            (v_perm_val IS TRUE),
            auth.uid()
        )
        ON CONFLICT (event_staff_id, permission) DO UPDATE SET
            is_granted = EXCLUDED.is_granted,
            granted_by = auth.uid();
    END LOOP;

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 10.4 REMOVER INTEGRANTE DA EQUIPE
CREATE OR REPLACE FUNCTION public.remove_event_staff(
    p_event_id UUID,
    p_user_id UUID
) RETURNS JSONB AS $$
DECLARE
    v_role invitation_role;
    v_coord_count INTEGER;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF NOT public.is_event_coordinator(p_event_id) THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    SELECT role INTO v_role
    FROM public.event_staff
    WHERE event_id = p_event_id AND user_id = p_user_id;

    IF v_role IS NULL THEN
        RAISE EXCEPTION 'STAFF_MEMBER_NOT_FOUND';
    END IF;

    -- Não permitir remover o único coordenador do evento
    IF v_role = 'COORDINATOR' THEN
        SELECT COUNT(*) INTO v_coord_count
        FROM public.event_staff
        WHERE event_id = p_event_id AND role = 'COORDINATOR';

        IF v_coord_count <= 1 THEN
            RAISE EXCEPTION 'CANNOT_REMOVE_LAST_COORDINATOR';
        END IF;
    END IF;

    DELETE FROM public.event_staff
    WHERE event_id = p_event_id AND user_id = p_user_id;

    INSERT INTO public.audit_logs (
        event_id,
        actor_user_id,
        action,
        entity_type,
        metadata
    ) VALUES (
        p_event_id,
        auth.uid(),
        'REMOVE_STAFF',
        'event_staff',
        jsonb_build_object('removed_user_id', p_user_id, 'role', v_role)
    );

    RETURN jsonb_build_object('success', true);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- =====================================================================
-- 11. PRIVILÉGIOS DE EXECUÇÃO E REVOGAÇÃO EXPLÍCITA (SEÇÃO 3.1)
-- =====================================================================

-- Proteger privilégios padrão para quaisquer funções criadas futuramente
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC, anon;

-- Revogar execução pública e anônima de todas as RPCs transacionais
REVOKE ALL ON FUNCTION public.create_transport_event(TEXT, event_type, DATE, DATE, INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.update_transport_event(UUID, TEXT, event_type, DATE, DATE, INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, BOOLEAN, BOOLEAN, event_status) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.archive_transport_event(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.upsert_vehicle_with_stops(UUID, UUID, TEXT, vehicle_type, INTEGER, INTEGER, JSONB, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.replace_passenger_days(UUID, UUID[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_passage_group(UUID, TEXT, INTEGER, payment_method, JSONB, TEXT, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.update_passage_group(UUID, UUID, TEXT, payment_method, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.allocate_passenger(UUID, UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.relocate_passenger(UUID, UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.perform_checkin(UUID, trip_direction, BOOLEAN) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revert_checkin(UUID, trip_direction) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.assign_vehicle_staff(UUID, UUID, UUID, UUID, UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_event_team_details(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.update_staff_permissions(UUID, UUID, JSONB) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.remove_event_staff(UUID, UUID) FROM PUBLIC, anon;

-- Conceder execução explícita apenas a usuários autenticados e service_role
GRANT EXECUTE ON FUNCTION public.create_transport_event(TEXT, event_type, DATE, DATE, INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_transport_event(UUID, TEXT, event_type, DATE, DATE, INTEGER, INTEGER, TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, BOOLEAN, BOOLEAN, event_status) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.archive_transport_event(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.upsert_vehicle_with_stops(UUID, UUID, TEXT, vehicle_type, INTEGER, INTEGER, JSONB, JSONB) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.replace_passenger_days(UUID, UUID[]) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_passage_group(UUID, TEXT, INTEGER, payment_method, JSONB, TEXT, BOOLEAN) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_passage_group(UUID, UUID, TEXT, payment_method, JSONB) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.allocate_passenger(UUID, UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.relocate_passenger(UUID, UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.perform_checkin(UUID, trip_direction, BOOLEAN) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.revert_checkin(UUID, trip_direction) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.assign_vehicle_staff(UUID, UUID, UUID, UUID, UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_event_team_details(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_staff_permissions(UUID, UUID, JSONB) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.remove_event_staff(UUID, UUID) TO authenticated, service_role;

-- Preservar acesso das funções auxiliares utilizadas diretamente por políticas RLS
GRANT EXECUTE ON FUNCTION public.calculate_age_on_date(DATE, DATE) TO authenticated, anon, service_role;
GRANT EXECUTE ON FUNCTION public.normalize_text(TEXT) TO authenticated, anon, service_role;
GRANT EXECUTE ON FUNCTION public.is_authenticated_user() TO authenticated, anon, service_role;
GRANT EXECUTE ON FUNCTION public.is_congregation_member(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_event_coordinator(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_event_member(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.has_event_permission(UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_assigned_captain(UUID, UUID) TO authenticated, service_role;
