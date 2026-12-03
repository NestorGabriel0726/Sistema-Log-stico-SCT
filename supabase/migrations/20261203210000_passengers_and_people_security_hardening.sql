-- =====================================================================
-- Etapa D.4.3 — Hardening de segurança de public.event_passengers
-- e public.people
--
-- Objetivo:
-- 1. Fechar escrita direta (INSERT, UPDATE, DELETE) em
--    public.event_passengers e public.people para PUBLIC, anon e
--    authenticated, removendo as policies permissivas de escrita direta
--    e revogando os privilégios diretos correspondentes.
-- 2. Preservar integralmente as policies de SELECT e o isolamento por
--    evento/congregação, bem como todas as RPCs SECURITY DEFINER
--    existentes (propriedade de postgres).
-- 3. Garantir integridade em public.event_passengers:
--    - Constraint anti-autorresponsabilidade (idempotente).
--    - Trigger BEFORE INSERT OR UPDATE validando existência do evento e
--      correspondência de congregação entre people e events.
-- 4. Impedir exclusão física de public.people ainda referenciada em
--    fluxos operacionais (evitando apagamento silencioso por FKs
--    ON DELETE SET NULL).
-- =====================================================================

-- ---------------------------------------------------------------------
-- A. Tabela public.event_passengers
-- ---------------------------------------------------------------------

-- 1. Remover policies de escrita direta (preserva SELECT existente)
DROP POLICY IF EXISTS "event_passengers_insert_authorized" ON public.event_passengers;
DROP POLICY IF EXISTS "event_passengers_update_authorized" ON public.event_passengers;

-- 2. Revogar privilégios diretos de escrita (preserva SELECT para authenticated)
REVOKE INSERT, UPDATE, DELETE ON TABLE public.event_passengers FROM PUBLIC;
REVOKE INSERT, UPDATE, DELETE ON TABLE public.event_passengers FROM anon;
REVOKE INSERT, UPDATE, DELETE ON TABLE public.event_passengers FROM authenticated;

-- 3. Garantir constraint anti-autorresponsabilidade (idempotente)
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.event_passengers'::regclass
          AND conname = 'chk_event_passengers_responsible_not_self'
    ) THEN
        ALTER TABLE public.event_passengers
            ADD CONSTRAINT chk_event_passengers_responsible_not_self
            CHECK (responsible_passenger_id IS NULL OR responsible_passenger_id <> id);
    END IF;
END;
$$;

-- 4. Trigger de integridade de congregação (INSERT e UPDATE de event_id/person_id)
CREATE OR REPLACE FUNCTION public.trg_validate_event_passenger_congregation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_event_congregation_id UUID;
    v_person_congregation_id UUID;
BEGIN
    IF TG_OP = 'UPDATE'
       AND NEW.event_id IS NOT DISTINCT FROM OLD.event_id
       AND NEW.person_id IS NOT DISTINCT FROM OLD.person_id THEN
        RETURN NEW;
    END IF;

    SELECT e.congregation_id
      INTO v_event_congregation_id
      FROM public.events AS e
     WHERE e.id = NEW.event_id;

    IF NOT FOUND OR v_event_congregation_id IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'EVENT_NOT_FOUND: Event does not exist for passenger.';
    END IF;

    IF NEW.person_id IS NOT NULL THEN
        SELECT p.congregation_id
          INTO v_person_congregation_id
          FROM public.people AS p
         WHERE p.id = NEW.person_id;

        IF NOT FOUND OR v_person_congregation_id IS NULL THEN
            RAISE EXCEPTION USING
                ERRCODE = '23503',
                MESSAGE = 'PERSON_NOT_FOUND: Person does not exist for passenger.';
        END IF;

        IF v_person_congregation_id IS DISTINCT FROM v_event_congregation_id THEN
            RAISE EXCEPTION USING
                ERRCODE = '23514',
                MESSAGE = 'PERSON_CONGREGATION_MISMATCH: Person does not belong to the event congregation.';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_validate_event_passenger_congregation() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.trg_validate_event_passenger_congregation() FROM anon;
REVOKE ALL ON FUNCTION public.trg_validate_event_passenger_congregation() FROM authenticated;

DROP TRIGGER IF EXISTS trg_event_passengers_validate_congregation ON public.event_passengers;
CREATE TRIGGER trg_event_passengers_validate_congregation
    BEFORE INSERT OR UPDATE OF event_id, person_id
    ON public.event_passengers
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_validate_event_passenger_congregation();

COMMENT ON FUNCTION public.trg_validate_event_passenger_congregation() IS
    'Valida em INSERT/UPDATE que o evento existe e que person_id, quando preenchido, pertence à mesma congregação do evento.';

-- ---------------------------------------------------------------------
-- B. Tabela public.people
-- ---------------------------------------------------------------------

-- 1. Remover policies de escrita direta (preserva people_select_authorized)
DROP POLICY IF EXISTS "people_insert_authorized" ON public.people;
DROP POLICY IF EXISTS "people_update_authorized" ON public.people;
DROP POLICY IF EXISTS "people_delete_admin_only" ON public.people;

-- 2. Revogar privilégios diretos de escrita (preserva SELECT para authenticated)
REVOKE INSERT, UPDATE, DELETE ON TABLE public.people FROM PUBLIC;
REVOKE INSERT, UPDATE, DELETE ON TABLE public.people FROM anon;
REVOKE INSERT, UPDATE, DELETE ON TABLE public.people FROM authenticated;

-- 3. Trigger BEFORE DELETE impedindo exclusão física de pessoa referenciada
CREATE OR REPLACE FUNCTION public.trg_prevent_delete_referenced_person()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM public.event_passengers AS ep
         WHERE ep.person_id = OLD.id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'PERSON_IN_USE: Cannot delete person referenced as event passenger.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.event_passengers AS ep
         WHERE ep.responsible_person_id = OLD.id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'PERSON_IN_USE: Cannot delete person referenced as passenger responsible.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.passages AS p
         WHERE p.buyer_person_id = OLD.id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'PERSON_IN_USE: Cannot delete person referenced as passage buyer.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.vehicles AS v
         WHERE v.operational_captain_person_id = OLD.id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'PERSON_IN_USE: Cannot delete person referenced as vehicle captain.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.vehicles AS v
         WHERE v.operational_helper_person_id = OLD.id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'PERSON_IN_USE: Cannot delete person referenced as vehicle helper.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.event_staff AS es
         WHERE es.person_id = OLD.id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23503',
            MESSAGE = 'PERSON_IN_USE: Cannot delete person referenced in event staff.';
    END IF;

    RETURN OLD;
END;
$$;

REVOKE ALL ON FUNCTION public.trg_prevent_delete_referenced_person() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.trg_prevent_delete_referenced_person() FROM anon;
REVOKE ALL ON FUNCTION public.trg_prevent_delete_referenced_person() FROM authenticated;

DROP TRIGGER IF EXISTS trg_people_prevent_delete_when_referenced ON public.people;
CREATE TRIGGER trg_people_prevent_delete_when_referenced
    BEFORE DELETE
    ON public.people
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_prevent_delete_referenced_person();

COMMENT ON FUNCTION public.trg_prevent_delete_referenced_person() IS
    'Impede exclusão física de public.people enquanto houver referências operacionais em event_passengers, passages, vehicles ou event_staff.';
