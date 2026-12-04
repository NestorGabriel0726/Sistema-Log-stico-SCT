"""Real RPC contention on the disposable, migrated Actions database."""
import json
import threading
from pathlib import Path

from fase_e1b2_multisession_concurrency_test import (
    PsqlSession, assert_s1_step_ok, assert_s2_financial_rejection_no_deadlock,
    commit_s1_and_verify, query_scalar, run_async_command, wait_app_locked,
)

DSN = "postgresql://postgres:postgres@127.0.0.1:54322/postgres"
ADMIN = "e1b31100-0000-4000-8000-000000000001"
PASSAGE = "e1b31600-0000-4000-8000-000000000001"
DAY = "e1b31800-0000-4000-8000-000000000001"
VEHICLE = "e1b31400-0000-4000-8000-000000000001"
AUTH = f"""SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub = '{ADMIN}';
SET LOCAL request.jwt.claims = '{{"sub":"{ADMIN}","role":"authenticated","email":"e1b31-admin@example.test"}}';
SET LOCAL statement_timeout = '20s';"""


def sql(statement):
    return query_scalar(DSN, statement)


def allocation(amount):
    return f"""'[{{"passenger_day_id":"{DAY}","amount_cents":{amount}}}]'::jsonb"""


def record(label, amount):
    return f"""public.record_payment('{PASSAGE}', {amount}, 'PIX', '{label}',
        NULL, NULL, 'Pagador', true, {allocation(amount)})"""


def reconcile(payment, amount):
    return f"public.reconcile_payment_allocations('{payment}', {allocation(amount)})"


def void(payment):
    return f"public.void_payment('{payment}', 'Estorno de teste')"


def payment_id(label):
    return sql(f"SELECT id FROM public.payments WHERE passage_id='{PASSAGE}' AND notes='{label}'")


def race(label, first, second, expected_error=None, *, auth=AUTH, sqlstate="P0001"):
    session = PsqlSession(DSN, "rpc_first")
    result = {}
    worker = threading.Thread(target=run_async_command, args=(
        DSN, "rpc_second", f"{auth} SELECT ({second})->>'success';", result))
    try:
        assert_s1_step_ok(session.exec_sync(f"BEGIN; {auth}"), "BEGIN", label)
        assert session.exec_sync(f"SELECT ({first})->>'success';") == "true", label
        worker.start()
        assert wait_app_locked(DSN, "rpc_second"), f"{label}: no concurrent lock wait"
        commit_s1_and_verify(session, label)
    finally:
        session.close()
        if worker.ident is not None:
            worker.join(25)
    assert not worker.is_alive() and "returncode" in result, label
    if expected_error and sqlstate != "P0001":
        assert result["returncode"] != 0, label
        assert f"{sqlstate}: {expected_error}" in result["stderr"], result
    elif expected_error:
        assert_s2_financial_rejection_no_deadlock(result, expected_error, label, "RPC rejected")
    else:
        assert result["returncode"] == 0 and result["stdout"].strip() == "true", result


def state(revenue, coverage, history, audits, receipt=None, occupied=False):
    # Exact persisted payment and allocation history, including VOIDED rows.
    rows = sql(f"""SELECT json_agg(json_build_array(p.notes, p.status, p.amount_cents,
        a.amount_cents, a.passenger_day_id='{DAY}', p.allocations_known,
        (p.voided_at IS NOT NULL)=(p.status='VOIDED')) ORDER BY p.notes)
        FROM public.payments p LEFT JOIN public.payment_allocations a ON a.payment_id=p.id
        WHERE p.passage_id='{PASSAGE}'""")
    assert json.loads(rows) == [list(row) + [True, True, True] for row in history], rows
    totals = sql(f"""SELECT json_build_array(s.total_paid_cents,
        (SELECT coalesce(sum(a.amount_cents),0) FROM public.payment_allocations a
         JOIN public.payments p ON p.id=a.payment_id WHERE p.status='ACTIVE'
         AND a.passenger_day_id='{DAY}'),
        (SELECT count(*) FROM public.passenger_allocations WHERE passenger_day_id='{DAY}'
         AND status='ACTIVE'), s.daily_fare_cents)
        FROM public.passage_financial_summary s WHERE passage_id='{PASSAGE}'""")
    assert json.loads(totals) == [revenue, coverage, int(occupied), 10000], totals
    assert not occupied or coverage >= 10000
    log = sql(f"""SELECT json_build_array(count(*) FILTER (WHERE action='RECORD_PAYMENT'),
        count(*) FILTER (WHERE action='RECONCILE_PAYMENT_ALLOCATIONS'),
        count(*) FILTER (WHERE action='VOID_PAYMENT')) FROM public.audit_logs
        WHERE entity_id IN (SELECT id FROM public.payments WHERE passage_id='{PASSAGE}')""")
    assert json.loads(log) == audits, log
    if receipt:
        assert receipt == receipt_snapshot(), "receipt changed or disappeared"


def receipt_snapshot():
    return sql("SELECT to_jsonb(r) FROM public.payment_receipts r "
               "WHERE storage_path='receipts/e1b31/multisession.pdf'")


def main():
    fixture = Path(__file__).resolve().parents[1] / "fase_e1b31_financial_allocations_rpcs_test.sql"
    source = fixture.read_text(encoding="utf-8")
    # Only the transaction-scoped ID table and fixture DO block from pgTAP.
    start = source.index("CREATE TEMP TABLE _e1b31_ids")
    end = source.index("END;\n$$;", source.index("DO $$", start)) + len("END;\n$$;")
    sql("BEGIN;\n" + source[start:end] + "\nCOMMIT;")
    limit = "PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE"
    race("record / record", record("A", 6000), record("excess", 6000), limit)
    a = payment_id("A")
    active_a = ("A", "ACTIVE", 6000, 6000)
    state(6000, 6000, [active_a], [1, 0, 0])
    sql(f"""INSERT INTO public.payment_receipts
        (id,payment_id,storage_path,file_name,mime_type,uploaded_by)
        VALUES (gen_random_uuid(),'{a}','receipts/e1b31/multisession.pdf',
        'multisession.pdf','application/pdf','{ADMIN}')""")
    receipt = receipt_snapshot()
    assert receipt

    race("record / reconcile", record("B", 4000), reconcile(a, 7000), limit)
    b = payment_id("B")
    active_b = ("B", "ACTIVE", 4000, 4000)
    state(10000, 10000, [active_a, active_b], [2, 0, 0], receipt)
    race("reconcile / reconcile", reconcile(a, 3000), reconcile(a, 5000))
    active_a = ("A", "ACTIVE", 6000, 5000)
    state(10000, 9000, [active_a, active_b], [2, 2, 0], receipt)
    race("void / reconcile", void(b), reconcile(b, 3500), "VOIDED_PAYMENT_CANNOT_RECEIVE_ALLOCATIONS")
    void_b = ("B", "VOIDED", 4000, 4000)
    state(6000, 5000, [active_a, void_b], [2, 2, 1], receipt)
    race("void / void", void(a), void(a), "PAYMENT_ALREADY_VOIDED")
    history = [("A", "VOIDED", 6000, 5000), void_b]
    state(0, 0, history, [2, 2, 2], receipt)

    c = sql(f"{AUTH} SELECT ({record('C', 10000)})->>'payment_id'")
    race("void / record", void(c), record("D", 10000))
    history += [("C", "VOIDED", 10000, 10000), ("D", "ACTIVE", 10000, 10000)]
    state(10000, 10000, history, [4, 2, 3], receipt)
    sql(f"""INSERT INTO public.passenger_allocations
        (id,passenger_day_id,vehicle_id,position,status,assigned_by)
        VALUES(gen_random_uuid(),'{DAY}','{VEHICLE}',1,'ACTIVE','{ADMIN}')""")
    d = payment_id("D")
    race("active seat / void", reconcile(d, 10000), void(d),
         "ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE")
    state(10000, 10000, history, [4, 3, 3], receipt, occupied=True)
    print("7 RPC concurrency scenarios passed")


if __name__ == "__main__":
    main()
