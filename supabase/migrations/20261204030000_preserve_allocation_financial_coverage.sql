-- E.1B.4 follow-up: prevent new financial deficits after a verified allocation.
-- Existing historical allocations are not silently reclassified or deleted.
-- E.1B.2's BEFORE trigger retains the existing rateio limit / exemption errors.
-- The event row is the terminal lock: never lock passages from this trigger.
CREATE FUNCTION public.trg_preserve_event_allocation_coverage()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF (NEW.daily_fare_cents, NEW.minimum_paying_age, NEW.start_date)
       IS NOT DISTINCT FROM (OLD.daily_fare_cents, OLD.minimum_paying_age, OLD.start_date) THEN
        RETURN NEW;
    END IF;

    -- No increase in an active allocation's explicit funding deficit, even if
    -- legacy or unassigned money exists in the passage.
    IF EXISTS (
        SELECT 1
        FROM public.event_passengers ep
        JOIN public.passenger_days pd ON pd.event_passenger_id = ep.id
        JOIN public.passenger_allocations va ON va.passenger_day_id = pd.id
        LEFT JOIN public.passage_passengers pp ON pp.event_passenger_id = ep.id
        CROSS JOIN LATERAL (
            SELECT coalesce(pg_catalog.sum(a.amount_cents), 0) AS covered
            FROM public.payment_allocations a
            JOIN public.payments py ON py.id = a.payment_id
            WHERE a.passenger_day_id = pd.id AND py.passage_id = pp.passage_id
              AND py.status = 'ACTIVE' AND py.allocations_known
        ) funds
        WHERE ep.event_id = NEW.id AND ep.status = 'ACTIVE' AND va.status = 'ACTIVE'
          AND greatest(
            CASE WHEN public.is_paying_passenger(ep.category, ep.birth_date_snapshot, NEW.start_date, NEW.minimum_paying_age)
                 THEN NEW.daily_fare_cents ELSE 0 END - funds.covered, 0)
          > greatest(
            CASE WHEN public.is_paying_passenger(ep.category, ep.birth_date_snapshot, OLD.start_date, OLD.minimum_paying_age)
                 THEN OLD.daily_fare_cents ELSE 0 END - funds.covered, 0)
    ) THEN
        RAISE EXCEPTION 'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE';
    END IF;

    -- Apply the compound RPC's existing passage-level invariants to direct
    -- event updates too, including overpayment and legacy historical coverage.
    PERFORM public._check_passage_finance(p.id)
    FROM public.passages p WHERE p.event_id = NEW.id AND p.status = 'ACTIVE';

    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_preserve_event_allocation_coverage() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_events_preserve_allocation_coverage
    AFTER UPDATE OF daily_fare_cents, minimum_paying_age, start_date ON public.events
    FOR EACH ROW EXECUTE FUNCTION public.trg_preserve_event_allocation_coverage();

-- The E.1B.2 BEFORE trigger already locks passage -> event -> passenger for
-- category, birth date and status changes. Here we check operational effects.
-- A non-seat passenger cannot become a seat occupant in-place: the allocation
-- must first be released, then made again through the capacity/financial gate.
CREATE FUNCTION public.trg_preserve_passenger_allocation_coverage()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_event public.events%ROWTYPE;
BEGIN
    IF (NEW.category, NEW.birth_date_snapshot, NEW.status)
       IS NOT DISTINCT FROM (OLD.category, OLD.birth_date_snapshot, OLD.status) THEN
        RETURN NEW;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.passenger_days pd
        JOIN public.passenger_allocations va ON va.passenger_day_id = pd.id
        WHERE pd.event_passenger_id = NEW.id AND va.status = 'ACTIVE'
    ) THEN
        RETURN NEW;
    END IF;

    IF NOT public.passenger_occupies_seat(OLD.category)
       AND public.passenger_occupies_seat(NEW.category) THEN
        RAISE EXCEPTION 'ACTIVE_ALLOCATION_SEAT_CATEGORY_CHANGE';
    END IF;

    SELECT * INTO v_event FROM public.events WHERE id = NEW.event_id;
    IF NEW.status = 'ACTIVE'
       AND public.is_paying_passenger(NEW.category, NEW.birth_date_snapshot, v_event.start_date, v_event.minimum_paying_age)
       AND (OLD.status <> 'ACTIVE' OR NOT public.is_paying_passenger(
            OLD.category, OLD.birth_date_snapshot, v_event.start_date, v_event.minimum_paying_age))
       AND EXISTS (
            SELECT 1
            FROM public.passenger_days pd
            JOIN public.passenger_allocations va ON va.passenger_day_id = pd.id
            LEFT JOIN public.passage_passengers pp ON pp.event_passenger_id = NEW.id
            WHERE pd.event_passenger_id = NEW.id AND va.status = 'ACTIVE'
              AND coalesce((
                SELECT pg_catalog.sum(a.amount_cents)
                FROM public.payment_allocations a
                JOIN public.payments py ON py.id = a.payment_id
                WHERE a.passenger_day_id = pd.id AND py.passage_id = pp.passage_id
                  AND py.status = 'ACTIVE' AND py.allocations_known
              ), 0) < v_event.daily_fare_cents
       ) THEN
        RAISE EXCEPTION 'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE';
    END IF;
    RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.trg_preserve_passenger_allocation_coverage() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_event_passengers_preserve_allocation_coverage
    AFTER UPDATE OF category, birth_date_snapshot, status ON public.event_passengers
    FOR EACH ROW EXECUTE FUNCTION public.trg_preserve_passenger_allocation_coverage();
