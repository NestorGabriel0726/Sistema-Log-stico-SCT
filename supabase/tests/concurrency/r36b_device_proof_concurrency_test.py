"""Real R3.6-B context CAS contention on disposable database."""
import threading
from fase_e1b31_financial_rpcs_concurrency_test import DSN, sql
from fase_e1b2_multisession_concurrency_test import PsqlSession, run_async_command, wait_app_locked, commit_s1_and_verify
P="e3610000-0000-4000-8000-"
U,E,F,S=[P+f"{i:012}" for i in (1,3,4,5)]
FIXTURE="""INSERT INTO auth.users(id,email) VALUES ('e3610000-0000-4000-8000-000000000001','r361-a@example.test'),('e3610000-0000-4000-8000-000000000002','r361-b@example.test');
INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users WHERE id IN ('e3610000-0000-4000-8000-000000000001','e3610000-0000-4000-8000-000000000002') ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES ('e3610000-0000-4000-8000-000000000003','R36B A','Salvador','BA'),('e3610000-0000-4000-8000-000000000004','R36B B','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('e3610000-0000-4000-8000-000000000003','e3610000-0000-4000-8000-000000000001','MEMBER','ACTIVE'),('e3610000-0000-4000-8000-000000000004','e3610000-0000-4000-8000-000000000001','MEMBER','ACTIVE'),('e3610000-0000-4000-8000-000000000003','e3610000-0000-4000-8000-000000000002','MEMBER','ACTIVE');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES
 ('e3610000-0000-4000-8000-000000000005','e3610000-0000-4000-8000-000000000001',now(),now()),('e3610000-0000-4000-8000-000000000006','e3610000-0000-4000-8000-000000000002',now(),now());
"""
AUTH=f"""SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='{U}';
SET LOCAL request.jwt.claims='{{"sub":"{U}","role":"authenticated","session_id":"{S}"}}';"""
def main():
    sql(FIXTURE)
    sql(f"BEGIN; {AUTH} SELECT public.select_secure_notification_device_context('{E}',0,0); COMMIT;")
    first=PsqlSession(DSN,"r36b_first")
    result={}
    worker=threading.Thread(target=run_async_command,args=(DSN,"r36b_second",AUTH+f" SET LOCAL statement_timeout='20s'; SELECT public.select_secure_notification_device_context('{E}',1,0);",result))
    try:
        assert first.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
        assert "ERROR" not in first.exec_sync(AUTH+f"SELECT public.select_secure_notification_device_context('{F}',1,0);")
        worker.start()
        assert wait_app_locked(DSN,"r36b_second"), "no genuine contention"
        commit_s1_and_verify(first,"R3.6-B environment CAS")
    finally:
        first.close()
        if worker.ident is not None: worker.join(25)
    assert not worker.is_alive() and result.get("returncode")!=0 and "STALE_DEVICE_CONTEXT" in result.get("stderr","")
    assert sql(f"SELECT congregation_id FROM sct_device_private.bindings WHERE session_id='{S}'")==F
    assert sql(f"SELECT generation FROM sct_device_private.bindings WHERE session_id='{S}'")=="2"
    print("PASS: R3.6-B concurrent environment fencing and stale selection denial")
    # Two concurrent completions for a single delivered challenge.
    sql(f"BEGIN; {AUTH} SELECT public.set_notification_device_consent('{F}',2,0,true); COMMIT;")
    cid=sql(f"BEGIN; {AUTH} SELECT public.begin_notification_device_proof('{F}',2,1,'ANDROID','r361-synthetic-proof-token'); COMMIT;").splitlines()[-1].strip()
    # The helper uses psql -q/-t/-A; synthetic values never printed.
    import uuid
    uuid.UUID(cid)
    nonce=sql(f"SELECT sct_device_private.simulate_proof_delivery('{cid}','r361-synthetic-proof-token')")
    assert len(nonce)==64
    complete=f"SELECT public.complete_notification_device_proof('{F}',2,1,'{cid}','{nonce}');"
    first=PsqlSession(DSN,"r36b_proof_first")
    result={}
    worker=threading.Thread(target=run_async_command,args=(DSN,"r36b_proof_second",AUTH+" SET LOCAL statement_timeout='20s'; "+complete,result))
    try:
        assert first.exec_sync("BEGIN; SET LOCAL statement_timeout='20s';").startswith("BEGIN")
        assert "ERROR" not in first.exec_sync(AUTH+complete)
        worker.start()
        assert wait_app_locked(DSN,"r36b_proof_second"), "no genuine proof contention"
        commit_s1_and_verify(first,"R3.6-B proof consumption")
    finally:
        first.close()
        if worker.ident is not None: worker.join(25)
    assert not worker.is_alive() and result.get("returncode")!=0 and "STALE_DEVICE_CONTEXT" in result.get("stderr","")
    assert sql(f"SELECT count(*) FROM sct_device_private.simulated_verified_bindings WHERE session_id='{S}'")=="1"
    assert sql("SELECT count(*) FROM sct_device_private.active_bindings")=="0"
    print("PASS: R3.6-B concurrent challenge consumption, one simulated proof, zero real destinations")
if __name__=="__main__":
    main()
