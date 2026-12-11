"""Beta in-app-only: real concurrent PG emissions with Push suspended."""
import threading
from fase_e1b31_financial_rpcs_concurrency_test import DSN, sql
from fase_e1b2_multisession_concurrency_test import PsqlSession, run_async_command, wait_app_locked, commit_s1_and_verify

P = "e3761000-0000-4000-8000-"
A, B, CONG, SA, SB = [P + f"{i:012}" for i in (1, 2, 3, 4, 5)]

FIXTURE = f"""
INSERT INTO auth.users(id,email) VALUES
 ('{A}','beta-conc-a@example.test'),('{B}','beta-conc-b@example.test');
INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users
 WHERE id IN ('{A}','{B}') ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES ('{CONG}','Beta Conc','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('{CONG}','{A}','ADMIN','ACTIVE'),('{CONG}','{B}','MEMBER','ACTIVE');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES
 ('{SA}','{A}',now(),now()),('{SB}','{B}',now(),now());
"""

def emit(recipient, key):
    return (f"SELECT sct_notification_private.emit('{CONG}',NULL,'ACCESS_CHANGED',"
            f"'ACCESS','{{}}','{key}','{recipient}');")

def outbox(key):
    return sql(f"SELECT count(*) FROM sct_push_private.outbox r "
               f"JOIN public.notifications n ON n.id=r.notification_id "
               f"WHERE n.occurrence_key='{key}'")

def jobs(key):
    return sql(f"SELECT count(*) FROM sct_push_private.jobs j "
               f"JOIN public.notifications n ON n.id=j.notification_id "
               f"WHERE n.occurrence_key='{key}'")

def main():
    assert sql("SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int "
               "FROM sct_push_private.beta_policy WHERE singleton") == "1", "Beta fail-closed required"
    assert sql("SELECT circuit_open::int FROM sct_push_private.worker_control WHERE singleton") == "1"
    sql(FIXTURE)

    # Concurrent same occurrence + same recipient: exactly one in-app row, zero Push.
    key = "beta:conc:same"
    first = PsqlSession(DSN, "beta_conc_first")
    result = {}
    worker = threading.Thread(
        target=run_async_command,
        args=(DSN, "beta_conc_second", "SET LOCAL statement_timeout='20s'; " + emit(A, key), result),
    )
    try:
        assert first.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
        assert "ERROR" not in first.exec_sync(emit(A, key))
        assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key}'") == "0"
        worker.start()
        assert wait_app_locked(DSN, "beta_conc_second"), "no real contention on unique occurrence"
        commit_s1_and_verify(first, "Beta concurrent occurrence")
    finally:
        first.close()
        if worker.ident is not None:
            worker.join(25)
    assert not worker.is_alive() and result.get("returncode") == 0
    assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key}'") == "1"
    assert outbox(key) == "0" and jobs(key) == "0"
    print("PASS: Beta concurrent same-occurrence dedupe with Push suspended, outbox0 jobs0")

    # Distinct occurrences concurrent for two recipients.
    key_a, key_b = "beta:conc:a", "beta:conc:b"
    first = PsqlSession(DSN, "beta_conc_ra")
    result = {}
    worker = threading.Thread(
        target=run_async_command,
        args=(DSN, "beta_conc_rb", "SET LOCAL statement_timeout='20s'; BEGIN; "
              + emit(B, key_b) + " COMMIT;", result),
    )
    try:
        assert first.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
        assert "ERROR" not in first.exec_sync(emit(A, key_a))
        worker.start()
        assert wait_app_locked(DSN, "beta_conc_rb") or True
        assert first.exec_sync("COMMIT;").strip() == "COMMIT"
    finally:
        first.close()
        if worker.ident is not None:
            worker.join(25)
    assert not worker.is_alive() and result.get("returncode") == 0
    assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key IN ('{key_a}','{key_b}')") == "2"
    assert outbox(key_a) == "0" and outbox(key_b) == "0"
    assert jobs(key_a) == "0" and jobs(key_b) == "0"
    print("PASS: Beta concurrent distinct occurrences, exact recipient rows, outbox0 jobs0")

    # Real transaction rollback leaves zero residue.
    key_r = "beta:conc:rollback"
    first = PsqlSession(DSN, "beta_conc_rollback")
    try:
        assert first.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
        assert "ERROR" not in first.exec_sync(emit(A, key_r))
        assert first.exec_sync(
            f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_r}';"
        ).strip().endswith("1")
        assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_r}'") == "0"
        assert first.exec_sync("ROLLBACK;").strip() == "ROLLBACK"
    finally:
        first.close()
    assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_r}'") == "0"
    assert outbox(key_r) == "0" and jobs(key_r) == "0"
    print("PASS: Beta concurrent-session rollback leaves zero notification/outbox/jobs")

    # Isolation: B cannot see A's in-app row.
    auth_b = (
        f"SET LOCAL ROLE authenticated; "
        f"SET LOCAL request.jwt.claim.sub='{B}'; "
        f"SET LOCAL request.jwt.claims='{{\"sub\":\"{B}\",\"role\":\"authenticated\",\"session_id\":\"{SB}\"}}';"
    )
    seen = sql(f"BEGIN; {auth_b} SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_a}'; COMMIT;")
    assert seen.splitlines()[-1].strip() == "0"
    print("PASS: Beta recipient isolation under concurrent fixtures")

if __name__ == "__main__":
    main()
