"""R1.3: deterministic READ COMMITTED revocation races on local PostgreSQL.

No remote endpoint, no timing-only race and no production schema change.
An already-authorized RPC can commit atomically; a subsequent authorization
check must observe a committed revocation. Test rollback as well as commit.
"""
import json
import threading
from pathlib import Path

from fase_e1b31_financial_rpcs_concurrency_test import DSN, sql
from fase_e1b2_multisession_concurrency_test import (
    PsqlSession, run_async_command, wait_app_locked,
    commit_s1_and_verify, assert_s2_financial_rejection_no_deadlock,
)

PREFIX = "e2130000-0000-4000-8000-"
ADMIN, HELPER, CONG, EVENT, DAY, _, BUS, ASSIGNMENT, TARGET, STOP = [
    PREFIX + f"{n:012}" for n in range(1, 11)]
LOCK_KEY = 213013


def auth(user):
    return (f"SET LOCAL ROLE authenticated; "
            f"SET LOCAL request.jwt.claim.sub='{user}'; "
            f"SET LOCAL request.jwt.claims='{{\"sub\":\"{user}\",\"role\":\"authenticated\"}}'; "
            "SET LOCAL statement_timeout='20s';")


def execute(user, expression, field="success"):
    return sql(f"{auth(user)} SELECT ({expression})->>'{field}'")


def begin(session, user=None):
    assert session.exec_sync("BEGIN;").strip() == "BEGIN"
    if user:
        out = session.exec_sync(auth(user))
        assert "ERROR" not in out, out
    else:
        assert session.exec_sync("SET LOCAL statement_timeout='20s';").strip() == "SET"


def assert_success(session, expression):
    result = session.exec_sync(f"SELECT ({expression})->>'success';")
    assert result.strip() == "true", result


def assert_denied(expression, label):
    result = {}
    run_async_command(DSN, "r13_denied", f"{auth(HELPER)} SELECT {expression};", result)
    assert_s2_financial_rejection_no_deadlock(result, "PERMISSION_DENIED", label, "RPC denied")


def worker(expression, name):
    result = {}
    thread = threading.Thread(target=run_async_command, args=(
        DSN, name, f"{auth(HELPER)} SELECT ({expression})->>'success';", result))
    thread.start()
    return thread, result


def finish_worker(thread, result, label):
    thread.join(25)
    assert not thread.is_alive() and "returncode" in result, label
    assert_s2_financial_rejection_no_deadlock(
        result, "PERMISSION_DENIED", label, "RPC denied after committed revocation")


def grant(enabled):
    return ("public.set_access_assignment_permission("
            f"'{ASSIGNMENT}','allocate_passengers',{str(enabled).lower()})")


def revoke(assignment):
    return f"public.revoke_event_access('{assignment}')"


def snapshot(passage):
    # Compare actual committed rows, not merely aggregate totals. Include
    # finance, allocation history, check-ins and audit entries for this event.
    return json.loads(sql(f"""
      SELECT jsonb_build_object(
        'passage', (SELECT to_jsonb(p) FROM public.passages p WHERE id='{passage}'),
        'payments', (SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY p.id),'[]'::jsonb)
          FROM public.payments p WHERE passage_id='{passage}'),
        'payment_allocations', (SELECT coalesce(jsonb_agg(to_jsonb(pa) ORDER BY pa.id),'[]'::jsonb)
          FROM public.payment_allocations pa JOIN public.payments p ON p.id=pa.payment_id
          WHERE p.passage_id='{passage}'),
        'allocations', (SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.id),'[]'::jsonb)
          FROM public.passenger_allocations a JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
          JOIN public.passage_passengers pp ON pp.event_passenger_id=pd.event_passenger_id
          WHERE pp.passage_id='{passage}'),
        'checks', (SELECT coalesce(jsonb_agg(to_jsonb(c) ORDER BY c.id),'[]'::jsonb)
          FROM public.check_ins c JOIN public.passenger_allocations a ON a.id=c.passenger_allocation_id
          JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
          JOIN public.passage_passengers pp ON pp.event_passenger_id=pd.event_passenger_id
          WHERE pp.passage_id='{passage}'),
        'audit', (SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.id),'[]'::jsonb)
          FROM public.audit_logs a WHERE a.event_id='{EVENT}'
          AND a.action IN ('UPDATE_ALLOCATION_STOP','RELOCATE_PASSENGER',
            'RECORD_PAYMENT','RECONCILE_PAYMENT_ALLOCATIONS','VOID_PAYMENT',
            'PERFORM_CHECKIN','MARK_CHECKIN_ABSENT','REVERT_CHECKIN')))
    """))


def main():
    fixture = Path(__file__).with_name("e203_fixture.inc").read_text(encoding="utf-8")
    sql(fixture.replace("e2030000", "e2130000").replace("admin203@", "admin213@").replace("helper203@", "helper213@"))
    sql(f"""INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
        VALUES ('{TARGET}','{EVENT}','R1.3 target','BUS',40,40,'ACTIVE');
        INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence)
        VALUES ('{STOP}','{BUS}','R1.3 stop',1);""")
    assert execute(ADMIN, grant(True)) == "true"
    people = [
        {"id":"guardian","name":"R13 Guardian","category":"ADULT",
         "day_ids":[DAY],"allocations":[{"event_day_id":DAY,"amount_cents":10000}]},
        {"name":"R13 Child","category":"COLO","birth_date":"2026-01-01",
         "document_type":"CPF","document_number":"213001",
         "responsible_passenger_id":"guardian","day_ids":[DAY]},
    ]
    passage = execute(ADMIN, f"public.create_passage_group('{EVENT}','R13 family',10000,'PIX','{json.dumps(people)}')", "passage_id")
    def passenger(name):
        return sql(f"SELECT id FROM public.event_passengers WHERE event_id='{EVENT}' AND full_name_snapshot='{name}'")
    ids = [execute(ADMIN, f"public.allocate_passenger_for_day('{passenger(name)}','{DAY}','{BUS}','{STOP}')","allocation_id")
           for name in ("R13 Guardian","R13 Child")]
    guardian = ids[0]
    def stop(value):
        arg = "NULL" if value is None else f"'{value}'"
        return f"public.update_allocation_stop('{guardian}',{arg})"
    group = "ARRAY[" + ",".join(f"'{i}'::uuid" for i in ids) + "]"
    move = f"public.relocate_travel_group({group},'{TARGET}',NULL)"

    # C1: RPC was authorized and finished, but its transaction is still open.
    # A committed revoke does not retroactively undo that work.
    before = snapshot(passage)
    running = PsqlSession(DSN, "r13_running")
    try:
        begin(running, HELPER)
        assert_success(running, stop(None))
        assert snapshot(passage) == before, "uncommitted write became visible"
        assert execute(ADMIN, grant(False)) == "true"
        assert sql(f"{auth(HELPER)} SELECT public.has_event_permission('{EVENT}','allocate_passengers')") == "f"
        commit_s1_and_verify(running, "R1.3 C1 already authorized operation")
    finally:
        running.close()
    after = snapshot(passage)
    assert after["payments"] == before["payments"]
    assert after["payment_allocations"] == before["payment_allocations"]
    assert len(after["allocations"]) == len(before["allocations"])
    assert next(a for a in after["allocations"] if a["id"]==guardian)["stop_id"] is None
    assert len(after["audit"]) == len(before["audit"])+1
    assert_denied(stop(STOP), "R1.3 C1 new RPC")
    assert snapshot(passage) == after

    # C2: an uncommitted revocation is rolled back, leaving the old grant intact.
    assert execute(ADMIN, grant(True)) == "true"
    revoker = PsqlSession(DSN, "r13_rollback")
    try:
        begin(revoker, ADMIN)
        assert_success(revoker, grant(False))
        assert sql(f"{auth(HELPER)} SELECT public.has_event_permission('{EVENT}','allocate_passengers')") == "t"
        assert revoker.exec_sync("ROLLBACK;").strip() == "ROLLBACK"
    finally:
        revoker.close()
    assert execute(HELPER, stop(STOP)) == "true"

    # C3: worker starts before revoke, but waits on the passage before its
    # authorization check. A third session commits the revoke before release.
    def revoke_while_waiting(expression, change, label, *, change_user=ADMIN):
        baseline = snapshot(passage)
        blocker = PsqlSession(DSN, "r13_root")
        thread = None
        try:
            begin(blocker)
            assert blocker.exec_sync(f"SELECT id FROM public.passages WHERE id='{passage}' FOR UPDATE;").strip() == passage
            thread, result = worker(expression, "r13_waiting")
            assert wait_app_locked(DSN, "r13_waiting"), label + ": no real lock wait"
            assert execute(change_user, change) == "true"
            commit_s1_and_verify(blocker, label)
        finally:
            blocker.close()
            if thread is not None:
                thread.join(25)
        finish_worker(thread, result, label)
        assert snapshot(passage) == baseline, label + ": rejected RPC left partial writes"
        assert_denied(expression, label + " retry")
        assert snapshot(passage) == baseline

    revoke_while_waiting(move, grant(False), "R1.3 C3 group waiting before authorization")
    assert execute(ADMIN, grant(True)) == "true"

    # C4: pause after the first group member's relocation audit INSERT, i.e.
    # after actual allocation changes. Revoke before the second member's
    # authorization. The entire RPC, including the first member, must roll back.
    # The trigger is test-only, scoped to fixture IDs, removed in finally.
    sql(f"""
      CREATE SCHEMA r13_test;
      CREATE FUNCTION r13_test.pause_first_move() RETURNS trigger
      LANGUAGE plpgsql SET search_path='' AS $$
      BEGIN
        PERFORM pg_catalog.pg_advisory_xact_lock({LOCK_KEY});
        RETURN NEW;
      END; $$;
      CREATE TRIGGER r13_pause_first_move AFTER INSERT ON public.audit_logs
      FOR EACH ROW WHEN (NEW.event_id='{EVENT}' AND NEW.actor_user_id='{HELPER}'
        AND NEW.action='RELOCATE_PASSENGER')
      EXECUTE FUNCTION r13_test.pause_first_move();
    """)
    blocker = PsqlSession(DSN, "r13_midgroup")
    thread = None
    baseline = snapshot(passage)
    try:
        begin(blocker)
        blocker.exec_sync(f"SELECT pg_advisory_xact_lock({LOCK_KEY});")
        thread, result = worker(move, "r13_midmove")
        assert wait_app_locked(DSN, "r13_midmove"), "C4: worker did not reach advisory barrier"
        assert sql(f"SELECT count(*) FROM pg_stat_activity WHERE application_name='r13_midmove' AND wait_event='advisory'") == "1"
        assert snapshot(passage) == baseline, "C4: partial relocation visible"
        assert execute(ADMIN, grant(False)) == "true"
        commit_s1_and_verify(blocker, "R1.3 C4 mid-group revocation")
    finally:
        blocker.close()
        if thread is not None:
            thread.join(25)
        sql("DROP TRIGGER r13_pause_first_move ON public.audit_logs; DROP SCHEMA r13_test CASCADE;")
    finish_worker(thread, result, "R1.3 C4 mid-group revocation")
    assert snapshot(passage) == baseline, "C4: allocation history or audit survived rollback"
    assert_denied(move, "R1.3 C4 retry")
    assert snapshot(passage) == baseline

    # C5: coordinator loses financial authority while record_payment waits.
    coord = execute(ADMIN, f"public.assign_event_access('{CONG}','{HELPER}','COORDINATOR','SPECIFIC_EVENT',ARRAY['{EVENT}'::uuid])","assignment_id")
    payment = f"public.record_payment('{passage}',500,'PIX','R13 denied',NULL,NULL,NULL,false,NULL)"
    revoke_while_waiting(payment, revoke(coord), "R1.3 C5 financial revocation")
    assert execute(ADMIN, grant(True)) == "true"

    # C6: captain loses check-out authority while reversal waits on the same
    # passage. Existing attendance and audit must survive unchanged.
    assert execute(ADMIN, f"public.set_checkin_outcome('{guardian}','RETURN','ATTENDED',true)") == "true"
    captain = execute(ADMIN, f"public.assign_event_access('{CONG}','{HELPER}','BUS_CAPTAIN','SPECIFIC_EVENT',ARRAY['{EVENT}'::uuid],'{{}}'::jsonb,ARRAY['{BUS}'::uuid])","assignment_id")
    undo = f"public.revert_checkin('{guardian}','RETURN')"
    revoke_while_waiting(undo, revoke(captain), "R1.3 C6 check-out revocation")

    # C7: an active, previously authorized member is deactivated while the
    # operation waits. The committed membership change must override grants.
    baseline = snapshot(passage)
    blocker = PsqlSession(DSN, "r13_member_root")
    thread = None
    try:
        begin(blocker)
        assert blocker.exec_sync(f"SELECT id FROM public.passages WHERE id='{passage}' FOR UPDATE;").strip() == passage
        thread, result = worker(stop(None), "r13_member_wait")
        assert wait_app_locked(DSN, "r13_member_wait")
        sql(f"UPDATE public.congregation_members SET status='INACTIVE' WHERE congregation_id='{CONG}' AND user_id='{HELPER}'")
        commit_s1_and_verify(blocker, "R1.3 C7 membership deactivation")
    finally:
        blocker.close()
        if thread is not None:
            thread.join(25)
    finish_worker(thread, result, "R1.3 C7 membership deactivation")
    assert_denied(stop(None), "R1.3 C7 retry")
    assert snapshot(passage) == baseline
    print("PASS: R1.3 7 concurrent revocation scenarios, commit/rollback ordering, atomicity and no partial writes")


if __name__ == "__main__":
    main()
