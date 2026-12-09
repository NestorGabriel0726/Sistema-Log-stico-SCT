-- C2H disposable capacity candidate. Not a migration or activation.
-- Preserve the checked-in 70th migration byte for byte.
BEGIN;
DO $guard$
BEGIN
  IF current_user <> 'postgres' OR current_database() <> 'postgres'
    OR pg_catalog.current_setting('server_version_num')::int / 10000 <> 17
    OR NOT EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations WHERE version='20261209192737')
  THEN RAISE EXCEPTION 'R42_CAPACITY_INSTALL_CONTEXT'; END IF;
END;
$guard$;
-- Drain staging before installation; never silently discard live snapshots.
LOCK TABLE sct_financial_snapshot_private.snapshots IN ACCESS EXCLUSIVE MODE;
DO $empty$
BEGIN
  IF EXISTS (SELECT 1 FROM sct_financial_snapshot_private.snapshots)
    OR EXISTS (SELECT 1 FROM sct_financial_snapshot_private.rows)
  THEN RAISE EXCEPTION 'R42_CAPACITY_STAGING_NOT_EMPTY'; END IF;
END;
$empty$;
-- Conservative provisional simultaneous snapshot capacity, not an event,
-- passenger, subscription or cumulative usage quota. Logical body bound:
-- 8 x 32 MiB, not a bound on disk, WAL, temporary work or MVCC bloat.
CREATE TABLE sct_financial_snapshot_private.capacity_slots (
  slot smallint PRIMARY KEY CHECK (slot BETWEEN 1 AND 8)
);
INSERT INTO sct_financial_snapshot_private.capacity_slots
SELECT n::smallint FROM pg_catalog.generate_series(1,8) AS t(n);
ALTER TABLE sct_financial_snapshot_private.capacity_slots ENABLE ROW LEVEL SECURITY;
ALTER TABLE sct_financial_snapshot_private.capacity_slots FORCE ROW LEVEL SECURITY;
REVOKE ALL ON sct_financial_snapshot_private.capacity_slots
  FROM PUBLIC,anon,authenticated,authenticator,service_role,sct_financial_snapshot_executor;
ALTER TABLE sct_financial_snapshot_private.snapshots
  ADD COLUMN capacity_slot smallint NOT NULL
    REFERENCES sct_financial_snapshot_private.capacity_slots(slot),
  ADD CONSTRAINT financial_snapshot_capacity_unique UNIQUE(capacity_slot);
-- Owner-only allocator sees occupied slots across all environments, never
-- returns other tenants' data and does not participate in financial reads.
-- No global lock held across capture: independent opens can reserve distinct
-- rows. A unique constraint is the final race fence even if visibility changes
-- between the anti-join and the slot lock. All failures roll back the insert.
CREATE FUNCTION sct_financial_snapshot_private.assign_capacity_slot() RETURNS trigger
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path='' AS $slot$
DECLARE selected_slot smallint;
BEGIN
  IF NEW.capacity_slot IS NOT NULL
    OR NEW.owner_id IS DISTINCT FROM auth.uid()
    OR NEW.session_id::text IS DISTINCT FROM (auth.jwt()->>'session_id')
    OR NOT sct_financial_snapshot_private.session_is_live()
    OR NOT COALESCE(public.has_event_permission(NEW.event_id,'view_financial_data'),false)
    OR NOT EXISTS (SELECT 1 FROM public.events e
      WHERE e.id=NEW.event_id AND e.congregation_id=NEW.environment_id)
  THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='R42_CAPACITY_SCOPE_DENIED'; END IF;
  SELECT q.slot INTO selected_slot FROM sct_financial_snapshot_private.capacity_slots q
  WHERE NOT EXISTS (SELECT 1 FROM sct_financial_snapshot_private.snapshots s
    WHERE s.capacity_slot=q.slot)
  ORDER BY q.slot LIMIT 1 FOR UPDATE OF q SKIP LOCKED;
  IF selected_slot IS NULL THEN
    RAISE EXCEPTION USING ERRCODE='54000',MESSAGE='R42_CAPACITY_BUSY';
  END IF;
  NEW.capacity_slot := selected_slot;
  RETURN NEW;
END;
$slot$;
REVOKE ALL ON FUNCTION sct_financial_snapshot_private.assign_capacity_slot()
  FROM PUBLIC,anon,authenticated,authenticator,service_role,sct_financial_snapshot_executor;
CREATE TRIGGER financial_snapshot_capacity_before_insert
  BEFORE INSERT ON sct_financial_snapshot_private.snapshots
  FOR EACH ROW EXECUTE FUNCTION sct_financial_snapshot_private.assign_capacity_slot();
DO $acl$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_catalog.unnest(ARRAY[
    'anon','authenticated','authenticator','service_role','sct_financial_snapshot_executor']) AS r(role_name)
    WHERE pg_catalog.has_table_privilege(r.role_name,'sct_financial_snapshot_private.capacity_slots',
      'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
      OR pg_catalog.has_function_privilege(r.role_name,
        'sct_financial_snapshot_private.assign_capacity_slot()','EXECUTE'))
    OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_class
      WHERE oid='sct_financial_snapshot_private.capacity_slots'::regclass
        AND relrowsecurity AND relforcerowsecurity)
    OR (SELECT count(*) FROM sct_financial_snapshot_private.capacity_slots)<>8
  THEN RAISE EXCEPTION 'R42_CAPACITY_UNSAFE_ACL'; END IF;
END;
$acl$;
COMMIT;
