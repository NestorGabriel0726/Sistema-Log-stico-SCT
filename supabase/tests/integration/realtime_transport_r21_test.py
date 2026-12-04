"""R2.1: actual Phoenix WebSocket frames from the disposable Supabase stack.

No remote URL, privileged client token, payload logging or polling substitute.
Use raw wildcard subscriptions on purpose: a malicious client is not bound
by the Flutter filters. Positive delivery and a post-write barrier prevent
a disconnected subscriber from being mistaken for a secure subscriber.
"""
import json
import subprocess
import threading
import time
import urllib.parse
from contextlib import ExitStack

from websockets.sync.client import connect
from financial_api_smoke import DSN, ROOT, local_key, request, signup

TABLES = (
    "events", "event_days", "vehicles", "vehicle_stops", "event_passengers",
    "passenger_allocations", "check_ins", "passages", "payments", "notifications",
)
P = "e2210000-0000-4000-8000-"
CONG, EVENT, DAY, BUS, HELPER_ASSIGN, OTHER_EVENT, OTHER_BUS, STOP, NOTICE, EXT_CONG, EXT_EVENT, EXT_BUS = [
    P + f"{n:012}" for n in (3,4,5,7,8,11,12,13,14,15,16,17)]
METADATA = {"events", "event_days"}
OPERATIONS = METADATA | {"vehicles", "vehicle_stops", "event_passengers", "passenger_allocations", "check_ins"}
FINANCE = OPERATIONS | {"passages", "payments"}


def sql(query):
    p = subprocess.run(["psql", DSN, "-XAt", "-v", "ON_ERROR_STOP=1", "-q"],
                       input=query, text=True, capture_output=True, timeout=30)
    assert p.returncode == 0, "local fixture SQL failed"
    return p.stdout.strip()


def audit_catalog():
    rows = json.loads(sql("""
      SELECT jsonb_build_object(
        'tables', (SELECT jsonb_agg(schemaname||'.'||tablename ORDER BY schemaname,tablename)
          FROM pg_publication_tables WHERE pubname='supabase_realtime'),
        'flags', (SELECT jsonb_build_array(puballtables,pubinsert,pubupdate,pubdelete,pubtruncate)
          FROM pg_publication WHERE pubname='supabase_realtime'),
        'unprotected', (SELECT count(*) FROM pg_publication_tables p
          JOIN pg_namespace n ON n.nspname=p.schemaname
          JOIN pg_class c ON c.relnamespace=n.oid AND c.relname=p.tablename
          WHERE p.pubname='supabase_realtime' AND
          (NOT c.relrowsecurity OR has_table_privilege('anon',c.oid,'SELECT') OR c.relreplident='f')))
    """))
    assert rows["tables"] == sorted("public."+t for t in TABLES), "publication allowlist mismatch"
    assert rows["flags"] == [False,True,True,False,False], "unsafe publication actions"
    assert rows["unprotected"] == 0, "published table has unsafe RLS, anon SELECT or FULL replica identity"
    print("PASS: R2.1 exact 10-table publication, RLS, anon denial, no FULL identity, INSERT/UPDATE only")


class Subscriber:
    def __init__(self, key, jwt, name, filters=None):
        self.name = name
        self.topic = "realtime:r21-" + name
        self.events = []
        self.lock = threading.Lock()
        self.ready = threading.Event()
        self.failure = None
        self.closed = False
        self.rejected = False
        self.ref = 1
        url = "ws://127.0.0.1:54321/realtime/v1/websocket?" + urllib.parse.urlencode(
            {"apikey":key,"vsn":"1.0.0"})
        self.ws = connect(url, proxy=None, open_timeout=15, close_timeout=2,
                          ping_interval=None, max_size=2**22)
        configs = [{"event":"*","schema":"public","table":t,
                    **({"filter":filters[t]} if filters and t in filters else {})}
                   for t in (filters if filters else TABLES)]
        self.send("phx_join", {"config":{"broadcast":{"ack":False,"self":False},
            "presence":{"key":"","enabled":False},"postgres_changes":configs,"private":False},
            "access_token":jwt or key})
        self.configs = configs
        self.thread = threading.Thread(target=self.receive, daemon=True)
        self.thread.start()

    def send(self,event,payload,topic=None):
        self.ws.send(json.dumps({"topic":topic or self.topic,"event":event,
                                 "payload":payload,"ref":str(self.ref),
                                 "join_ref":"1" if topic is None else None}))
        self.ref += 1

    def receive(self):
        heartbeat = time.monotonic()+10
        try:
            while not self.closed:
                if time.monotonic() >= heartbeat:
                    self.send("heartbeat",{},"phoenix")
                    heartbeat=time.monotonic()+10
                try:
                    msg=json.loads(self.ws.recv(timeout=1))
                except TimeoutError:
                    continue
                event=msg.get("event")
                payload=msg.get("payload",{})
                if event=="phx_reply" and str(msg.get("ref"))=="1":
                    if payload.get("status")!="ok":
                        self.rejected=True
                        self.ready.set()
                        return
                    actual=payload.get("response",{}).get("postgres_changes",[])
                    assert len(actual)==len(self.configs), "subscription bindings missing"
                    for requested,confirmed in zip(self.configs,actual):
                        for field in ("event","schema","table","filter"):
                            assert (confirmed.get(field) or "")==(requested.get(field) or ""), "subscription binding differs"
                    self.ready.set()
                elif event=="postgres_changes":
                    data=payload.get("data",{})
                    assert data.get("schema")=="public", "unexpected schema"
                    assert not data.get("errors"), "change payload error"
                    with self.lock:
                        self.events.append(data)
                elif event in ("phx_error","phx_close"):
                    raise AssertionError("channel closed before validation")
                elif event=="system" and payload.get("status")=="error":
                    raise AssertionError("server reported replication error")
        except Exception as exc:
            if not self.closed:
                self.failure=type(exc).__name__
                self.ready.set()

    def check(self):
        assert self.failure is None, f"{self.name}: channel failure ({self.failure})"
        assert self.rejected or self.thread.is_alive(), f"{self.name}: reader stopped"

    def snapshot(self):
        self.check()
        with self.lock:
            return list(self.events)

    def close(self):
        self.closed=True
        self.ws.close()
        self.thread.join(3)


def main():
    audit_catalog()
    key=local_key()
    accounts={role:signup(key,f"r21-{role}@example.test")
              for role in ("admin","helper","captain","member","external")}
    admin,token=accounts["admin"]
    helper,helper_token=accounts["helper"]
    captain,_=accounts["captain"]
    member,_=accounts["member"]
    external,external_token=accounts["external"]
    fixture=(ROOT/"supabase/tests/concurrency/e203_fixture.inc").read_text()
    fixture=fixture[fixture.index("INSERT INTO public.profiles"):].replace("e2030000","e2210000")
    fixture=fixture.replace("admin203@","r21-admin@").replace("helper203@","r21-helper@")
    fixture=fixture.replace(P+"000000000001",admin).replace(P+"000000000002",helper)
    sql(fixture+f"""
      INSERT INTO public.profiles(id,email,full_name)
      SELECT id,email,email FROM auth.users WHERE id IN ('{captain}','{member}','{external}')
      ON CONFLICT (id) DO NOTHING;
      INSERT INTO public.congregations(id,name,city,state) VALUES ('{EXT_CONG}','R21 external','Salvador','BA');
      INSERT INTO public.congregation_members(congregation_id,user_id,role,status) VALUES
        ('{CONG}','{captain}','MEMBER','ACTIVE'),('{CONG}','{member}','MEMBER','ACTIVE'),
        ('{EXT_CONG}','{external}','ADMIN','ACTIVE');
      INSERT INTO public.events(id,congregation_id,theme,type,start_date,end_date,daily_fare_cents,minimum_paying_age,status,created_by)
        VALUES ('{OTHER_EVENT}','{CONG}','R21 unassigned','REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','{admin}'),
               ('{EXT_EVENT}','{EXT_CONG}','R21 external','REGIONAL_CONVENTION','2027-07-10','2027-07-11',10000,6,'OPEN','{external}');
      INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
        VALUES ('{OTHER_BUS}','{OTHER_EVENT}','R21 unassigned bus','BUS',40,40,'ACTIVE'),
               ('{EXT_BUS}','{EXT_EVENT}','R21 external bus','BUS',40,40,'ACTIVE');
    """)
    def rpc(name,params,who=token):
        return request(key,"/rest/v1/rpc/"+name,token=who,payload=params)
    assigned=rpc("assign_event_access",{"p_congregation_id":CONG,"p_user_id":captain,
        "p_role":"BUS_CAPTAIN","p_scope_kind":"SPECIFIC_EVENT","p_event_ids":[EVENT],
        "p_vehicle_ids":[BUS]})
    assert assigned["success"]
    with ExitStack() as stack:
        clients={}
        def listen(name,jwt,filters=None):
            sub=Subscriber(key,jwt,name,filters)
            stack.callback(sub.close)
            clients[name]=sub
        for name,(_,jwt) in accounts.items():
            listen(name,jwt)
        listen("anon",None)
        listen("filtered",token,{"vehicles":"event_id=eq."+EVENT})
        for name,sub in clients.items():
            assert sub.ready.wait(20), f"{name}: no WebSocket join acknowledgment"
            sub.check()
            assert name=="anon" or not sub.rejected, f"{name}: authenticated join rejected"
        # Positive control: wait until every legitimate subscription receives
        # a permitted row, including the unrelated congregation and filter.
        def wait_for(name,table,row_id,kind=None,start=0):
            limit=time.monotonic()+20
            while time.monotonic()<limit:
                for e in clients[name].snapshot()[start:]:
                    if e.get("table")==table and e.get("record",{}).get("id")==row_id and (kind is None or e.get("type")==kind):
                        return e
                time.sleep(.1)
            raise AssertionError(f"{name}: missing expected {table} {kind or 'change'}")
        sql(f"UPDATE public.events SET theme='R21 ready' WHERE id IN ('{EVENT}','{EXT_EVENT}');"
            f"UPDATE public.vehicles SET name='R21 ready' WHERE id IN ('{BUS}','{EXT_BUS}');")
        for name in ("admin","helper","captain","member"):
            wait_for(name,"events",EVENT,"UPDATE")
        wait_for("external","events",EXT_EVENT,"UPDATE")
        for name in ("admin","helper","captain"):
            wait_for(name,"vehicles",BUS,"UPDATE")
        wait_for("external","vehicles",EXT_BUS,"UPDATE")
        wait_for("filtered","vehicles",BUS,"UPDATE")
        print("PASS: R2.1 authenticated WebSocket joins and positive delivery controls")
        before={n:len(c.snapshot()) for n,c in clients.items()}
        sql(f"""
          UPDATE public.events SET theme='R21 event update' WHERE id='{EVENT}';
          UPDATE public.event_days SET label='R21 day update' WHERE id='{DAY}';
          UPDATE public.vehicles SET name='R21 vehicle update' WHERE id='{BUS}';
          INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence)
            VALUES ('{STOP}','{BUS}','R21 private stop',1);
          INSERT INTO public.notifications(id,recipient_user_id,event_id,type,title,body)
            VALUES ('{NOTICE}','{admin}','{EVENT}','R21_TEST','R21 private notice','synthetic notice');
        """)
        people=[{"name":"R21 synthetic passenger","category":"ADULT","day_ids":[DAY],
                 "allocations":[{"event_day_id":DAY,"amount_cents":10000}]}]
        group=rpc("create_passage_group",{"p_event_id":EVENT,"p_buyer_name":"R21 synthetic buyer",
              "p_paid_cents":10000,"p_payment_method":"PIX","p_passengers":people})
        assert group["success"]
        passage=group["passage_id"]
        passenger=sql(f"SELECT id FROM public.event_passengers WHERE event_id='{EVENT}'")
        payment=sql(f"SELECT id FROM public.payments WHERE passage_id='{passage}'")
        allocation=rpc("allocate_passenger_for_day",{"p_passenger_id":passenger,
            "p_event_day_id":DAY,"p_vehicle_id":BUS,"p_stop_id":None})["allocation_id"]
        assert rpc("set_checkin_outcome",{"p_allocation_id":allocation,"p_trip_direction":"OUTBOUND",
            "p_outcome":"ATTENDED","p_confirm_early":True})["success"]
        check=sql(f"SELECT id FROM public.check_ins WHERE passenger_allocation_id='{allocation}'")
        rows={"events":EVENT,"event_days":DAY,"vehicles":BUS,"vehicle_stops":STOP,
              "event_passengers":passenger,"passenger_allocations":allocation,"check_ins":check,
              "passages":passage,"payments":payment,"notifications":NOTICE}
        allowed={"admin":FINANCE|{"notifications"},"helper":FINANCE,
                 "captain":OPERATIONS,"member":METADATA,"external":set(),
                 "anon":set(),"filtered":{"vehicles"}}
        for name,tables in allowed.items():
            for table in tables:
                wait_for(name,table,rows[table],start=before[name])
        # Mutate protected data with real committed UPDATEs as well.
        sql(f"UPDATE public.payments SET notes='R21 protected update' WHERE id='{payment}';"
            f"UPDATE public.event_passengers SET full_name_snapshot='R21 updated passenger' WHERE id='{passenger}';")
        for name in ("admin","helper"):
            wait_for(name,"payments",payment,"UPDATE",before[name])
        for name in ("admin","helper","captain"):
            wait_for(name,"event_passengers",passenger,"UPDATE",before[name])
        # Bound the negative checks by a later, positively observed change.
        def barrier():
            marks={n:len(c.snapshot()) for n,c in clients.items()}
            sql(f"UPDATE public.events SET theme=theme WHERE id IN ('{EVENT}','{EXT_EVENT}');"
                f"UPDATE public.vehicles SET name=name WHERE id='{BUS}';")
            for name in ("admin","helper","captain","member"):
                wait_for(name,"events",EVENT,"UPDATE",marks[name])
            wait_for("external","events",EXT_EVENT,"UPDATE",marks["external"])
            wait_for("filtered","vehicles",BUS,"UPDATE",marks["filtered"])
            time.sleep(1)
        barrier()
        for name,sub in clients.items():
            for e in sub.snapshot()[before[name]:]:
                table=e.get("table")
                row=e.get("record",{}).get("id")
                # Only changes in the dedicated fixture are committed in
                # this phase. No protected table may arrive at a denied role,
                # regardless of record id or whether a payload is incomplete.
                if table=="events" and row==EXT_EVENT:
                    assert name=="external",f"{name}: external event metadata leaked"
                    continue
                assert table in allowed[name],f"{name}: unauthorized {table} payload"
        assert not clients["anon"].snapshot(), "anonymous client received data"
        print("PASS: R2.1 ten published tables, authenticated role matrix, financial and personal payload isolation")

        # A valid filter does not confer authority and a valid administrator's
        # filter must exclude another event even if RLS allows that event.
        marks={n:len(c.snapshot()) for n,c in clients.items()}
        sql(f"UPDATE public.vehicles SET name='R21 scope probe' WHERE id IN ('{OTHER_BUS}','{EXT_BUS}');")
        wait_for("admin","vehicles",OTHER_BUS,"UPDATE",marks["admin"])
        wait_for("external","vehicles",EXT_BUS,"UPDATE",marks["external"])
        barrier()
        for name,sub in clients.items():
            for e in sub.snapshot()[marks[name]:]:
                if e.get("table")=="vehicles":
                    row=e.get("record",{}).get("id")
                    if row==OTHER_BUS:
                        assert name=="admin",f"{name}: unassigned event/filter leak"
                    if row==EXT_BUS:
                        assert name=="external",f"{name}: cross-congregation leak"
        print("PASS: R2.1 unassigned event, cross-congregation and event_id filter isolation")

        # Subscribe with '*' (including DELETE), then delete records. The
        # publication, not application callbacks, must suppress deletion IDs.
        marks={n:len(c.snapshot()) for n,c in clients.items()}
        sql(f"DELETE FROM public.vehicle_stops WHERE id='{STOP}';"
            f"DELETE FROM public.notifications WHERE id='{NOTICE}';")
        barrier()
        for name,sub in clients.items():
            assert all(e.get("type")!="DELETE" for e in sub.snapshot()[marks[name]:]),f"{name}: DELETE payload leaked"
        assert sql(f"SELECT count(*) FROM public.vehicle_stops WHERE id='{STOP}'")=="0"
        assert sql(f"SELECT count(*) FROM public.notifications WHERE id='{NOTICE}'")=="0"
        print("PASS: R2.1 committed deletes produce no WebSocket DELETE payload")
        # Already-open helper JWT: a committed revocation must prevent later
        # raw financial/operational frames. Existing congregation metadata
        # remains readable, exactly as R1 permits.
        assert rpc("revoke_event_access",{"p_assignment_id":HELPER_ASSIGN})["success"]
        marks={n:len(c.snapshot()) for n,c in clients.items()}
        sql(f"UPDATE public.payments SET notes='R21 after revoke' WHERE id='{payment}';"
            f"UPDATE public.event_passengers SET full_name_snapshot='R21 after revoke' WHERE id='{passenger}';"
            f"UPDATE public.vehicles SET name='R21 after revoke' WHERE id='{BUS}';")
        wait_for("admin","payments",payment,"UPDATE",marks["admin"])
        wait_for("captain","event_passengers",passenger,"UPDATE",marks["captain"])
        barrier()
        assert all(e.get("table") in METADATA for e in clients["helper"].snapshot()[marks["helper"]:]),"revoked helper received protected payload"
        print("PASS: R2.1 committed revocation blocks later protected WebSocket frames with original JWT")
        for sub in clients.values():
            sub.check()
    print("PASS: R2.1 transport security, live WebSockets and server-side publication boundary")


if __name__=="__main__":
    main()
