"""Real local SQL concurrency of invitation RPCs, no external HTTP or email.

Run after all historical DB gates, in the disposable Actions stack only.
Synthetic committed fixtures are destroyed by the existing always() stack
cleanup. Never print tokens, SQL containing tokens, or raw error bodies.
"""
import json
import os
import re
import threading

from fase_e1b2_multisession_concurrency_test import (
    PsqlSession, run_sql, run_async_command, wait_app_locked,
)

DSN = "postgresql://postgres:postgres@127.0.0.1:54322/postgres"
assert os.environ.get("GITHUB_ACTIONS") == "true"
assert os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
assert os.environ.get("GITHUB_REF") == "refs/heads/sct/r5-integrated"
assert os.environ.get("SCT_R612_DISPOSABLE_CI") == "1"


def scalar(statement):
    result = run_sql(DSN, statement)
    assert result.returncode == 0, "R612 local SQL failed (raw error withheld)"
    return result.stdout.strip()


def auth(user):
    if user is None:
        return "SET LOCAL ROLE anon; SET LOCAL statement_timeout='8s';"
    return (
        "SET LOCAL ROLE authenticated; "
        f"SET LOCAL request.jwt.claim.sub='{user}'; "
        f"SET LOCAL request.jwt.claims='{json.dumps({'sub': user, 'role': 'authenticated'})}'; "
        "SET LOCAL statement_timeout='8s';"
    )


def case(n, expired=False):
    prefix = f"e612{n:04x}-0000-4000-8000-"
    admin, guest, env = [prefix + f"{i:012}" for i in range(1, 4)]
    aemail, gemail = f"r612.admin{n}@example.test", f"r612.guest{n}@example.test"
    scalar(f"""BEGIN;
      INSERT INTO auth.users(id,email,aud,role,encrypted_password,email_confirmed_at,created_at,updated_at)
      VALUES ('{admin}','{aemail}','authenticated','authenticated','',now(),now(),now()),
             ('{guest}','{gemail}','authenticated','authenticated','',now(),now(),now());
      INSERT INTO public.profiles(id,email,full_name) VALUES
        ('{admin}','{aemail}','R612 synthetic admin'),('{guest}','{gemail}','R612 synthetic guest')
      ON CONFLICT(id) DO NOTHING;
      INSERT INTO public.congregations(id,name,code,city,state)
        VALUES ('{env}','R612 synthetic invitation','R612-INV-{n}','Salvador','BA');
      INSERT INTO public.congregation_members(congregation_id,user_id,role,status)
        VALUES ('{env}','{admin}','ADMIN','ACTIVE');
      COMMIT;""")
    result = json.loads(scalar(
        f"{auth(admin)} SELECT public.create_environment_invitation('{gemail}','{env}',7,NULL);"))
    inv, token = result["invitation_id"], result["token"]
    assert re.fullmatch(r"[0-9a-f-]{36}", inv)
    assert re.fullmatch(r"[0-9a-f]{64}", token)
    if expired:
        scalar(f"UPDATE public.invitations SET expires_at=now()-interval '1 day' WHERE id='{inv}'")
    accept = f"public.accept_environment_invitation('{inv}','{token}')"
    revoke = f"public.revoke_environment_invitation('{inv}')"
    rotate = f"public.rotate_environment_invitation_token('{inv}')"
    peek = f"public.peek_environment_invitation('{inv}','{token}')"

    def state(status, accepted):
        actual = json.loads(scalar(f"""SELECT json_build_array(
          (SELECT status FROM public.invitations WHERE id='{inv}'),
          (SELECT count(*) FROM public.congregation_members
            WHERE congregation_id='{env}' AND user_id='{guest}' AND role='MEMBER' AND status='ACTIVE'),
          (SELECT count(*) FROM public.congregation_members WHERE congregation_id='{env}' AND user_id='{guest}'),
          (SELECT count(*) FROM public.event_staff s JOIN public.events e ON e.id=s.event_id
            WHERE e.congregation_id='{env}' AND s.user_id='{guest}'),
          (SELECT count(*) FROM public.access_assignments WHERE congregation_id='{env}' AND user_id='{guest}'),
          (SELECT count(*) FROM public.audit_logs WHERE entity_id='{inv}' AND action='ACCEPT_ENVIRONMENT_INVITATION')
        )"""))
        assert actual == [status, int(accepted), int(accepted), 0, 0, int(accepted)], (
            f"R612 invitation persisted state mismatch: case={n} status={actual[0]}")
    return admin, guest, accept, revoke, rotate, peek, state


def race(label, first_user, first_expr, second_user, second_expr, expected_error=None,
         second_field='success', second_value='true'):
    first = PsqlSession(DSN, "r612_inv_first")
    box = {}
    worker = threading.Thread(target=run_async_command, args=(
        DSN, "r612_inv_second",
        f"{auth(second_user)} SELECT ({second_expr})->>'{second_field}';", box))
    try:
        assert first.exec_sync(f"BEGIN; {auth(first_user)}").splitlines()[0] == "BEGIN", label
        assert first.exec_sync(f"SELECT ({first_expr})->>'success';") == "true", label
        worker.start()
        assert wait_app_locked(DSN, "r612_inv_second"), f"{label}: no lock wait"
        assert first.exec_sync("COMMIT;") == "COMMIT", f"{label}: first commit failed"
    finally:
        first.close()
        if worker.ident is not None:
            worker.join(10)
            if worker.is_alive():
                proc = box.get("proc")
                if proc is not None:
                    proc.kill()
                worker.join(3)
    assert not worker.is_alive() and "returncode" in box, label
    if expected_error:
        err = str(box.get("stderr", ""))
        assert box["returncode"] != 0 and f"P0001: {expected_error}" in err and "40P01" not in err, (
            f"{label}: unexpected rejection (raw error withheld)")
    else:
        assert box["returncode"] == 0 and box["stdout"].strip() == second_value, label
    print(f"R612_INVITE_LOCK label={label} lock_wait=true first_commit=true second_expected=true")


def suite(offset=0, historical=False):
    a,g,accept,revoke,rotate,peek,state = case(offset+1)
    race("accept_accept",g,accept,g,accept,"INVITATION_ALREADY_ACCEPTED")
    state("ACCEPTED",True)
    print(f"PASS: R612_INVITE_{'HISTORICAL' if historical else 'RACE'} accept_accept")

    a,g,accept,revoke,rotate,peek,state = case(offset+2)
    race("revoke_accept",a,revoke,g,accept,"INVITATION_REVOKED")
    state("REVOKED",False)
    print(f"PASS: R612_INVITE_{'HISTORICAL' if historical else 'RACE'} revoke_accept")

    a,g,accept,revoke,rotate,peek,state = case(offset+3)
    race("accept_revoke",g,accept,a,revoke,"INVITATION_NOT_PENDING")
    state("ACCEPTED",True)
    print(f"PASS: R612_INVITE_{'HISTORICAL' if historical else 'RACE'} accept_revoke")

    a,g,accept,revoke,rotate,peek,state = case(offset+4)
    race("rotate_accept",a,rotate,g,accept,"INVALID_INVITATION_TOKEN")
    state("PENDING",False)
    print(f"PASS: R612_INVITE_{'HISTORICAL' if historical else 'RACE'} rotate_accept")

    a,g,accept,revoke,rotate,peek,state = case(offset+5)
    race("accept_rotate",g,accept,a,rotate,"INVITATION_NOT_PENDING")
    state("ACCEPTED",True)
    print(f"PASS: R612_INVITE_{'HISTORICAL' if historical else 'RACE'} accept_rotate")

    # Baseline reproduces the exact observed defect; candidate must preserve
    # the original acceptance invariant, including the returned status.
    a,g,accept,revoke,rotate,peek,state = case(offset+6,expired=True)
    if historical:
        race("historical_revoke_expired_peek",a,revoke,g,peek,
             second_field="status",second_value="EXPIRED")
        state("EXPIRED",False)
        print("R612_INVITE_HISTORICAL_DEFECT expected=REVOKED actual=EXPIRED reproduced=true")
        return
    race("revoke_expired_peek",a,revoke,g,peek,
         second_field="status",second_value="REVOKED")
    state("REVOKED",False)
    print("PASS: R612_INVITE_RACE revoke_expired_peek")

    # Reverse lock order: peek expires the invite before admin revocation.
    a,g,accept,revoke,rotate,peek,state = case(offset+7,expired=True)
    race("expired_peek_revoke",None,peek,a,revoke,"INVITATION_NOT_PENDING")
    state("EXPIRED",False)
    print("PASS: R612_INVITE_RACE expired_peek_revoke")

    # The public pre-login contract is unchanged, even after lock wait.
    a,g,accept,revoke,rotate,peek,state = case(offset+8,expired=True)
    race("revoke_expired_anon_peek",a,revoke,None,peek,
         second_field="status",second_value="REVOKED")
    state("REVOKED",False)
    print("PASS: R612_INVITE_RACE revoke_expired_anon_peek")


TARGET = "'public.peek_environment_invitation(uuid,text)'::regprocedure"
HISTORICAL_SHA = "6ab0c6da3ee5e1f8c179a8254c90efbb3beef5ed7d5c7393328215519cbdffc3"
ORIGINAL_EXPIRY = """    IF v_inv.status = 'PENDING' AND v_inv.expires_at < now() THEN
        UPDATE public.invitations SET status = 'EXPIRED' WHERE id = p_invitation_id;
        v_status := 'EXPIRED';
    ELSE
        v_status := v_inv.status::TEXT;
    END IF;"""
CANDIDATE_EXPIRY = """    IF v_inv.status = 'PENDING' AND v_inv.expires_at < now() THEN
        -- Only a valid token for an expired pending invitation reaches this
        -- locking read. Revalidate the identity on the current row version.
        SELECT * INTO v_inv
        FROM public.invitations
        WHERE id = p_invitation_id
          AND invite_kind = 'ENVIRONMENT_MEMBERSHIP'
          AND token_hash = v_hash
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'INVITATION_NOT_FOUND';
        END IF;

        IF v_inv.status = 'PENDING' AND v_inv.expires_at < now() THEN
            UPDATE public.invitations
            SET status = 'EXPIRED'
            WHERE id = p_invitation_id
              AND status = 'PENDING'
              AND token_hash = v_hash
            RETURNING * INTO v_inv;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'INVITATION_NOT_FOUND';
            END IF;
        END IF;
    END IF;
    v_status := v_inv.status::TEXT;"""


def definition_hash():
    return scalar(f"SELECT encode(sha256(convert_to(pg_get_functiondef({TARGET}),'UTF8')),'hex')")


def catalog_hash():
    return scalar(f"SELECT encode(sha256(convert_to(to_jsonb(p)::text,'UTF8')),'hex') FROM pg_proc p WHERE p.oid={TARGET}")


def metadata():
    return scalar(f"SELECT (to_jsonb(p)-'prosrc')::text FROM pg_proc p WHERE p.oid={TARGET}")


def main():
    assert scalar("SELECT count(*)::text||'|'||max(version) FROM supabase_migrations.schema_migrations") == "83|20261213005021"
    assert scalar("SELECT count(*) FROM public.congregations WHERE code LIKE 'R612-INV-%'") == "0"
    assert scalar("SELECT (to_regnamespace('sct_session_private') IS NULL)::text") == "true"
    assert definition_hash() == HISTORICAL_SHA, "R612 historical peek definition drift"
    original = scalar(f"SELECT pg_get_functiondef({TARGET})")
    assert original.count(ORIGINAL_EXPIRY) == 1, "R612 historical expiry source drift"
    before_catalog, before_meta = catalog_hash(), metadata()

    suite(historical=True)
    assert catalog_hash() == before_catalog
    candidate = original.replace(ORIGINAL_EXPIRY, CANDIDATE_EXPIRY, 1)
    try:
        scalar(candidate)
        assert definition_hash() != HISTORICAL_SHA
        assert metadata() == before_meta, "R612 candidate owner/ACL/signature/config drift"
        print("R612_INVITE_CANDIDATE metadata_unchanged=true source_only=true")
        suite(offset=100)
        print("PASS: R612 invitation candidate eight real concurrency gates")
    finally:
        scalar(original)
        assert definition_hash() == HISTORICAL_SHA and catalog_hash() == before_catalog
        assert scalar("SELECT count(*)::text||'|'||max(version) FROM supabase_migrations.schema_migrations") == "83|20261213005021"
        print("PASS: R612 invitation candidate exact rollback historical definition and catalog")


if __name__ == "__main__":
    main()
