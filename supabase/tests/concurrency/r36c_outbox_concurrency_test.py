"""R3.6-C real separate PostgreSQL connections; disposable runner only."""
import threading
import uuid
from fase_e1b31_financial_rpcs_concurrency_test import DSN, sql
from fase_e1b2_multisession_concurrency_test import PsqlSession, run_async_command, wait_app_locked, commit_s1_and_verify
P="e3640000-0000-4000-8000-"
U,E,S=[P+f"{i:012}" for i in (1,3,5)]
FIXTURE="""INSERT INTO auth.users(id,email) VALUES ('e3640000-0000-4000-8000-000000000001','r364-a@example.test'),('e3640000-0000-4000-8000-000000000002','r364-b@example.test');
INSERT INTO public.profiles(id,email,full_name) SELECT id,email,email FROM auth.users WHERE id IN ('e3640000-0000-4000-8000-000000000001','e3640000-0000-4000-8000-000000000002') ON CONFLICT(id) DO NOTHING;
INSERT INTO public.congregations(id,name,city,state) VALUES ('e3640000-0000-4000-8000-000000000003','R36C A','Salvador','BA'),('e3640000-0000-4000-8000-000000000004','R36C B','Salvador','BA');
INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
 ('e3640000-0000-4000-8000-000000000003','e3640000-0000-4000-8000-000000000001','MEMBER','ACTIVE'),('e3640000-0000-4000-8000-000000000004','e3640000-0000-4000-8000-000000000001','MEMBER','ACTIVE'),('e3640000-0000-4000-8000-000000000003','e3640000-0000-4000-8000-000000000002','MEMBER','ACTIVE');
INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES
 ('e3640000-0000-4000-8000-000000000005','e3640000-0000-4000-8000-000000000001',now(),now()),('e3640000-0000-4000-8000-000000000006','e3640000-0000-4000-8000-000000000002',now(),now());


INSERT INTO auth.sessions(id,user_id,created_at,updated_at) VALUES ('e3640000-0000-4000-8000-000000000007','e3640000-0000-4000-8000-000000000001',now(),now()),('e3640000-0000-4000-8000-000000000008','e3640000-0000-4000-8000-000000000001',now(),now());
UPDATE public.congregation_members SET role='ADMIN' WHERE user_id='e3640000-0000-4000-8000-000000000001' AND congregation_id='e3640000-0000-4000-8000-000000000003';
INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,minimum_paying_age,status,created_by)
 VALUES ('e3640000-0000-4000-8000-000000000009','e3640000-0000-4000-8000-000000000003','R36C fixture','REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','e3640000-0000-4000-8000-000000000001');
"""
AUTH=f"""SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='{U}';
SET LOCAL request.jwt.claims='{{"sub":"{U}","role":"authenticated","session_id":"{S}"}}';"""
def statement(session, query):
    """PsqlSession is interactive: every SQL statement must be terminated."""
    command = query.strip()
    if not command:
        raise AssertionError("empty SQL statement")
    if not command.endswith(";"):
        command += ";"
    output = session.exec_sync(command).strip()
    if any(marker in output for marker in ("ERROR:", "FATAL:", "40P01")):
        raise AssertionError(f"R3.6-C SQL failed: {output}")
    return output

def expect_result(session, query, expected, label):
    actual = statement(session, query)
    assert actual == expected, f"{label}: expected {expected!r}, got {actual!r}"

def main():
    sql(FIXTURE)
    sql(f"BEGIN; {AUTH} SELECT public.select_secure_notification_device_context('{E}',0,0); SELECT public.set_notification_device_consent('{E}',1,0,true); COMMIT;")
    cid=sql(f"BEGIN; {AUTH} SELECT public.begin_notification_device_proof('{E}',1,1,'ANDROID','r364-synthetic-endpoint'); COMMIT;").splitlines()[-1].strip()
    uuid.UUID(cid)
    nonce=sql(f"SELECT sct_device_private.simulate_proof_delivery('{cid}','r364-synthetic-endpoint')")
    assert len(nonce)==64
    sql(f"BEGIN; {AUTH} SELECT public.complete_notification_device_proof('{E}',1,1,'{cid}','{nonce}'); COMMIT;")
    def emit(key):
        return f"SELECT sct_notification_private.emit('{E}',NULL,'ACCESS_CHANGED','ACCESS','{{}}','{key}','{U}');"
    def count(key):
        return sql(f"SELECT count(*) FROM sct_push_private.outbox r JOIN public.notifications n ON n.id=r.notification_id WHERE n.occurrence_key='{key}'")
    first=PsqlSession(DSN,"r36c_insert")
    try:
        expect_result(first, "BEGIN", "BEGIN", "transaction begins")
        expect_result(first, "SET LOCAL statement_timeout = '20s'", "SET", "bounded statement timeout")
        statement(first, emit("r364:rollback"))
        expect_result(first, "SELECT count(*) FROM sct_push_private.outbox r JOIN public.notifications n ON n.id=r.notification_id WHERE n.occurrence_key='r364:rollback'", "1", "root visible inside inserting transaction")
        assert count("r364:rollback")=="0"
        expect_result(first, "ROLLBACK", "ROLLBACK", "transaction rolled back")
    finally:
        first.close()
    assert count("r364:rollback")=="0"
    assert sql("SELECT count(*) FROM public.notifications WHERE occurrence_key='r364:rollback'")=="0"
    print("PASS: R3.6-C committed visibility and atomic outbox rollback")
    # Exercise the R3.2 event-update trigger, not just its internal emit helper.
    event=P+f"{9:012}"
    notice_count=f"SELECT count(*) FROM public.notifications WHERE event_id='{event}' AND type='EVENT_UPDATED'"
    root_count=f"SELECT count(*) FROM sct_push_private.outbox r JOIN public.notifications n ON n.id=r.notification_id WHERE n.event_id='{event}' AND n.type='EVENT_UPDATED'"
    before_notice,before_root=sql(notice_count),sql(root_count)
    first=PsqlSession(DSN,"r36c_business_rollback")
    try:
        expect_result(first, "BEGIN", "BEGIN", "transaction begins")
        expect_result(first, "SET LOCAL statement_timeout = '20s'", "SET", "bounded statement timeout")
        statement(first, AUTH)
        expect_result(first, f"UPDATE public.events SET theme='R36C business rollback' WHERE id='{event}'", "UPDATE 1", "authorized business update")
        expect_result(first, notice_count, str(int(before_notice)+1), "recipient sees new notification inside transaction")
        expect_result(first, "RESET ROLE", "RESET", "return to database owner")
        expect_result(first, root_count, str(int(before_root)+1), "root created inside business transaction")
        assert sql(root_count)==before_root
        expect_result(first, "ROLLBACK", "ROLLBACK", "transaction rolled back")
    finally:
        first.close()
    assert sql(notice_count)==before_notice and sql(root_count)==before_root
    assert sql(f"SELECT theme FROM public.events WHERE id='{event}'")=="R36C fixture"
    print("PASS: R3.6-C real business mutation rollback removes notification and outbox")
    sql(emit("r364:expand"))
    assert count("r364:expand")=="1"
    nid=sql("SELECT id FROM public.notifications WHERE occurrence_key='r364:expand'")
    uuid.UUID(nid)
    expand=f"SELECT sct_push_private.expand_one('{nid}');"
    first=PsqlSession(DSN,"r36c_expand_first")
    result={}
    worker=threading.Thread(target=run_async_command,args=(DSN,"r36c_expand_second","SET LOCAL statement_timeout='20s'; "+expand,result))
    try:
        expect_result(first, "BEGIN", "BEGIN", "expansion transaction begins")
        expect_result(first, "SET LOCAL statement_timeout = '20s'", "SET", "bounded statement timeout")
        expect_result(first, expand, "1", "first expansion inserts exactly one job")
        worker.start()
        assert wait_app_locked(DSN,"r36c_expand_second")
        commit_s1_and_verify(first,"R3.6-C expansion race")
    finally:
        first.close()
        if worker.ident is not None: worker.join(25)
    assert not worker.is_alive() and result.get("returncode")==0 and result.get("stdout","").strip()=="0"
    assert sql(f"SELECT count(*) FROM sct_push_private.jobs WHERE notification_id='{nid}'")=="1"
    print("PASS: R3.6-C concurrent expansion exactly one logical device job")
    claim=f"SELECT count(*) FROM sct_push_private.claim(50,'{nid}');"
    first=PsqlSession(DSN,"r36c_claim_first")
    try:
        expect_result(first, "BEGIN", "BEGIN", "transaction begins")
        expect_result(first, "SET LOCAL statement_timeout = '20s'", "SET", "bounded statement timeout")
        expect_result(first, claim, "1", "first claimant owns one job")
        assert sql(claim)=="0", "SKIP LOCKED did not exclude in-flight claim"
        expect_result(first, "ROLLBACK", "ROLLBACK", "transaction rolled back")
    finally:
        first.close()
    assert sql(claim)=="1"
    assert sql(claim)=="0"
    print("PASS: R3.6-C concurrent claim SKIP LOCKED and rollback recovery")
if __name__=="__main__":
    main()
