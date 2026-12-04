"""R3.5 concurrent registration compare-and-swap on disposable CI."""
import threading
from fase_e1b31_financial_rpcs_concurrency_test import DSN, sql
from fase_e1b2_multisession_concurrency_test import PsqlSession, run_async_command, wait_app_locked, commit_s1_and_verify

FIXTURE = """INSERT INTO auth.users(id,email) VALUES ('e3510000-0000-4000-8000-000000000001','r351-a@example.test'),('e3510000-0000-4000-8000-000000000002','r351-b@example.test');
INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users WHERE id IN ('e3510000-0000-4000-8000-000000000001','e3510000-0000-4000-8000-000000000002') ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES ('e3510000-0000-4000-8000-000000000003','R35 A','Salvador','BA'),('e3510000-0000-4000-8000-000000000004','R35 B','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('e3510000-0000-4000-8000-000000000003','e3510000-0000-4000-8000-000000000001','MEMBER','ACTIVE'),('e3510000-0000-4000-8000-000000000004','e3510000-0000-4000-8000-000000000001','MEMBER','ACTIVE'),('e3510000-0000-4000-8000-000000000003','e3510000-0000-4000-8000-000000000002','MEMBER','ACTIVE');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES
 ('e3510000-0000-4000-8000-000000000005','e3510000-0000-4000-8000-000000000001',now(),now()),('e3510000-0000-4000-8000-000000000006','e3510000-0000-4000-8000-000000000002',now(),now());"""
U, E, S = 'e3510000-0000-4000-8000-000000000001', 'e3510000-0000-4000-8000-000000000003', 'e3510000-0000-4000-8000-000000000005'
AUTH = f"""SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='{U}';
SET LOCAL request.jwt.claims='{{"sub":"{U}","role":"authenticated","session_id":"{S}"}}';"""

def register(token):
    return f"SELECT public.register_notification_device('{E}',1,0,'ANDROID','{token}');"

def main():
    sql(FIXTURE)
    sql(f"BEGIN; {AUTH} SELECT public.open_notification_device_context('{E}'); COMMIT;")
    first = PsqlSession(DSN, "r35_first")
    result = {}
    worker = threading.Thread(target=run_async_command, args=(DSN,"r35_second",AUTH+" SET LOCAL statement_timeout='20s'; "+register("r351-synthetic-token-two"),result))
    try:
        assert first.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
        assert "ERROR" not in first.exec_sync(AUTH+register("r351-synthetic-token-one"))
        worker.start()
        assert wait_app_locked(DSN,"r35_second"), "missing genuine contention"
        commit_s1_and_verify(first,"R3.5 device CAS")
    finally:
        first.close()
        if worker.ident is not None: worker.join(25)
    assert not worker.is_alive() and result.get("returncode") != 0 and "42501" in result.get("stderr", "") and "STALE_DEVICE_CONTEXT" in result.get("stderr", ""), "stale rotation did not produce the expected denial"
    assert sql(f"SELECT count(*) FROM sct_device_private.logical_bindings WHERE session_id='{S}'") == "1"
    assert sql(f"SELECT revision FROM sct_device_private.bindings WHERE session_id='{S}'") == "1"
    print("PASS: R3.5 concurrent compare-and-swap, single active token")
if __name__ == "__main__":
    main()
