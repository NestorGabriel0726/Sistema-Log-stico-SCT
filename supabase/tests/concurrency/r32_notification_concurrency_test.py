"""R3.2 real concurrent recipient/occurrence uniqueness on disposable DB."""
import threading
from pathlib import Path
from fase_e1b31_financial_rpcs_concurrency_test import DSN, sql
from fase_e1b2_multisession_concurrency_test import PsqlSession, run_async_command, wait_app_locked, commit_s1_and_verify

P = "e3210000-0000-4000-8000-"
ADMIN, HELPER, CONG, EVENT = [P + f"{i:012}" for i in range(1,5)]

def emit(key):
    return f"SELECT sct_notification_private.emit('{CONG}','{EVENT}','EVENT_UPDATED','EVENT','{{}}','{key}');"

def count(key):
    return int(sql(f"SELECT count(*) FROM public.notifications WHERE occurrence_key='{key}'"))

def main():
    fixture = Path(__file__).with_name("e203_fixture.inc").read_text()
    sql(fixture.replace("e2030000","e3210000").replace("admin203@","admin321@").replace("helper203@","helper321@"))
    for commit in (True, False):
        key = "r32:concurrent:" + str(commit)
        first = PsqlSession(DSN, "r32_first")
        result = {}
        worker = threading.Thread(target=run_async_command, args=(DSN, "r32_second", "SET LOCAL statement_timeout='20s'; " + emit(key), result))
        try:
            assert first.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
            assert "ERROR" not in first.exec_sync(emit(key))
            assert count(key) == 0, "uncommitted notification visible"
            worker.start()
            assert wait_app_locked(DSN, "r32_second"), "no real contention on unique occurrence"
            if commit:
                commit_s1_and_verify(first, "R3.2 occurrence race")
            else:
                assert first.exec_sync("ROLLBACK;").strip() == "ROLLBACK"
        finally:
            first.close()
            if worker.ident is not None:
                worker.join(25)
        assert not worker.is_alive() and result.get("returncode")==0, "concurrent emission failed"
        assert count(key)==2, "missing or duplicate recipient"
        assert sql(f"SELECT count(DISTINCT recipient_user_id) FROM public.notifications WHERE occurrence_key='{key}'")=="2"
        print("PASS: R3.2 concurrent occurrence, " + ("commit" if commit else "rollback") + ", exact recipient count")
    # Rollback of a real business mutation must rollback its generated rows.
    before = sql(f"SELECT theme FROM public.events WHERE id='{EVENT}'")
    first = PsqlSession(DSN, "r32_business")
    try:
        assert first.exec_sync("BEGIN;").strip()=="BEGIN"
        out = first.exec_sync(f"SET LOCAL request.jwt.claim.sub='{ADMIN}'; UPDATE public.events SET theme='R32 rollback' WHERE id='{EVENT}';")
        assert "ERROR" not in out and "UPDATE 1" in out
        assert first.exec_sync(f"SELECT count(*) FROM public.notifications WHERE event_id='{EVENT}' AND occurrence_key LIKE 'event:%';").strip()=="2"
        assert sql(f"SELECT theme FROM public.events WHERE id='{EVENT}'")==before
        assert first.exec_sync("ROLLBACK;").strip()=="ROLLBACK"
    finally:
        first.close()
    assert sql(f"SELECT count(*) FROM public.notifications WHERE event_id='{EVENT}' AND occurrence_key LIKE 'event:%'")=="0"
    assert sql(f"SELECT theme FROM public.events WHERE id='{EVENT}'")==before
    print("PASS: R3.2 business rollback leaves no notifications")

if __name__ == "__main__":
    main()
