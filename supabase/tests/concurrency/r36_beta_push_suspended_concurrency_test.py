"""Beta in-app-only: real concurrent PG emissions with Push suspended."""
import threading
from fase_e1b31_financial_rpcs_concurrency_test import DSN, sql
from fase_e1b2_multisession_concurrency_test import (
    PsqlSession, run_async_command, wait_app_locked, commit_s1_and_verify, run_sql,
)

P = "e3761000-0000-4000-8000-"
A, B, CONG, SA, SB = [P + f"{i:012}" for i in (1, 2, 3, 4, 5)]
C, CONG2, SC = [P + f"{i:012}" for i in (6, 7, 8)]

FIXTURE = f"""
INSERT INTO auth.users(id,email) VALUES
 ('{A}','beta-conc-a@example.test'),('{B}','beta-conc-b@example.test'),
 ('{C}','beta-conc-c@example.test');
INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users
 WHERE id IN ('{A}','{B}','{C}') ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES
 ('{CONG}','Beta Conc','Salvador','BA'),
 ('{CONG2}','Beta Conc B','Feira','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('{CONG}','{A}','ADMIN','ACTIVE'),('{CONG}','{B}','MEMBER','ACTIVE'),
 ('{CONG2}','{C}','ADMIN','ACTIVE');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES
 ('{SA}','{A}',now(),now()),('{SB}','{B}',now(),now()), ('{SC}','{C}',now(),now());
"""

def emit(cong, recipient, key):
    return (f"SELECT sct_notification_private.emit('{cong}',NULL,'ACCESS_CHANGED',"
            f"'ACCESS','{{}}','{key}','{recipient}');")

def outbox(key):
    return sql(f"SELECT count(*) FROM sct_push_private.outbox r "
               f"JOIN public.notifications n ON n.id=r.notification_id "
               f"WHERE n.occurrence_key='{key}'")

def jobs(key):
    return sql(f"SELECT count(*) FROM sct_push_private.jobs j "
               f"JOIN public.notifications n ON n.id=j.notification_id "
               f"WHERE n.occurrence_key='{key}'")

def auth_sql(user, session):
    return (
        f"SET LOCAL ROLE authenticated; "
        f"SET LOCAL request.jwt.claim.sub='{user}'; "
        f"SET LOCAL request.jwt.claims="
        f"'{{\"sub\":\"{user}\",\"role\":\"authenticated\",\"session_id\":\"{session}\"}}';"
    )

def main():
    assert sql("SELECT (NOT push_enqueue_enabled AND NOT device_register_enabled)::int "
               "FROM sct_push_private.beta_policy WHERE singleton") == "1", "Beta fail-closed required"
    assert sql("SELECT circuit_open::int FROM sct_push_private.worker_control WHERE singleton") == "1"
    sql(FIXTURE)

    # P1-A: Concurrent same occurrence + same recipient: exactly one in-app row, zero Push.
    key = "beta:conc:same"
    first = PsqlSession(DSN, "beta_conc_first")
    result = {}
    worker = threading.Thread(
        target=run_async_command,
        args=(DSN, "beta_conc_second", "SET LOCAL statement_timeout='20s'; " + emit(CONG, A, key), result),
    )
    try:
        assert first.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
        assert "ERROR" not in first.exec_sync(emit(CONG, A, key))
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

    # Distinct occurrences: both sessions open concurrently; no artificial lock
    # required when keys do not contend. Deterministic barrier = both BEGIN open
    # with local uncommitted visibility before either commits.
    key_a, key_b = "beta:conc:a", "beta:conc:b"
    sess_a = PsqlSession(DSN, "beta_conc_ra")
    sess_b = PsqlSession(DSN, "beta_conc_rb")
    try:
        assert sess_a.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
        assert sess_b.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
        assert "ERROR" not in sess_a.exec_sync(emit(CONG, A, key_a))
        assert "ERROR" not in sess_b.exec_sync(emit(CONG, B, key_b))
        assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key IN ('{key_a}','{key_b}')") == "0"
        assert sess_a.exec_sync(
            f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_a}';"
        ).strip().endswith("1")
        assert sess_b.exec_sync(
            f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_b}';"
        ).strip().endswith("1")
        assert sess_a.exec_sync("COMMIT;").strip() == "COMMIT"
        assert sess_b.exec_sync("COMMIT;").strip() == "COMMIT"
    finally:
        sess_a.close()
        sess_b.close()
    assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key IN ('{key_a}','{key_b}')") == "2"
    assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_a}' AND recipient_user_id='{A}' AND congregation_id='{CONG}'") == "1"
    assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_b}' AND recipient_user_id='{B}' AND congregation_id='{CONG}'") == "1"
    assert outbox(key_a) == "0" and outbox(key_b) == "0"
    assert jobs(key_a) == "0" and jobs(key_b) == "0"
    print("PASS: Beta concurrent distinct occurrences, exact recipient rows, outbox0 jobs0")

    # P1-B: Rollback under real same-occurrence contention; B recovers and commits.
    key_r = "beta:conc:rollback-contend"
    holder = PsqlSession(DSN, "beta_conc_hold")
    result = {}
    waiter = threading.Thread(
        target=run_async_command,
        args=(DSN, "beta_conc_waiter",
              "SET LOCAL statement_timeout='20s'; " + emit(CONG, A, key_r), result),
    )
    try:
        assert holder.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
        assert "ERROR" not in holder.exec_sync(emit(CONG, A, key_r))
        assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_r}'") == "0"
        waiter.start()
        assert wait_app_locked(DSN, "beta_conc_waiter"), "no real contention before rollback recovery"
        assert holder.exec_sync("ROLLBACK;").strip() == "ROLLBACK"
    finally:
        holder.close()
        if waiter.ident is not None:
            waiter.join(25)
    assert not waiter.is_alive() and result.get("returncode") == 0, result
    assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_r}'") == "1"
    assert outbox(key_r) == "0" and jobs(key_r) == "0"
    print("PASS: Beta concurrent-session rollback leaves zero residue; waiter commits one row")

    # Isolation: B cannot see A's in-app row (recipient).
    seen = sql(f"BEGIN; {auth_sql(B, SB)} SELECT count(*) FROM public.notifications WHERE occurrence_key='{key_a}'; COMMIT;")
    assert seen.splitlines()[-1].strip() == "0"
    print("PASS: Beta recipient isolation under concurrent fixtures")

    # P1-C complementary: EXACT same occurrence_key across two congregations.
    # Dedup contract is (recipient_user_id, occurrence_key) — distinct recipients
    # in distinct environments each keep one row for the identical key.
    same_key = "beta:conc:cross-env-same-occurrence"
    sql(emit(CONG, A, same_key))
    sql(emit(CONG2, C, same_key))
    assert sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{same_key}'") == "2"
    assert sql(
        f"SELECT count(DISTINCT recipient_user_id) FROM public.notifications "
        f"WHERE occurrence_key='{same_key}'"
    ) == "2"
    assert sql(
        f"SELECT count(DISTINCT congregation_id) FROM public.notifications "
        f"WHERE occurrence_key='{same_key}'"
    ) == "2"
    id_a = sql(
        f"SELECT id::text FROM public.notifications "
        f"WHERE occurrence_key='{same_key}' AND recipient_user_id='{A}' "
        f"AND congregation_id='{CONG}'"
    )
    id_c = sql(
        f"SELECT id::text FROM public.notifications "
        f"WHERE occurrence_key='{same_key}' AND recipient_user_id='{C}' "
        f"AND congregation_id='{CONG2}'"
    )
    assert id_a and id_c and id_a != id_c
    own_a = sql(f"BEGIN; {auth_sql(A, SA)} SELECT count(*) FROM public.notifications WHERE id='{id_a}'; COMMIT;")
    foreign_a = sql(f"BEGIN; {auth_sql(A, SA)} SELECT count(*) FROM public.notifications WHERE id='{id_c}'; COMMIT;")
    own_c = sql(f"BEGIN; {auth_sql(C, SC)} SELECT count(*) FROM public.notifications WHERE id='{id_c}'; COMMIT;")
    foreign_c = sql(f"BEGIN; {auth_sql(C, SC)} SELECT count(*) FROM public.notifications WHERE id='{id_a}'; COMMIT;")
    assert own_a.splitlines()[-1].strip() == "1"
    assert foreign_a.splitlines()[-1].strip() == "0"
    assert own_c.splitlines()[-1].strip() == "1"
    assert foreign_c.splitlines()[-1].strip() == "0"
    # Unauthorized mutation of foreign notification must not alter foreign row.
    foreign_before = sql(f"SELECT to_jsonb(n)::text FROM public.notifications n WHERE id='{id_a}'")
    foreign_mark = sql(
        f"BEGIN; {auth_sql(C, SC)} "
        f"SELECT public.mark_notification_read('{CONG}','{id_a}'); COMMIT;"
    )
    assert foreign_mark.splitlines()[-1].strip() == "f"
    assert sql(f"SELECT (read_at IS NULL)::int FROM public.notifications WHERE id='{id_a}'") == "1"
    # Raw UPDATE of foreign row denied by RLS/grants (SELECT-only on notifications).
    raw = run_sql(
        DSN,
        f"BEGIN; {auth_sql(C, SC)} "
        f"UPDATE public.notifications SET read_at=now() WHERE id='{id_a}'; COMMIT;",
    )
    assert raw.returncode != 0
    err = (raw.stderr or raw.stdout or "").lower()
    assert "permission denied for table notifications" in err or "42501" in err, raw
    assert sql(f"SELECT (read_at IS NULL)::int FROM public.notifications WHERE id='{id_a}'") == "1"
    assert sql(f"SELECT (read_at IS NULL)::int FROM public.notifications WHERE id='{id_c}'") == "1"
    assert sql(f"SELECT to_jsonb(n)::text FROM public.notifications n WHERE id='{id_a}'") == foreign_before
    # Positive control: authorized recipient marks own notification.
    own_mark = sql(
        f"BEGIN; {auth_sql(A, SA)} "
        f"SELECT public.mark_notification_read('{CONG}','{id_a}'); COMMIT;"
    )
    assert own_mark.splitlines()[-1].strip() == "t"
    assert sql(f"SELECT (read_at IS NOT NULL)::int FROM public.notifications WHERE id='{id_a}'") == "1"
    assert sql(f"SELECT (read_at IS NULL)::int FROM public.notifications WHERE id='{id_c}'") == "1"
    assert outbox(same_key) == "0" and jobs(same_key) == "0"
    print("PASS: Beta same occurrence_key across congregations, foreign mutation denied, authorized mark-read")

if __name__ == "__main__":
    main()
