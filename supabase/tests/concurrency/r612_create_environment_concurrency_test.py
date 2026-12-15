"""Two real SQL sessions; disposable hosted CI runner, local DB only.

Keep committed synthetic fixtures until the mandatory disposable stack cleanup.
No real accounts, external services or migration mutations.
"""
import json
import threading

from r612_invitation_concurrency_test import DSN, auth, scalar
from fase_e1b2_multisession_concurrency_test import (
    PsqlSession, run_async_command, wait_app_locked,
)

TARGET = "'public.create_sct_environment(text,text,text,text,text)'::regprocedure"
EXPECTED_SHA = "74c42110c1fe5b5ed543c8038b72052740e3569e965704dc410d2befca81f0d4"


def fingerprint():
    return scalar(f"SELECT encode(sha256(convert_to(pg_get_functiondef({TARGET}),'UTF8')),'hex')")


def race(label, user, rollback):
    first_name = f"R612 race {label} first"
    second_name = f"R612 race {label} second"
    scalar(f"INSERT INTO auth.users(id,email) VALUES ('{user}','r612-env-race-{label}@example.test')")
    first = PsqlSession(DSN, "r612_env_first")
    box = {}
    worker = threading.Thread(target=run_async_command, args=(
        DSN, "r612_env_second",
        f"{auth(user)} SELECT (public.create_sct_environment('{second_name}','Salvador','BA',NULL,'BR'))->>'success';",
        box))
    try:
        assert first.exec_sync(f"BEGIN; {auth(user)}").splitlines()[0] == "BEGIN"
        assert first.exec_sync(f"SELECT (public.create_sct_environment('{first_name}','Salvador','BA',NULL,'BR'))->>'success';") == "true"
        worker.start()
        assert wait_app_locked(DSN, "r612_env_second"), f"{label}: lock wait absent"
        command = "ROLLBACK" if rollback else "COMMIT"
        assert first.exec_sync(command + ";") == command
    finally:
        first.close()
        if worker.ident is not None:
            worker.join(10)
            if worker.is_alive():
                proc = box.get("proc")
                if proc is not None:
                    proc.kill()
                worker.join(3)
    assert not worker.is_alive() and "returncode" in box
    if rollback:
        assert box["returncode"] == 0 and box["stdout"].strip() == "true", "second creation after rollback failed"
    else:
        error = str(box.get("stderr", ""))
        assert box["returncode"] != 0 and "P0001: ENVIRONMENT_ALREADY_ASSOCIATED" in error and "40P01" not in error, "unexpected duplicate outcome"
    winner = second_name if rollback else first_name
    loser = first_name if rollback else second_name
    actual = json.loads(scalar(f"""SELECT json_build_array(
      (SELECT count(*) FROM public.congregation_members WHERE user_id='{user}'),
      (SELECT count(*) FROM public.congregation_members m JOIN public.congregations c ON c.id=m.congregation_id
       WHERE m.user_id='{user}' AND m.role='ADMIN' AND m.status='ACTIVE' AND c.name='{winner}'),
      (SELECT count(*) FROM public.audit_logs a JOIN public.congregations c ON c.id=a.entity_id
       WHERE a.actor_user_id='{user}' AND a.action='CREATE_SCT_ENVIRONMENT' AND c.name='{winner}'),
      (SELECT count(*) FROM public.audit_logs WHERE actor_user_id='{user}' AND action='CREATE_SCT_ENVIRONMENT'),
      (SELECT count(*) FROM public.congregations WHERE name='{loser}'))"""))
    assert actual == [1,1,1,1,0], f"{label}: persisted graph mismatch"
    print(f"PASS: R612_CREATE_ENV_RACE {label} lock_wait=true exact_graph=true no_loser=true")


def main():
    assert scalar("SELECT count(*)::text||'|'||max(version) FROM supabase_migrations.schema_migrations") == "83|20261213005021"
    assert scalar("SELECT count(*) FROM public.congregations WHERE name LIKE 'R612 race %'") == "0"
    assert fingerprint() == EXPECTED_SHA
    race("commit", "e6122000-0000-4000-8000-000000000001", False)
    race("rollback", "e6122000-0000-4000-8000-000000000002", True)
    assert fingerprint() == EXPECTED_SHA
    assert scalar("SELECT count(*)::text||'|'||max(version) FROM supabase_migrations.schema_migrations") == "83|20261213005021"
    print("PASS: R612_CREATE_ENV_RACE exact historical definition and migration inventory")


if __name__ == "__main__":
    main()
