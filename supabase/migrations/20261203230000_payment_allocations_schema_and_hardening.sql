-- =====================================================================
-- Fase E.1B.2 — Schema e proteção estrutural do financeiro remoto
--
-- Escopo estrito desta migration:
-- 1. Enum `public.payment_status` ('ACTIVE', 'VOIDED') e evolução
--    compatível de `public.payments` (`allocations_known`, `payment_date`,
--    `payer_person_id`, `payer_name_snapshot`, `status`, `voided_at`,
--    `voided_by`, `void_reason`), preservando todo o histórico existente
--    como `allocations_known = false` e `status = 'ACTIVE'`, além de
--    alterar `payments.passage_id` para `ON DELETE RESTRICT`.
-- 2. Endurecimento de `public.payment_receipts.payment_id` para
--    `ON DELETE RESTRICT` + índice dedicado.
-- 3. Criação de `public.payment_allocations` com `payment_id` e
--    `passenger_day_id` (`ON DELETE RESTRICT`), centavos inteiros
--    positivos, unicidade `(payment_id, passenger_day_id)`, snapshots
--    preenchidos/validados no servidor e índice por `passenger_day_id`.
-- 4. Triggers de integridade e concorrência determinística em
--    `public.payments`, `public.payment_allocations`,
--    `public.event_passengers`, `public.events`, `public.passages` e
--    `public.passage_passengers`, respeitando a hierarquia canônica:
--      `passages FOR UPDATE -> events FOR SHARE (ou events FOR UPDATE terminal)
--       -> event_passengers FOR UPDATE -> passenger_days FOR UPDATE
--       -> payments FOR UPDATE -> payment_allocations`.
-- 5. Proteção `BEFORE DELETE` em `public.payment_allocations` proibindo
--    exclusão física de rateios históricos (ativos ou `VOIDED`).
-- 6. RLS em `public.payment_allocations` restrita a Administrador,
--    Coordenador e Ajudante do Coordenador autorizado (`view_financial_data`),
--    bloqueando Capitão e Ajudante do Capitão, e revogação de DML direto
--    (`INSERT`, `UPDATE`, `DELETE`) em `payments` e `payment_allocations`
--    para `PUBLIC`, `anon` e `authenticated`.
-- 7. Atualização de `public.passage_financial_summary` para somar
--    exclusivamente `payments.amount_cents` de pagamentos `ACTIVE`, sem
--    JOIN multiplicativo com destinações ou comprovantes.
--
-- Nenhuma RPC existente é alterada e `allocate_passenger` /
-- `relocate_passenger` permanecem revogadas para `authenticated`.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Enum de status de pagamento (`ACTIVE`, `VOIDED`)
-- ---------------------------------------------------------------------
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM pg_type AS t
         WHERE t.typnamespace = 'public'::regnamespace
           AND t.typname = 'payment_status'
    ) THEN
        CREATE TYPE public.payment_status AS ENUM ('ACTIVE', 'VOIDED');
    END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- 2. Campos complementares, FK `ON DELETE RESTRICT` e metadados de
--    estorno em `public.payments`
-- ---------------------------------------------------------------------
ALTER TABLE public.payments
    ADD COLUMN IF NOT EXISTS allocations_known BOOLEAN NOT NULL DEFAULT false,
    ADD COLUMN IF NOT EXISTS payment_date DATE NULL,
    ADD COLUMN IF NOT EXISTS payer_person_id UUID NULL,
    ADD COLUMN IF NOT EXISTS payer_name_snapshot TEXT NULL,
    ADD COLUMN IF NOT EXISTS status public.payment_status NOT NULL DEFAULT 'ACTIVE'::public.payment_status,
    ADD COLUMN IF NOT EXISTS voided_at TIMESTAMPTZ NULL,
    ADD COLUMN IF NOT EXISTS voided_by UUID NULL,
    ADD COLUMN IF NOT EXISTS void_reason TEXT NULL;

ALTER TABLE public.payments
    DROP CONSTRAINT IF EXISTS payments_passage_id_fkey;

ALTER TABLE public.payments
    ADD CONSTRAINT payments_passage_id_fkey
    FOREIGN KEY (passage_id)
    REFERENCES public.passages(id)
    ON DELETE RESTRICT;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM pg_constraint
         WHERE conrelid = 'public.payments'::regclass
           AND conname = 'payments_payer_person_id_fkey'
    ) THEN
        ALTER TABLE public.payments
            ADD CONSTRAINT payments_payer_person_id_fkey
            FOREIGN KEY (payer_person_id)
            REFERENCES public.people(id)
            ON DELETE RESTRICT;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_constraint
         WHERE conrelid = 'public.payments'::regclass
           AND conname = 'payments_voided_by_fkey'
    ) THEN
        ALTER TABLE public.payments
            ADD CONSTRAINT payments_voided_by_fkey
            FOREIGN KEY (voided_by)
            REFERENCES public.profiles(id)
            ON DELETE SET NULL;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_constraint
         WHERE conrelid = 'public.payments'::regclass
           AND conname = 'payments_payer_name_snapshot_nonempty_check'
    ) THEN
        ALTER TABLE public.payments
            ADD CONSTRAINT payments_payer_name_snapshot_nonempty_check
            CHECK (
                payer_name_snapshot IS NULL
                OR pg_catalog.btrim(payer_name_snapshot) <> ''
            );
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_constraint
         WHERE conrelid = 'public.payments'::regclass
           AND conname = 'payments_void_reason_nonempty_check'
    ) THEN
        ALTER TABLE public.payments
            ADD CONSTRAINT payments_void_reason_nonempty_check
            CHECK (
                void_reason IS NULL
                OR pg_catalog.btrim(void_reason) <> ''
            );
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_constraint
         WHERE conrelid = 'public.payments'::regclass
           AND conname = 'payments_void_metadata_consistency_check'
    ) THEN
        ALTER TABLE public.payments
            ADD CONSTRAINT payments_void_metadata_consistency_check
            CHECK (
                (
                    status = 'ACTIVE'::public.payment_status
                    AND voided_at IS NULL
                    AND voided_by IS NULL
                    AND void_reason IS NULL
                )
                OR
                (
                    status = 'VOIDED'::public.payment_status
                    AND voided_at IS NOT NULL
                )
            );
    END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS idx_payments_passage_active
    ON public.payments (passage_id)
    WHERE status = 'ACTIVE'::public.payment_status;

CREATE INDEX IF NOT EXISTS idx_payments_payer_person_id
    ON public.payments (payer_person_id)
    WHERE payer_person_id IS NOT NULL;

-- ---------------------------------------------------------------------
-- 3. Endurecimento da FK de comprovantes (`payment_receipts.payment_id`)
-- ---------------------------------------------------------------------
ALTER TABLE public.payment_receipts
    DROP CONSTRAINT IF EXISTS payment_receipts_payment_id_fkey;

ALTER TABLE public.payment_receipts
    ADD CONSTRAINT payment_receipts_payment_id_fkey
    FOREIGN KEY (payment_id)
    REFERENCES public.payments(id)
    ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS idx_payment_receipts_payment_id
    ON public.payment_receipts (payment_id);

-- ---------------------------------------------------------------------
-- 4. Tabela `public.payment_allocations` (destinações por passageiro/dia)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.payment_allocations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    payment_id UUID NOT NULL,
    passenger_day_id UUID NOT NULL,
    amount_cents INTEGER NOT NULL,
    passenger_name_snapshot TEXT NOT NULL,
    event_date_snapshot DATE NOT NULL,
    created_by UUID NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_xid xid8 NOT NULL DEFAULT pg_catalog.pg_current_xact_id(),
    CONSTRAINT payment_allocations_payment_id_fkey
        FOREIGN KEY (payment_id)
        REFERENCES public.payments(id)
        ON DELETE RESTRICT,
    CONSTRAINT payment_allocations_passenger_day_id_fkey
        FOREIGN KEY (passenger_day_id)
        REFERENCES public.passenger_days(id)
        ON DELETE RESTRICT,
    CONSTRAINT payment_allocations_created_by_fkey
        FOREIGN KEY (created_by)
        REFERENCES public.profiles(id)
        ON DELETE SET NULL,
    CONSTRAINT payment_allocations_amount_cents_check
        CHECK (amount_cents > 0),
    CONSTRAINT payment_allocations_passenger_name_nonempty_check
        CHECK (pg_catalog.btrim(passenger_name_snapshot) <> ''),
    CONSTRAINT unique_payment_passenger_day
        UNIQUE (payment_id, passenger_day_id)
);

ALTER TABLE public.payment_allocations
    ADD COLUMN IF NOT EXISTS updated_xid xid8 NOT NULL DEFAULT pg_catalog.pg_current_xact_id();

CREATE INDEX IF NOT EXISTS idx_payment_allocations_passenger_day
    ON public.payment_allocations (passenger_day_id);

COMMENT ON TABLE public.payment_allocations IS
    'Fase E.1B.2: destinação de valores de public.payments por passenger_day_id '
    'em centavos inteiros. Não representa nova receita; a receita real permanece '
    'exclusivamente em public.payments.amount_cents.';

-- ---------------------------------------------------------------------
-- 5. Triggers de integridade e concorrência determinística
-- ---------------------------------------------------------------------

-- 5.1 Integridade e serialização de `public.payments` (B1 + I2)
--     Ordem canônica de locks antes da validação:
--     1) `public.passages FOR UPDATE`
--     2) `public.events FOR SHARE`
--     5) `public.payments FOR UPDATE` (em UPDATE)
--     Garante que a leitura de `payment_allocations` ocorra sempre após o
--     término de qualquer mutação concorrente de rateio na mesma passagem,
--     bloqueia estorno concorrente com criação/atualização de rateios e
--     impede validação sobre estado obsoleto.
CREATE OR REPLACE FUNCTION public.trg_capture_payment_update_snapshot()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF pg_catalog.pg_trigger_depth() = 1 THEN
        PERFORM pg_catalog.set_config(
            'sct.payment_update_snapshot',
            pg_catalog.pg_current_snapshot()::TEXT,
            true
        );
    END IF;
    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_capture_payment_update_snapshot()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_payments_capture_update_snapshot
    ON public.payments;

CREATE TRIGGER trg_payments_capture_update_snapshot
    BEFORE UPDATE
    ON public.payments
    FOR EACH STATEMENT
    EXECUTE FUNCTION public.trg_capture_payment_update_snapshot();

CREATE OR REPLACE FUNCTION public.trg_validate_payment_integrity()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_event_id UUID;
    v_passage_status public.passage_status;
    v_congregation_id UUID;
    v_payer_congregation_id UUID;
    v_locked_status public.payment_status;
    v_stmt_snap_text TEXT;
    v_stmt_snap pg_catalog.pg_snapshot;
    v_alloc_count INTEGER := 0;
    v_alloc_sum BIGINT := 0;
BEGIN
    IF NEW.amount_cents IS NULL OR NEW.amount_cents <= 0 THEN
        RAISE EXCEPTION 'INVALID_PAYMENT_AMOUNT';
    END IF;

    IF TG_OP = 'UPDATE' THEN
        IF NEW.id IS DISTINCT FROM OLD.id THEN
            RAISE EXCEPTION 'PAYMENT_ID_IMMUTABLE';
        END IF;

        IF NEW.passage_id IS DISTINCT FROM OLD.passage_id THEN
            RAISE EXCEPTION 'PAYMENT_PASSAGE_IMMUTABLE';
        END IF;
    END IF;

    -- Lock 1: `public.passages FOR UPDATE` (serializa contra operações de
    -- rateio e alterações de passagem na ordem canônica).
    SELECT p.event_id, p.status
      INTO v_event_id, v_passage_status
      FROM public.passages AS p
     WHERE p.id = NEW.passage_id
     FOR UPDATE;

    IF NOT FOUND OR v_event_id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    IF TG_OP = 'INSERT'
       AND NEW.status = 'ACTIVE'::public.payment_status
       AND v_passage_status <> 'ACTIVE'::public.passage_status THEN
        RAISE EXCEPTION 'PASSAGE_NOT_ACTIVE';
    END IF;

    -- Lock 2: `public.events FOR SHARE`
    SELECT e.congregation_id
      INTO v_congregation_id
      FROM public.events AS e
     WHERE e.id = v_event_id
     FOR SHARE;

    IF NOT FOUND OR v_congregation_id IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    IF NEW.payer_person_id IS NOT NULL THEN
        SELECT pe.congregation_id
          INTO v_payer_congregation_id
          FROM public.people AS pe
         WHERE pe.id = NEW.payer_person_id;

        IF v_payer_congregation_id IS NULL
           OR v_payer_congregation_id IS DISTINCT FROM v_congregation_id THEN
            RAISE EXCEPTION 'PAYER_CONGREGATION_MISMATCH';
        END IF;
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.status = 'VOIDED'::public.payment_status AND NEW.voided_at IS NULL THEN
            NEW.voided_at := pg_catalog.now();
        END IF;
        RETURN NEW;
    END IF;

    -- TG_OP = 'UPDATE': Lock 5 `public.payments FOR UPDATE`
    SELECT py.status
      INTO v_locked_status
      FROM public.payments AS py
     WHERE py.id = NEW.id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'PAYMENT_NOT_FOUND';
    END IF;

    -- Em estorno (`ACTIVE` -> `VOIDED`), verifica se outra transação criou ou
    -- alterou rateios deste pagamento depois do snapshot inicial do comando
    -- `UPDATE` (`BEFORE STATEMENT`, capturado antes de `table_tuple_lock`).
    IF pg_catalog.pg_trigger_depth() = 1
       AND OLD.status = 'ACTIVE'::public.payment_status
       AND NEW.status = 'VOIDED'::public.payment_status THEN
        v_stmt_snap_text := pg_catalog.current_setting('sct.payment_update_snapshot', true);
        IF v_stmt_snap_text IS NOT NULL AND v_stmt_snap_text <> '' THEN
            v_stmt_snap := v_stmt_snap_text::pg_catalog.pg_snapshot;
            IF EXISTS (
                SELECT 1
                  FROM public.payment_allocations AS pa
                 WHERE pa.payment_id = NEW.id
                   AND pa.updated_xid <> pg_catalog.pg_current_xact_id()
                   AND NOT pg_catalog.pg_visible_in_snapshot(pa.updated_xid, v_stmt_snap)
            ) THEN
                RAISE EXCEPTION 'CONCURRENT_PAYMENT_ALLOCATION_MODIFICATION';
            END IF;
        END IF;
    END IF;

    IF OLD.status = 'VOIDED'::public.payment_status
       OR v_locked_status = 'VOIDED'::public.payment_status THEN
        IF NEW.status <> 'VOIDED'::public.payment_status THEN
            RAISE EXCEPTION 'VOIDED_PAYMENT_CANNOT_BE_REACTIVATED';
        END IF;

        IF NEW.amount_cents IS DISTINCT FROM OLD.amount_cents
           OR NEW.payment_method IS DISTINCT FROM OLD.payment_method
           OR NEW.allocations_known IS DISTINCT FROM OLD.allocations_known
           OR NEW.payment_date IS DISTINCT FROM OLD.payment_date
           OR NEW.payer_person_id IS DISTINCT FROM OLD.payer_person_id
           OR NEW.payer_name_snapshot IS DISTINCT FROM OLD.payer_name_snapshot THEN
            RAISE EXCEPTION 'VOIDED_PAYMENT_IMMUTABLE';
        END IF;
    ELSIF NEW.status = 'VOIDED'::public.payment_status THEN
        NEW.voided_at := COALESCE(NEW.voided_at, pg_catalog.now());
    END IF;

    -- Leitura pós-lock: obtém snapshot atualizado após o commit de qualquer
    -- operação concorrente em `payment_allocations`.
    SELECT pg_catalog.count(*)::INTEGER,
           COALESCE(pg_catalog.sum(pa.amount_cents), 0)::BIGINT
      INTO v_alloc_count, v_alloc_sum
      FROM public.payment_allocations AS pa
     WHERE pa.payment_id = NEW.id;

    IF NOT NEW.allocations_known AND v_alloc_count > 0 THEN
        RAISE EXCEPTION 'LEGACY_PAYMENT_CANNOT_HAVE_ALLOCATIONS';
    END IF;

    IF NEW.amount_cents < v_alloc_sum THEN
        RAISE EXCEPTION 'PAYMENT_AMOUNT_BELOW_ALLOCATED_SUM';
    END IF;

    IF pg_catalog.pg_trigger_depth() = 1 THEN
        NEW.updated_at := pg_catalog.clock_timestamp();
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_validate_payment_integrity()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_payments_validate_integrity
    ON public.payments;

CREATE TRIGGER trg_payments_validate_integrity
    BEFORE INSERT OR UPDATE
    ON public.payments
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_validate_payment_integrity();

-- 5.2 Integridade e concorrência de `public.payment_allocations` (B1 + I1)
--     Ordem canônica de locks:
--     1) `public.passages FOR UPDATE`
--     2) `public.events FOR SHARE`
--     3) `public.event_passengers FOR UPDATE`
--     4) `public.passenger_days FOR UPDATE`
--     5) `public.payments FOR UPDATE`
CREATE OR REPLACE FUNCTION public.trg_validate_payment_allocation_integrity()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_pay_passage_id UUID;
    v_rechecked_pay_passage_id UUID;
    v_payment_amount_cents INTEGER;
    v_allocations_known BOOLEAN;
    v_payment_status public.payment_status;

    v_passenger_id UUID;
    v_event_day_id UUID;
    v_rechecked_day_id UUID;
    v_pax_event_id UUID;
    v_day_event_id UUID;
    v_pax_passage_id UUID;

    v_passage_event_id UUID;
    v_passage_status public.passage_status;

    v_daily_fare_cents INTEGER;
    v_event_start_date DATE;
    v_min_paying_age INTEGER;

    v_official_name TEXT;
    v_pax_category public.passenger_category;
    v_pax_birth_date DATE;
    v_pax_status public.passenger_status;
    v_official_date DATE;

    v_existing_payment_sum BIGINT := 0;
    v_existing_day_sum BIGINT := 0;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.id IS DISTINCT FROM OLD.id THEN
            RAISE EXCEPTION 'PAYMENT_ALLOCATION_ID_IMMUTABLE';
        END IF;

        IF NEW.payment_id IS DISTINCT FROM OLD.payment_id
           OR NEW.passenger_day_id IS DISTINCT FROM OLD.passenger_day_id THEN
            RAISE EXCEPTION 'PAYMENT_ALLOCATION_TARGET_IMMUTABLE';
        END IF;
    END IF;

    IF NEW.payment_id IS NULL THEN
        RAISE EXCEPTION 'PAYMENT_NOT_FOUND';
    END IF;

    IF NEW.passenger_day_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
    END IF;

    IF NEW.amount_cents IS NULL OR NEW.amount_cents <= 0 THEN
        RAISE EXCEPTION 'INVALID_ALLOCATION_AMOUNT';
    END IF;

    -- Descoberta inicial sem lock para resolução determinística da hierarquia
    SELECT py.passage_id
      INTO v_pay_passage_id
      FROM public.payments AS py
     WHERE py.id = NEW.payment_id;

    IF NOT FOUND OR v_pay_passage_id IS NULL THEN
        RAISE EXCEPTION 'PAYMENT_NOT_FOUND';
    END IF;

    SELECT pd.event_passenger_id,
           pd.event_day_id,
           ep.event_id,
           ed.event_id,
           pp.passage_id
      INTO v_passenger_id,
           v_event_day_id,
           v_pax_event_id,
           v_day_event_id,
           v_pax_passage_id
      FROM public.passenger_days AS pd
      JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
      JOIN public.event_days AS ed ON ed.id = pd.event_day_id
      LEFT JOIN public.passage_passengers AS pp ON pp.event_passenger_id = ep.id
     WHERE pd.id = NEW.passenger_day_id;

    IF NOT FOUND OR v_passenger_id IS NULL OR v_event_day_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
    END IF;

    IF v_pax_event_id IS DISTINCT FROM v_day_event_id THEN
        RAISE EXCEPTION 'PASSENGER_DAY_EVENT_MISMATCH';
    END IF;

    IF v_pax_passage_id IS NULL
       OR v_pax_passage_id IS DISTINCT FROM v_pay_passage_id THEN
        RAISE EXCEPTION 'PAYMENT_ALLOCATION_PASSAGE_MISMATCH';
    END IF;

    -- Lock 1: `public.passages FOR UPDATE`
    SELECT p.event_id, p.status
      INTO v_passage_event_id, v_passage_status
      FROM public.passages AS p
     WHERE p.id = v_pay_passage_id
     FOR UPDATE;

    IF NOT FOUND OR v_passage_event_id IS NULL THEN
        RAISE EXCEPTION 'PASSAGE_NOT_FOUND';
    END IF;

    IF v_passage_status <> 'ACTIVE'::public.passage_status THEN
        RAISE EXCEPTION 'PASSAGE_NOT_ACTIVE';
    END IF;

    IF v_passage_event_id IS DISTINCT FROM v_pax_event_id THEN
        RAISE EXCEPTION 'PAYMENT_ALLOCATION_PASSAGE_MISMATCH';
    END IF;

    -- Lock 2: `public.events FOR SHARE`
    SELECT e.daily_fare_cents, e.start_date, e.minimum_paying_age
      INTO v_daily_fare_cents, v_event_start_date, v_min_paying_age
      FROM public.events AS e
     WHERE e.id = v_passage_event_id
     FOR SHARE;

    IF NOT FOUND OR v_daily_fare_cents IS NULL THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    -- Lock 3: `public.event_passengers FOR UPDATE`
    SELECT ep.full_name_snapshot,
           ep.category,
           ep.birth_date_snapshot,
           ep.status
      INTO v_official_name,
           v_pax_category,
           v_pax_birth_date,
           v_pax_status
      FROM public.event_passengers AS ep
     WHERE ep.id = v_passenger_id
       AND ep.event_id = v_passage_event_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.passage_passengers AS pp
         WHERE pp.passage_id = v_pay_passage_id
           AND pp.event_passenger_id = v_passenger_id
    ) THEN
        RAISE EXCEPTION 'PAYMENT_ALLOCATION_PASSAGE_MISMATCH';
    END IF;

    IF v_pax_status <> 'ACTIVE'::public.passenger_status THEN
        RAISE EXCEPTION 'PASSENGER_INACTIVE';
    END IF;

    IF NOT public.is_paying_passenger(
        v_pax_category,
        v_pax_birth_date,
        v_event_start_date,
        v_min_paying_age
    ) THEN
        RAISE EXCEPTION 'NON_PAYING_PASSENGER_CANNOT_RECEIVE_ALLOCATION';
    END IF;

    -- Lock 4: `public.passenger_days FOR UPDATE`
    SELECT pd.event_day_id
      INTO v_rechecked_day_id
      FROM public.passenger_days AS pd
     WHERE pd.id = NEW.passenger_day_id
       AND pd.event_passenger_id = v_passenger_id
     FOR UPDATE;

    IF NOT FOUND OR v_rechecked_day_id IS NULL THEN
        RAISE EXCEPTION 'PASSENGER_DAY_NOT_FOUND';
    END IF;

    SELECT ed.event_date, ed.event_id
      INTO v_official_date, v_day_event_id
      FROM public.event_days AS ed
     WHERE ed.id = v_rechecked_day_id;

    IF NOT FOUND
       OR v_official_date IS NULL
       OR v_day_event_id IS DISTINCT FROM v_passage_event_id THEN
        RAISE EXCEPTION 'PASSENGER_DAY_EVENT_MISMATCH';
    END IF;

    -- Lock 5: `public.payments FOR UPDATE`
    SELECT py.passage_id,
           py.amount_cents,
           py.allocations_known,
           py.status
      INTO v_rechecked_pay_passage_id,
           v_payment_amount_cents,
           v_allocations_known,
           v_payment_status
      FROM public.payments AS py
     WHERE py.id = NEW.payment_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'PAYMENT_NOT_FOUND';
    END IF;

    IF v_rechecked_pay_passage_id IS DISTINCT FROM v_pay_passage_id THEN
        RAISE EXCEPTION 'PAYMENT_ALLOCATION_PASSAGE_MISMATCH';
    END IF;

    IF v_payment_status <> 'ACTIVE'::public.payment_status THEN
        RAISE EXCEPTION 'VOIDED_PAYMENT_CANNOT_RECEIVE_ALLOCATIONS';
    END IF;

    IF NOT v_allocations_known THEN
        RAISE EXCEPTION 'LEGACY_PAYMENT_CANNOT_HAVE_ALLOCATIONS';
    END IF;

    -- Snapshots resolvidos e verificados exclusivamente contra dados oficiais
    v_official_name := pg_catalog.btrim(v_official_name);
    IF v_official_name = '' THEN
        RAISE EXCEPTION 'INVALID_PASSENGER_OFFICIAL_NAME';
    END IF;

    IF NEW.passenger_name_snapshot IS NULL THEN
        NEW.passenger_name_snapshot := v_official_name;
    ELSIF pg_catalog.btrim(NEW.passenger_name_snapshot) IS DISTINCT FROM v_official_name THEN
        RAISE EXCEPTION 'SNAPSHOT_PASSENGER_NAME_MISMATCH';
    ELSE
        NEW.passenger_name_snapshot := v_official_name;
    END IF;

    IF NEW.event_date_snapshot IS NULL THEN
        NEW.event_date_snapshot := v_official_date;
    ELSIF NEW.event_date_snapshot IS DISTINCT FROM v_official_date THEN
        RAISE EXCEPTION 'SNAPSHOT_EVENT_DATE_MISMATCH';
    END IF;

    -- Invariante 1: soma das destinações do pagamento <= payments.amount_cents
    -- Usa `pa.id <> OLD.id` em UPDATE para nunca somar OLD e NEW simultaneamente.
    SELECT COALESCE(pg_catalog.sum(pa.amount_cents), 0)::BIGINT
      INTO v_existing_payment_sum
      FROM public.payment_allocations AS pa
     WHERE pa.payment_id = NEW.payment_id
       AND (TG_OP = 'INSERT' OR pa.id <> OLD.id);

    IF (v_existing_payment_sum + NEW.amount_cents) > v_payment_amount_cents THEN
        RAISE EXCEPTION 'PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT';
    END IF;

    -- Invariante 2: soma destinada ao passenger_day_id entre todos os
    -- pagamentos ACTIVE <= events.daily_fare_cents
    SELECT COALESCE(pg_catalog.sum(pa.amount_cents), 0)::BIGINT
      INTO v_existing_day_sum
      FROM public.payment_allocations AS pa
      JOIN public.payments AS py ON py.id = pa.payment_id
     WHERE pa.passenger_day_id = NEW.passenger_day_id
       AND py.status = 'ACTIVE'::public.payment_status
       AND (TG_OP = 'INSERT' OR pa.id <> OLD.id);

    IF (v_existing_day_sum + NEW.amount_cents) > v_daily_fare_cents THEN
        RAISE EXCEPTION 'PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE';
    END IF;

    NEW.updated_xid := pg_catalog.pg_current_xact_id();

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_validate_payment_allocation_integrity()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_payment_allocations_validate_integrity
    ON public.payment_allocations;

CREATE TRIGGER trg_payment_allocations_validate_integrity
    BEFORE INSERT OR UPDATE
    ON public.payment_allocations
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_validate_payment_allocation_integrity();

-- 5.3 Touch de versão na linha pai `public.payments` em AFTER INSERT/UPDATE
--     de `payment_allocations` (B1): força `EvalPlanQual` (nova versão de
--     tupla em `payments`) para que nenhum `UPDATE public.payments`
--     concorrente conclua sobre snapshot/estado obsoleto.
CREATE OR REPLACE FUNCTION public.trg_touch_payment_on_allocation_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    UPDATE public.payments
       SET updated_at = pg_catalog.clock_timestamp()
     WHERE id = NEW.payment_id;
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_touch_payment_on_allocation_change()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_payment_allocations_touch_payment
    ON public.payment_allocations;

CREATE TRIGGER trg_payment_allocations_touch_payment
    AFTER INSERT OR UPDATE
    ON public.payment_allocations
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_touch_payment_on_allocation_change();

-- 5.4 Bloqueio de exclusão física em `public.payment_allocations` (I1):
--     preserva rateios históricos tanto de pagamentos ACTIVE quanto VOIDED.
CREATE OR REPLACE FUNCTION public.trg_prevent_payment_allocation_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    RAISE EXCEPTION 'PAYMENT_ALLOCATION_DELETE_FORBIDDEN';
END;
$$;

REVOKE ALL ON FUNCTION public.trg_prevent_payment_allocation_delete()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_payment_allocations_prevent_delete
    ON public.payment_allocations;

CREATE TRIGGER trg_payment_allocations_prevent_delete
    BEFORE DELETE
    ON public.payment_allocations
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_prevent_payment_allocation_delete();

-- 5.5 Proteção de `public.event_passengers` contra alterações que invalidem
--     rateios ativos (B2): impede transformar passageiro com destinações
--     ativas em `COLO` isento, `CANCELLED` ou não-pagante, sem bloquear
--     alterações cadastrais legítimas.
CREATE OR REPLACE FUNCTION public.trg_validate_event_passenger_financial_integrity()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_passage_id UUID;
    v_event_start_date DATE;
    v_min_paying_age INTEGER;
    v_has_active_allocations BOOLEAN := false;
BEGIN
    IF NEW.event_id IS DISTINCT FROM OLD.event_id THEN
        RAISE EXCEPTION 'EVENT_PASSENGER_EVENT_IMMUTABLE';
    END IF;

    IF NEW.status IS NOT DISTINCT FROM OLD.status
       AND NEW.category IS NOT DISTINCT FROM OLD.category
       AND NEW.birth_date_snapshot IS NOT DISTINCT FROM OLD.birth_date_snapshot THEN
        RETURN NEW;
    END IF;

    SELECT pp.passage_id
      INTO v_passage_id
      FROM public.passage_passengers AS pp
     WHERE pp.event_passenger_id = NEW.id;

    -- Ordem canônica: 1) passages FOR UPDATE -> 2) events FOR SHARE -> 3) event_passengers FOR UPDATE
    IF v_passage_id IS NOT NULL THEN
        PERFORM 1
           FROM public.passages AS p
          WHERE p.id = v_passage_id
            FOR UPDATE;
    END IF;

    SELECT e.start_date, e.minimum_paying_age
      INTO v_event_start_date, v_min_paying_age
      FROM public.events AS e
     WHERE e.id = NEW.event_id
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'EVENT_NOT_FOUND';
    END IF;

    PERFORM 1
       FROM public.event_passengers AS ep
      WHERE ep.id = NEW.id
        FOR UPDATE;

    SELECT EXISTS (
        SELECT 1
          FROM public.passenger_days AS pd
          JOIN public.payment_allocations AS pa ON pa.passenger_day_id = pd.id
          JOIN public.payments AS py ON py.id = pa.payment_id
         WHERE pd.event_passenger_id = NEW.id
           AND py.status = 'ACTIVE'::public.payment_status
    )
      INTO v_has_active_allocations;

    IF NOT v_has_active_allocations THEN
        RETURN NEW;
    END IF;

    IF NEW.status <> 'ACTIVE'::public.passenger_status THEN
        RAISE EXCEPTION 'PASSENGER_HAS_ACTIVE_PAYMENT_ALLOCATIONS';
    END IF;

    IF NOT public.is_paying_passenger(
        NEW.category,
        NEW.birth_date_snapshot,
        v_event_start_date,
        v_min_paying_age
    ) THEN
        RAISE EXCEPTION 'PASSENGER_WITH_ACTIVE_ALLOCATIONS_MUST_REMAIN_PAYING';
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_validate_event_passenger_financial_integrity()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_event_passengers_validate_financial_integrity
    ON public.event_passengers;

CREATE TRIGGER trg_event_passengers_validate_financial_integrity
    BEFORE UPDATE
    ON public.event_passengers
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_validate_event_passenger_financial_integrity();

-- 5.6 Proteção de `public.events` contra alterações incompatíveis com
--     rateios ativos (B3): `events FOR UPDATE` atua como lock terminal
--     (sem adquirir lock em `passages`), evitando qualquer ciclo de
--     deadlock com `passages FOR UPDATE -> events FOR SHARE` enquanto
--     serializa 100% contra `INSERT/UPDATE` de rateios e edições de passageiros.
CREATE OR REPLACE FUNCTION public.trg_validate_event_financial_integrity()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NEW.daily_fare_cents IS NOT DISTINCT FROM OLD.daily_fare_cents
       AND NEW.minimum_paying_age IS NOT DISTINCT FROM OLD.minimum_paying_age
       AND NEW.start_date IS NOT DISTINCT FROM OLD.start_date THEN
        RETURN NEW;
    END IF;

    -- Serializa contra qualquer transação concorrente que detenha `events FOR SHARE`
    PERFORM 1
       FROM public.events AS e
      WHERE e.id = NEW.id
        FOR UPDATE;

    IF NEW.daily_fare_cents IS DISTINCT FROM OLD.daily_fare_cents THEN
        IF EXISTS (
            SELECT 1
              FROM public.payment_allocations AS pa
              JOIN public.payments AS py ON py.id = pa.payment_id
              JOIN public.passenger_days AS pd ON pd.id = pa.passenger_day_id
              JOIN public.event_days AS ed ON ed.id = pd.event_day_id
             WHERE ed.event_id = NEW.id
               AND py.status = 'ACTIVE'::public.payment_status
             GROUP BY pa.passenger_day_id
            HAVING pg_catalog.sum(pa.amount_cents) > NEW.daily_fare_cents
        ) THEN
            RAISE EXCEPTION 'EVENT_DAILY_FARE_BELOW_ACTIVE_ALLOCATIONS';
        END IF;
    END IF;

    IF NEW.minimum_paying_age IS DISTINCT FROM OLD.minimum_paying_age
       OR NEW.start_date IS DISTINCT FROM OLD.start_date THEN
        IF EXISTS (
            SELECT 1
              FROM public.payment_allocations AS pa
              JOIN public.payments AS py ON py.id = pa.payment_id
              JOIN public.passenger_days AS pd ON pd.id = pa.passenger_day_id
              JOIN public.event_passengers AS ep ON ep.id = pd.event_passenger_id
             WHERE ep.event_id = NEW.id
               AND py.status = 'ACTIVE'::public.payment_status
               AND NOT public.is_paying_passenger(
                   ep.category,
                   ep.birth_date_snapshot,
                   NEW.start_date,
                   NEW.minimum_paying_age
               )
        ) THEN
            RAISE EXCEPTION 'EVENT_CHANGE_INVALIDATES_ACTIVE_ALLOCATIONS';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_validate_event_financial_integrity()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_events_validate_financial_integrity
    ON public.events;

CREATE TRIGGER trg_events_validate_financial_integrity
    BEFORE UPDATE
    ON public.events
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_validate_event_financial_integrity();

-- 5.7 Proteção de `public.passages` e `public.passage_passengers` (I2):
--     impede cancelamento de passagem com pagamentos ativos e impede
--     desvinculação ou reatribuição de passageiros que deixe pagamentos
--     (inclusive legados sem rateio) ou rateios inconsistentes.
CREATE OR REPLACE FUNCTION public.trg_validate_passage_financial_integrity()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NEW.event_id IS DISTINCT FROM OLD.event_id THEN
        RAISE EXCEPTION 'PASSAGE_EVENT_IMMUTABLE';
    END IF;

    IF NEW.status IS DISTINCT FROM OLD.status
       AND NEW.status <> 'ACTIVE'::public.passage_status THEN
        PERFORM 1
           FROM public.passages AS p
          WHERE p.id = NEW.id
            FOR UPDATE;

        IF EXISTS (
            SELECT 1
              FROM public.payments AS py
             WHERE py.passage_id = NEW.id
               AND py.status = 'ACTIVE'::public.payment_status
        ) THEN
            RAISE EXCEPTION 'PASSAGE_HAS_ACTIVE_PAYMENTS';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_validate_passage_financial_integrity()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_passages_validate_financial_integrity
    ON public.passages;

CREATE TRIGGER trg_passages_validate_financial_integrity
    BEFORE UPDATE
    ON public.passages
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_validate_passage_financial_integrity();

CREATE OR REPLACE FUNCTION public.trg_validate_passage_passenger_financial_integrity()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_event_id UUID;
    v_daily_fare_cents INTEGER;
    v_event_start_date DATE;
    v_min_paying_age INTEGER;
    v_pax_category public.passenger_category;
    v_pax_birth_date DATE;
    v_pax_status public.passenger_status;
    v_active_paid_cents BIGINT := 0;
    v_remaining_expected_cents BIGINT := 0;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.passage_id IS DISTINCT FROM OLD.passage_id
           OR NEW.event_passenger_id IS DISTINCT FROM OLD.event_passenger_id THEN
            RAISE EXCEPTION 'PASSAGE_PASSENGER_LINK_IMMUTABLE';
        END IF;
        RETURN NEW;
    END IF;

    -- TG_OP = 'DELETE': Ordem canônica 1) passages FOR UPDATE -> 2) events FOR SHARE -> 3) event_passengers FOR UPDATE
    SELECT p.event_id
      INTO v_event_id
      FROM public.passages AS p
     WHERE p.id = OLD.passage_id
     FOR UPDATE;

    IF NOT FOUND OR v_event_id IS NULL THEN
        RETURN OLD;
    END IF;

    SELECT e.daily_fare_cents, e.start_date, e.minimum_paying_age
      INTO v_daily_fare_cents, v_event_start_date, v_min_paying_age
      FROM public.events AS e
     WHERE e.id = v_event_id
     FOR SHARE;

    SELECT ep.category, ep.birth_date_snapshot, ep.status
      INTO v_pax_category, v_pax_birth_date, v_pax_status
      FROM public.event_passengers AS ep
     WHERE ep.id = OLD.event_passenger_id
     FOR UPDATE;

    -- Nunca desvincular passageiro que possua qualquer rateio registrado
    IF EXISTS (
        SELECT 1
          FROM public.passenger_days AS pd
          JOIN public.payment_allocations AS pa ON pa.passenger_day_id = pd.id
         WHERE pd.event_passenger_id = OLD.event_passenger_id
    ) THEN
        RAISE EXCEPTION 'PASSENGER_HAS_PAYMENT_ALLOCATIONS';
    END IF;

    -- Se o passageiro desvinculado era pagante ativo, preservar integridade
    -- dos pagamentos ativos (inclusive históricos `allocations_known = false`).
    IF v_pax_status = 'ACTIVE'::public.passenger_status
       AND v_daily_fare_cents IS NOT NULL
       AND public.is_paying_passenger(
           v_pax_category,
           v_pax_birth_date,
           v_event_start_date,
           v_min_paying_age
       ) THEN
        IF EXISTS (
            SELECT 1
              FROM public.payments AS py
             WHERE py.passage_id = OLD.passage_id
               AND py.status = 'ACTIVE'::public.payment_status
               AND NOT py.allocations_known
        ) THEN
            RAISE EXCEPTION 'CANNOT_UNLINK_PAYING_PASSENGER_WITH_LEGACY_PAYMENTS';
        END IF;

        SELECT COALESCE(pg_catalog.sum(py.amount_cents), 0)::BIGINT
          INTO v_active_paid_cents
          FROM public.payments AS py
         WHERE py.passage_id = OLD.passage_id
           AND py.status = 'ACTIVE'::public.payment_status;

        IF v_active_paid_cents > 0 THEN
            SELECT COALESCE(pg_catalog.sum(
                CASE
                    WHEN ep.status <> 'ACTIVE'::public.passenger_status THEN 0::BIGINT
                    WHEN NOT public.is_paying_passenger(
                        ep.category,
                        ep.birth_date_snapshot,
                        v_event_start_date,
                        v_min_paying_age
                    ) THEN 0::BIGINT
                    ELSE (
                        SELECT pg_catalog.count(pd.id)
                          FROM public.passenger_days AS pd
                         WHERE pd.event_passenger_id = ep.id
                    ) * v_daily_fare_cents
                END
            ), 0)::BIGINT
              INTO v_remaining_expected_cents
              FROM public.passage_passengers AS pp
              JOIN public.event_passengers AS ep ON ep.id = pp.event_passenger_id
             WHERE pp.passage_id = OLD.passage_id
               AND pp.id <> OLD.id;

            IF v_remaining_expected_cents < v_active_paid_cents THEN
                RAISE EXCEPTION 'PASSAGE_REMAINING_EXPECTED_BELOW_ACTIVE_PAYMENTS';
            END IF;
        END IF;
    END IF;

    RETURN OLD;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_validate_passage_passenger_financial_integrity()
    FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_passage_passengers_validate_financial_integrity
    ON public.passage_passengers;

CREATE TRIGGER trg_passage_passengers_validate_financial_integrity
    BEFORE UPDATE OR DELETE
    ON public.passage_passengers
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_validate_passage_passenger_financial_integrity();

-- ---------------------------------------------------------------------
-- 6. View `public.passage_financial_summary`: receita única somente de
--    pagamentos `ACTIVE`, sem JOIN com `payment_allocations` ou recibos
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW public.passage_financial_summary
WITH (security_invoker = true)
AS
SELECT p.id AS passage_id,
       p.event_id,
       p.buyer_person_id,
       p.buyer_name_snapshot,
       p.status AS passage_status,
       p.created_at,
       e.daily_fare_cents,
       pg_catalog.count(pp.id) AS total_passengers,
       COALESCE(pg_catalog.sum(
           CASE
               WHEN ep.id IS NULL THEN 0::BIGINT
               WHEN NOT public.is_paying_passenger(
                   ep.category,
                   ep.birth_date_snapshot,
                   e.start_date,
                   e.minimum_paying_age
               ) THEN 0::BIGINT
               ELSE (
                   SELECT pg_catalog.count(pd.id)
                     FROM public.passenger_days AS pd
                    WHERE pd.event_passenger_id = ep.id
               ) * e.daily_fare_cents
           END
       ), 0::NUMERIC)::INTEGER AS total_expected_cents,
       COALESCE(pay.total_paid_cents, 0::BIGINT)::INTEGER AS total_paid_cents,
       (
           COALESCE(pg_catalog.sum(
               CASE
                   WHEN ep.id IS NULL THEN 0::BIGINT
                   WHEN NOT public.is_paying_passenger(
                       ep.category,
                       ep.birth_date_snapshot,
                       e.start_date,
                       e.minimum_paying_age
                   ) THEN 0::BIGINT
                   ELSE (
                       SELECT pg_catalog.count(pd.id)
                         FROM public.passenger_days AS pd
                        WHERE pd.event_passenger_id = ep.id
                   ) * e.daily_fare_cents
               END
           ), 0::NUMERIC) - COALESCE(pay.total_paid_cents, 0::BIGINT)::NUMERIC
       )::INTEGER AS balance_cents,
       CASE
           WHEN COALESCE(pg_catalog.sum(
               CASE
                   WHEN ep.id IS NULL THEN 0::BIGINT
                   WHEN NOT public.is_paying_passenger(
                       ep.category,
                       ep.birth_date_snapshot,
                       e.start_date,
                       e.minimum_paying_age
                   ) THEN 0::BIGINT
                   ELSE (
                       SELECT pg_catalog.count(pd.id)
                         FROM public.passenger_days AS pd
                        WHERE pd.event_passenger_id = ep.id
                   ) * e.daily_fare_cents
               END
           ), 0::NUMERIC) = 0::NUMERIC THEN 'NOT_APPLICABLE'::TEXT
           WHEN COALESCE(pay.total_paid_cents, 0::BIGINT) = 0 THEN 'UNPAID'::TEXT
           WHEN COALESCE(pay.total_paid_cents, 0::BIGINT)::NUMERIC < COALESCE(pg_catalog.sum(
               CASE
                   WHEN ep.id IS NULL THEN 0::BIGINT
                   WHEN NOT public.is_paying_passenger(
                       ep.category,
                       ep.birth_date_snapshot,
                       e.start_date,
                       e.minimum_paying_age
                   ) THEN 0::BIGINT
                   ELSE (
                       SELECT pg_catalog.count(pd.id)
                         FROM public.passenger_days AS pd
                        WHERE pd.event_passenger_id = ep.id
                   ) * e.daily_fare_cents
               END
           ), 0::NUMERIC) THEN 'PARTIALLY_PAID'::TEXT
           WHEN COALESCE(pay.total_paid_cents, 0::BIGINT)::NUMERIC = COALESCE(pg_catalog.sum(
               CASE
                   WHEN ep.id IS NULL THEN 0::BIGINT
                   WHEN NOT public.is_paying_passenger(
                       ep.category,
                       ep.birth_date_snapshot,
                       e.start_date,
                       e.minimum_paying_age
                   ) THEN 0::BIGINT
                   ELSE (
                       SELECT pg_catalog.count(pd.id)
                         FROM public.passenger_days AS pd
                        WHERE pd.event_passenger_id = ep.id
                   ) * e.daily_fare_cents
               END
           ), 0::NUMERIC) THEN 'PAID'::TEXT
           ELSE 'OVERPAID'::TEXT
       END AS financial_status
  FROM public.passages AS p
  JOIN public.events AS e ON e.id = p.event_id
  LEFT JOIN public.passage_passengers AS pp ON pp.passage_id = p.id
  LEFT JOIN public.event_passengers AS ep ON ep.id = pp.event_passenger_id
  LEFT JOIN (
      SELECT payments.passage_id,
             pg_catalog.sum(payments.amount_cents) AS total_paid_cents
        FROM public.payments
       WHERE payments.status = 'ACTIVE'::public.payment_status
       GROUP BY payments.passage_id
  ) AS pay ON pay.passage_id = p.id
 GROUP BY p.id, e.id, pay.total_paid_cents;

REVOKE ALL ON TABLE public.passage_financial_summary FROM PUBLIC, anon;
GRANT SELECT ON TABLE public.passage_financial_summary TO authenticated;
GRANT ALL ON TABLE public.passage_financial_summary TO service_role;

-- ---------------------------------------------------------------------
-- 7. RLS e revogação de DML direto em `payments` e `payment_allocations`
-- ---------------------------------------------------------------------
ALTER TABLE public.payment_allocations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Only financial staff can view payment allocations"
    ON public.payment_allocations;

CREATE POLICY "Only financial staff can view payment allocations"
    ON public.payment_allocations
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1
              FROM public.payments AS pay
              JOIN public.passages AS p ON p.id = pay.passage_id
             WHERE pay.id = payment_allocations.payment_id
               AND (
                   public.is_event_coordinator(p.event_id)
                   OR public.has_event_permission(p.event_id, 'view_financial_data')
               )
        )
    );

-- Remover policies de escrita direta em `public.payments` e revogar DML
DROP POLICY IF EXISTS "payments_insert_financial_only" ON public.payments;
DROP POLICY IF EXISTS "payments_update_financial_only" ON public.payments;
DROP POLICY IF EXISTS "payments_delete_financial_only" ON public.payments;

REVOKE ALL ON TABLE public.payments FROM PUBLIC, anon;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, TRIGGER, REFERENCES
    ON TABLE public.payments
    FROM authenticated;
GRANT SELECT ON TABLE public.payments TO authenticated;
GRANT ALL ON TABLE public.payments TO service_role;

REVOKE ALL ON TABLE public.payment_allocations FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.payment_allocations TO authenticated;
GRANT ALL ON TABLE public.payment_allocations TO service_role;
