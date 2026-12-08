-- Disposable CI candidate ONLY. Apply in a transaction after the versioned
-- baseline tests. Never apply to a hosted database or via migration history.
DO $guard$
BEGIN
 IF current_user <> 'postgres' OR current_database() <> 'postgres'
    OR current_setting('sct.disposable_retention_ci',true) IS DISTINCT FROM '1'
 THEN RAISE EXCEPTION 'RETENTION_CANDIDATE_DENIED'; END IF;
END $guard$;

ALTER TABLE sct_enrollment_private.reservations ADD COLUMN compacted_at timestamptz;

-- Replace only the old key/attempt pairing CHECK. Assert its exact structural
-- identity; do not remove primary/unique replay constraints or any other checks.
DO $pair$
DECLARE n name; c integer;
BEGIN
 SELECT count(*),min(conname::text)::name INTO c,n
 FROM pg_constraint WHERE conrelid='sct_enrollment_private.reservations'::regclass
 AND contype='c'
 AND pg_get_expr(conbin,conrelid) LIKE '%public_key_hex IS NULL%attempt_id IS NULL%'
 AND cardinality(conkey)=2;
 IF c<>1 THEN RAISE EXCEPTION 'RETENTION_PAIR_CONSTRAINT_UNEXPECTED'; END IF;
 EXECUTE format('ALTER TABLE sct_enrollment_private.reservations DROP CONSTRAINT %I',n);
END $pair$;
ALTER TABLE sct_enrollment_private.reservations ADD CONSTRAINT enrollment_compacted_shape CHECK (
 (compacted_at IS NULL AND ((public_key_hex IS NULL)=(attempt_id IS NULL)))
 OR (compacted_at IS NOT NULL AND state='REVOKED' AND public_key_hex IS NULL
     AND crl_revision IS NULL AND jwks_revision IS NULL AND crl_document_hash IS NULL
     AND jwks_document_hash IS NULL AND verified_at IS NULL
     AND compacted_at>=expires_at+interval '24 hours')
);
CREATE INDEX sct_enrollment_history_scope_idx ON sct_enrollment_private.reservations(account_id,environment_id,created_at);
CREATE INDEX sct_enrollment_compaction_idx ON sct_enrollment_private.reservations(expires_at,installation_id) WHERE compacted_at IS NULL;

CREATE OR REPLACE FUNCTION sct_enrollment_private.reserve(p_account uuid,p_env uuid,p_session uuid,p_install uuid,p_hash text,p_ttl integer)
RETURNS boolean LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $i14$
DECLARE t timestamptz;
BEGIN
 -- The membership row lock plus fresh command snapshots serialize issuance.
 IF current_setting('transaction_isolation') <> 'read committed' THEN RETURN false; END IF;
 IF p_install IS NULL OR p_hash IS NULL OR p_hash !~ '^[0-9a-f]{64}$' OR p_ttl IS NULL OR p_ttl<1 OR p_ttl>300000
    OR NOT sct_enrollment_private.lock_live_scope(p_account,p_env,p_session) THEN RETURN false; END IF;
 t:=clock_timestamp();
 -- Count all committed issuances, regardless of current state or session.
 IF (SELECT count(*) FROM sct_enrollment_private.reservations WHERE account_id=p_account AND environment_id=p_env
      AND created_at>t-interval '24 hours')>=32 THEN RETURN false; END IF;
 -- Preserve the original simultaneous-reservation limit.
 IF (SELECT count(*) FROM sct_enrollment_private.reservations WHERE account_id=p_account AND environment_id=p_env
      AND state IN ('RESERVED','VERIFYING') AND expires_at>t)>=8 THEN RETURN false; END IF;
 INSERT INTO sct_enrollment_private.reservations(installation_id,account_id,environment_id,session_id,nonce_hash,created_at,expires_at,state)
 VALUES(p_install,p_account,p_env,p_session,p_hash,t,t+p_ttl*interval '1 millisecond','RESERVED') ON CONFLICT DO NOTHING;
 RETURN FOUND;
END $i14$;


-- No client-controlled timestamp, no deletion, no scheduler, no new service grants.
-- Preserve installation_id, nonce_hash, attempt_id, scope and issue/expiry times.
-- A terminal compacted row can never satisfy claim or finish; retire is idempotent.
CREATE FUNCTION sct_enrollment_private.compact_expired(p_limit integer)
RETURNS integer LANGUAGE plpgsql VOLATILE SECURITY INVOKER SET search_path='' AS $compact$
DECLARE t timestamptz:=clock_timestamp(); n integer;
BEGIN
 IF p_limit IS NULL OR p_limit<1 OR p_limit>100 THEN RETURN 0; END IF;
 WITH batch AS (
   SELECT installation_id FROM sct_enrollment_private.reservations
   WHERE compacted_at IS NULL AND expires_at<=t-interval '24 hours'
   ORDER BY expires_at,installation_id LIMIT p_limit FOR UPDATE SKIP LOCKED
 )
 UPDATE sct_enrollment_private.reservations r SET state='REVOKED',public_key_hex=NULL,
 crl_revision=NULL,jwks_revision=NULL,crl_document_hash=NULL,jwks_document_hash=NULL,
 verified_at=NULL,compacted_at=t FROM batch b WHERE r.installation_id=b.installation_id;
 GET DIAGNOSTICS n=ROW_COUNT;
 RETURN n;
END $compact$;
REVOKE ALL ON FUNCTION sct_enrollment_private.compact_expired(integer)
 FROM PUBLIC,anon,authenticated,service_role,authenticator,sct_attestation_fixture,sct_fid_proof_fixture,sct_enroll_trust_ci,sct_enroll_verify_ci;
