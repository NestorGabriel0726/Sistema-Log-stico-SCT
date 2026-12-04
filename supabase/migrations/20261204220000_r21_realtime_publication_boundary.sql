-- R2.1: retain the existing publication allowlist; never replicate DELETE or
-- TRUNCATE. Postgres Changes cannot authorize a deleted row against RLS.
-- The Flutter client reconciles deletions using authoritative SELECTs.
-- No additional tables, grants, RLS policies or business RPCs are changed.
ALTER PUBLICATION supabase_realtime SET TABLE
    public.events,
    public.event_days,
    public.vehicles,
    public.vehicle_stops,
    public.event_passengers,
    public.passenger_allocations,
    public.check_ins,
    public.passages,
    public.payments,
    public.notifications;

ALTER PUBLICATION supabase_realtime SET (publish = 'insert, update');
