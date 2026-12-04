"""R2.1: actual Phoenix WebSocket frames from the disposable Supabase stack.

No remote URL, privileged client token, payload logging or polling substitute.
Use raw wildcard subscriptions on purpose: a malicious client is not bound
by the Flutter filters. Positive delivery and a post-write barrier prevent
a disconnected subscriber from being mistaken for a secure subscriber.
"""
import json
from collections import Counter
from datetime import datetime
from copy import deepcopy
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
PICKUP = P + "000000000018"
BLOCKED = {"anon", "anon-public", "admin-public"}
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


def replication_diagnostics():
    # Only catalog counts/booleans. Never print connection strings, claims,
    # raw server errors, SQL containing user IDs or decoded payloads.
    try:
        state = json.loads(sql("""
          SELECT jsonb_build_object(
            'logical_wal', current_setting('wal_level') = 'logical',
            'logical_slots', (SELECT count(*) FROM pg_replication_slots
                                WHERE slot_type='logical' AND database=current_database()),
            'active_logical_slots', (SELECT count(*) FROM pg_replication_slots
                                WHERE slot_type='logical' AND database=current_database() AND active),
            'walsenders', (SELECT count(*) FROM pg_stat_replication),
            'subscription_catalog', to_regclass('realtime.subscription') IS NOT NULL)
        """))
        if state["subscription_catalog"]:
            state["subscription_rows"] = int(sql("SELECT count(*) FROM realtime.subscription"))
        print("R2.1-F1 replication diagnostics: "+json.dumps(state,sort_keys=True),flush=True)
    except Exception:
        print("R2.1-F1 replication diagnostics unavailable",flush=True)


UNAUTHORIZED = "Error 401: Unauthorized"
# The server can send an authorization error in a CDC frame even if there
# is no SELECT privilege. A rowless error is not an authorized data event.
# Its occurrence, table and operation nevertheless disclose activity.
def validate_anon_denial(payload, bindings):
    assert set(payload)=={"ids","data"}, "anonymous error envelope has unexpected fields"
    data=payload["data"]
    assert isinstance(data,dict), "anonymous error missing data object"
    assert set(data) <= {"schema","table","type","errors","record","old_record",
                         "columns","commit_timestamp"}, "anonymous error has unexpected data fields"
    errors=data.get("errors")
    assert errors==[UNAUTHORIZED] or errors==UNAUTHORIZED, "unexpected anonymous CDC error"
    assert data.get("schema")=="public", "anonymous error schema mismatch"
    table=data.get("table")
    kind=data.get("type")
    assert table in TABLES and kind in ("INSERT","UPDATE"), "anonymous error table or action invalid"
    ids=payload["ids"]
    assert isinstance(ids,list) and ids and all(type(i) is int for i in ids), "anonymous error invalid binding IDs"
    assert len(set(ids))==len(ids) and all(bindings.get(i)==table for i in ids), "anonymous error binding mismatch"
    # Empty/null/absent containers are accepted, not nonempty objects even
    # if every value is null. No identifiers or column names/types allowed.
    for field in ("record","old_record"):
        value=data.get(field)
        assert value is None or (isinstance(value,dict) and not value), "anonymous rejection contains row data or identifiers"
    columns=data.get("columns")
    assert columns is None or (isinstance(columns,list) and not columns), "anonymous rejection exposes column metadata"
    stamp=data.get("commit_timestamp")
    if stamp is not None:
        assert isinstance(stamp,str), "anonymous rejection timestamp has wrong type"
        try:
            parsed=datetime.fromisoformat(stamp.replace("Z","+00:00"))
        except ValueError:
            raise AssertionError("anonymous rejection has unexpected timestamp content") from None
        assert parsed.tzinfo is not None, "anonymous rejection timestamp lacks timezone"
    # The event itself is activity metadata, even when its records are
    # empty and the table name was already supplied by the subscriber.
    return (table,kind,stamp is not None)


def verify_anon_denial_validator():
    bindings={12:"events"}
    base={"ids":[12],"data":{"schema":"public","table":"events","type":"UPDATE",
                              "errors":[UNAUTHORIZED]}}
    assert validate_anon_denial(base,bindings)==("events","UPDATE",False)
    empty=deepcopy(base)
    empty["data"].update(record={},old_record=None,columns=[],errors=UNAUTHORIZED)
    assert validate_anon_denial(empty,bindings)==("events","UPDATE",False)
    stamped=deepcopy(base)
    stamped["data"]["commit_timestamp"]="2026-12-04T12:00:00Z"
    assert validate_anon_denial(stamped,bindings)==("events","UPDATE",True)
    cases=[
        {"record":{"id":"protected-id"}},
        {"record":{"name":None}},
        {"old_record":{"id":"protected-id"}},
        {"columns":[{"name":"document_number","type":"text"}]},
        {"errors":["Error 413: Payload Too Large"]},
        {"errors":[UNAUTHORIZED,"unexpected"]},
        {"errors":["Error 401: Unauthorized extra text"]},
        {"errors":[]},
        {"table":"payments"},
        {"type":"DELETE"},
        {"schema":"private"},
        {"commit_timestamp":"unexpected protected content"},
        {"commit_timestamp":"2026-12-04T12:00:00"},
        {"commit_timestamp":123},
        {"record":[]},
        {"extra":{"id":"protected-id"}},
    ]
    invalid=[]
    for change in cases:
        frame=deepcopy(base)
        frame["data"].update(change)
        invalid.append(frame)
    for ids in ([13],[],[12,12],[True]):
        frame=deepcopy(base)
        frame["ids"]=ids
        invalid.append(frame)
    frame=deepcopy(base)
    frame["extra"]="protected value"
    invalid.append(frame)
    for frame in invalid:
        try:
            validate_anon_denial(frame,bindings)
        except AssertionError:
            continue
        raise AssertionError("anonymous denial validator accepted forbidden frame")
    print(f"PASS: R2.1-F2 strict 401 classifier, 3 rowless examples, {len(invalid)} rejected invalid frames",flush=True)


class Subscriber:
    def __init__(self, key, jwt, name, filters=None):
        self.name = name
        self.topic = "realtime:sct-r21-" + name
        self.private = not name.endswith("-public")
        self.events = []
        self.lock = threading.Lock()
        self.ready = threading.Event()  # Phoenix join acknowledgment
        self.postgres_ready = threading.Event()  # distinct CDC registration
        self.subscription_ids = {}
        self.frame_counts = Counter()
        self.change_counts = Counter()
        self.system_counts = Counter()
        self.denials = Counter()
        self.denial_timestamps = 0
        self.heartbeats = 0
        self.last_heartbeat_reply = time.monotonic()
        self.pending_heartbeat = None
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
            "presence":{"key":"","enabled":False},"postgres_changes":configs,"private":self.private},
            "access_token":jwt or key})
        self.configs = configs
        self.thread = threading.Thread(target=self.receive, daemon=True)
        self.thread.start()

    def send(self,event,payload,topic=None):
        ref=str(self.ref)
        self.ws.send(json.dumps({"topic":topic or self.topic,"event":event,
                                 "payload":payload,"ref":ref,
                                 "join_ref":"1" if topic is None else None}))
        self.ref += 1
        return ref

    def receive(self):
        heartbeat = time.monotonic()+10
        try:
            while not self.closed:
                if time.monotonic() >= heartbeat:
                    assert self.pending_heartbeat is None, "heartbeat reply missing"
                    self.pending_heartbeat=self.send("heartbeat",{},"phoenix")
                    heartbeat=time.monotonic()+10
                try:
                    msg=json.loads(self.ws.recv(timeout=1))
                except TimeoutError:
                    continue
                assert isinstance(msg,dict), "expected Phoenix v1 JSON object"
                event=msg.get("event")
                payload=msg.get("payload",{})
                assert isinstance(payload,dict), "invalid Phoenix payload shape"
                with self.lock:
                    self.frame_counts[event if event in (
                        "phx_reply","system","postgres_changes","phx_error",
                        "phx_close","presence_state","presence_diff","broadcast"
                    ) else "other"] += 1
                if event=="phx_reply" and msg.get("topic")=="phoenix":
                    assert self.pending_heartbeat==str(msg.get("ref")), "heartbeat ref mismatch"
                    assert payload.get("status")=="ok", "heartbeat rejected"
                    self.pending_heartbeat=None
                    self.last_heartbeat_reply=time.monotonic()
                    self.heartbeats+=1
                elif event=="phx_reply" and str(msg.get("ref"))=="1":
                    if payload.get("status")!="ok":
                        # Do not treat arbitrary join failures as proof of security.
                        assert self.name in BLOCKED, "authorized private join rejected"
                        response=payload.get("response")
                        assert isinstance(response,dict) and set(response)=={"reason"}, "unexpected join error envelope"
                        topic=self.topic.removeprefix("realtime:")
                        expected=("Unauthorized: You do not have permissions to read from this Channel topic: "+topic
                                  if self.private else "PrivateOnly: This project only allows private channels")
                        assert payload.get("status")=="error" and response["reason"]==expected, "unexpected private admission rejection"
                        self.rejected=True
                        self.ready.set()
                        self.postgres_ready.set()
                        # Keep the socket alive, receive heartbeats and inspect
                        # any later frames. A dead reader cannot prove isolation.
                        continue
                    assert self.name not in BLOCKED, "forbidden join accepted"
                    actual=payload.get("response",{}).get("postgres_changes",[])
                    assert len(actual)==len(self.configs), "subscription bindings missing"
                    for requested,confirmed in zip(self.configs,actual):
                        for field in ("event","schema","table","filter"):
                            assert (confirmed.get(field) or "")==(requested.get(field) or ""), "subscription binding differs"
                        binding_id=confirmed.get("id")
                        assert isinstance(binding_id,int) and binding_id not in self.subscription_ids, "invalid subscription id"
                        self.subscription_ids[binding_id]=requested["table"]
                    self.ready.set()
                elif event=="postgres_changes":
                    assert msg.get("topic")==self.topic, "unexpected change topic"
                    assert not self.rejected, "rejected subscription received CDC activity"
                    data=payload.get("data")
                    assert isinstance(data,dict), "missing CDC data object"
                    assert data.get("schema")=="public", "unexpected schema"
                    if data.get("errors"):
                        assert self.name=="anon", "authenticated change payload error"
                        # Inspect rather than ignore the full envelope. Never
                        # append a denial to the authorized row-event buffer.
                        table,kind,has_timestamp=validate_anon_denial(payload,self.subscription_ids)
                        with self.lock:
                            self.denials[(table,kind)]+=1
                            self.denial_timestamps+=int(has_timestamp)
                        continue
                    assert self.name!="anon", "anonymous client received CDC without authorization denial"
                    table=data.get("table")
                    kind=data.get("type")
                    assert table in TABLES and kind in ("INSERT","UPDATE","DELETE","TRUNCATE"), "unknown change"
                    ids=payload.get("ids")
                    assert isinstance(ids,list) and ids, "missing subscription ids"
                    assert all(self.subscription_ids.get(i)==table for i in ids), "CDC subscription id mismatch"
                    if kind in ("INSERT","UPDATE"):
                        assert isinstance(data.get("record"),dict), "missing change record"
                        assert data["record"].get("id"), "change record missing primary key"
                    with self.lock:
                        self.events.append(data)
                        self.change_counts[(table,kind)]+=1
                elif event in ("phx_error","phx_close"):
                    raise AssertionError("channel closed before validation")
                elif event=="system":
                    assert not self.rejected, "rejected channel received system activity"
                    extension=payload.get("extension")
                    status=payload.get("status")
                    safe_extension=extension if extension in ("postgres_changes","system") else "other"
                    safe_status=status if status in ("ok","error","timeout") else "other"
                    with self.lock:
                        self.system_counts[(safe_extension,safe_status)]+=1
                    if status in ("error","timeout"):
                        raise AssertionError("server reported replication error or timeout")
                    if extension=="postgres_changes" and status=="ok":
                        self.postgres_ready.set()
        except Exception as exc:
            if not self.closed:
                # Assertion messages in this receiver are fixed literals.
                self.failure=(str(exc) if isinstance(exc,AssertionError)
                              else type(exc).__name__)
                self.ready.set()
                self.postgres_ready.set()

    def diagnostics(self):
        with self.lock:
            return {
                "joined":self.ready.is_set(),
                "postgres_ready":self.postgres_ready.is_set(),
                "join_rejected":self.rejected,
                "bindings":len(self.subscription_ids),
                "frames":dict(self.frame_counts),
                "changes":{table+":"+kind:n for (table,kind),n in self.change_counts.items()},
                "system":{ext+":"+status:n for (ext,status),n in self.system_counts.items()},
                "heartbeat_replies":self.heartbeats,
                "anonymous_401_counts":{t+":"+k:n for (t,k),n in self.denials.items()},
                "anonymous_401_with_commit_timestamp":self.denial_timestamps,
                "failure":self.failure,
            }

    def check(self):
        assert self.failure is None, f"{self.name}: channel failure ({self.failure})"
        assert self.thread.is_alive(), f"{self.name}: reader stopped"
        assert time.monotonic()-self.last_heartbeat_reply < 30, f"{self.name}: heartbeat expired"

    def snapshot(self):
        self.check()
        with self.lock:
            return list(self.events)

    def close(self):
        self.closed=True
        self.ws.close()
        self.thread.join(3)


def main():
    verify_anon_denial_validator()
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
      INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence)
        VALUES ('{PICKUP}','{BUS}','R21 required pickup',2);
    """)
    def rpc(name,params,who=token,rejected=None):
        return request(key,"/rest/v1/rpc/"+name,token=who,payload=params,rejected=rejected)
    assigned=rpc("assign_event_access",{"p_congregation_id":CONG,"p_user_id":captain,
        "p_role":"BUS_CAPTAIN","p_scope_kind":"SPECIFIC_EVENT","p_event_ids":[EVENT],
        "p_vehicle_ids":[BUS]})
    assert assigned["success"]
    with ExitStack() as stack:
        clients={}
        # Registered last (LIFO) after connections below so diagnostics see
        # live slots and channel state, rather than a torn-down stack.
        def diagnostics():
            replication_diagnostics()
            for name,sub in clients.items():
                print("R2.1-F1 channel "+name+": "+json.dumps(sub.diagnostics(),sort_keys=True),flush=True)
        def listen(name,jwt,filters=None):
            sub=Subscriber(key,jwt,name,filters)
            stack.callback(sub.close)
            clients[name]=sub
        for name,(_,jwt) in accounts.items():
            listen(name,jwt)
        listen("anon",None)
        listen("anon-public",None)
        listen("admin-public",token)
        listen("filtered",token,{"vehicles":"event_id=eq."+EVENT})
        stack.callback(diagnostics)
        deadline=time.monotonic()+45
        for name,sub in clients.items():
            assert sub.ready.wait(max(0,deadline-time.monotonic())), f"{name}: no WebSocket join acknowledgment"
            sub.check()
            assert sub.rejected==(name in BLOCKED), f"{name}: private admission mismatch"
            if not sub.rejected:
                assert sub.postgres_ready.wait(max(0,deadline-time.monotonic())), f"{name}: no PostgreSQL subscription confirmation"
                sub.check()
        print("PASS: R2.1-F1 Phoenix v1 join bindings and PostgreSQL subscription readiness",flush=True)
        print("PASS: R2.1-F3 anonymous private/public and authenticated public joins rejected",flush=True)
        assert sql("SELECT count(*) FROM _realtime.tenants WHERE private_only")=="1", "private-only setting lost"
        # Confirm blocked sockets did not register CDC subscriptions. The
        # authenticated public attempt uses the administrator JWT; verify
        # exact count for all six legitimate connections after readiness.
        assert sql("SELECT count(*) FROM realtime.subscription")=="51", "unexpected CDC registrations"
        assert sql("SELECT count(*) FROM realtime.subscription WHERE claims->>'role'='anon'")=="0", "anonymous CDC registration"
        print("PASS: R2.1-F3 only 51 authorized CDC bindings; zero anonymous registrations",flush=True)
        replication_diagnostics()
        # Distinguish authorization failure from CDC failure using the real
        # authenticated REST API. REST success never substitutes for a frame.
        for name,(_,jwt) in accounts.items():
            probe=EXT_EVENT if name=="external" else EVENT
            visible=request(key,"/rest/v1/events?select=id&id=eq."+probe,token=jwt)
            assert visible==[{"id":probe}],f"{name}: positive REST control denied"
        # Positive delivery with a unique committed marker. Retry only startup
        # probes while the replication worker becomes ready, never a failed
        # authorization assertion. All startup frames remain subject to RLS
        # assertions below; no discarded buffer.
        def matching(name,table,row_id,kind=None,start=0,field=None,value=None):
            for e in clients[name].snapshot()[start:]:
                record=e.get("record") or {}
                if (e.get("table")==table and record.get("id")==row_id
                    and (kind is None or e.get("type")==kind)
                    and (field is None or record.get(field)==value)):
                    return e
            return None
        def wait_for(name,table,row_id,kind=None,start=0,field=None,value=None):
            limit=time.monotonic()+20
            while time.monotonic()<limit:
                result=matching(name,table,row_id,kind,start,field,value)
                if result is not None:
                    return result
                time.sleep(.1)
            raise AssertionError(f"{name}: missing expected {table} {kind or 'change'}")
        controls=(
            [(n,"events",EVENT,"theme") for n in ("admin","helper","captain","member")]
            + [("external","events",EXT_EVENT,"theme")]
            + [(n,"vehicles",BUS,"name") for n in ("admin","helper","captain","filtered")]
            + [("external","vehicles",EXT_BUS,"name")]
        )
        for attempt in range(1,7):
            marker=f"R21 ready {attempt}"
            sql(f"UPDATE public.events SET theme='{marker}' WHERE id IN ('{EVENT}','{EXT_EVENT}');"
                f"UPDATE public.vehicles SET name='{marker}' WHERE id IN ('{BUS}','{EXT_BUS}');")
            until=time.monotonic()+5
            while time.monotonic()<until:
                if all(matching(n,t,r,"UPDATE",field=f,value=marker) is not None
                       for n,t,r,f in controls):
                    break
                time.sleep(.1)
            else:
                continue
            print(f"PASS: R2.1-F1 positive delivery for all authorized connections (probe {attempt})",flush=True)
            break
        else:
            raise AssertionError("no common positive delivery for all authorized WebSocket connections")
        startup_allowed={(n,t,r) for n,t,r,_ in controls}
        for name,sub in clients.items():
            for e in sub.snapshot():
                record=e.get("record") or {}
                assert (name,e.get("table"),record.get("id")) in startup_allowed, f"{name}: unauthorized startup frame"
                assert e.get("type")=="UPDATE",f"{name}: unexpected startup change type"
        print("PASS: R2.1 authenticated WebSocket joins and positive delivery controls",flush=True)
        before={n:len(c.snapshot()) for n,c in clients.items()}
        sql(f"""
          BEGIN;
          SET LOCAL ROLE authenticated;
          SET LOCAL request.jwt.claim.sub='{admin}';
          SET LOCAL request.jwt.claims='{{"sub":"{admin}","role":"authenticated"}}';
          UPDATE public.events SET theme='R21 event update' WHERE id='{EVENT}';
          COMMIT;
          UPDATE public.event_days SET label='R21 day update' WHERE id='{DAY}';
          UPDATE public.vehicles SET name='R21 vehicle update' WHERE id='{BUS}';
          INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence)
            VALUES ('{STOP}','{BUS}','R21 private stop',1);
        """)
        notice_ids={n:sql(f"SELECT id FROM public.notifications WHERE event_id='{EVENT}' AND type='EVENT_UPDATED' AND recipient_user_id='{accounts[n][0]}'")
                    for n in ("admin","helper","captain")}
        assert all(notice_ids.values()), "server-generated event notification missing"
        assert sql(f"SELECT count(*) FROM public.notifications WHERE event_id='{EVENT}' AND type='EVENT_UPDATED'")=="3"
        for n,notice in notice_ids.items():
            wait_for(n,"notifications",notice,"INSERT",before[n])
            visible=request(key,"/rest/v1/notifications?select=id&event_id=eq."+EVENT,token=accounts[n][1])
            assert visible==[{"id":notice}], "unexpected notification history"
        assert request(key,"/rest/v1/notifications?select=id&event_id=eq."+EVENT,token=accounts["member"][1])==[]
        assert request(key,"/rest/v1/notifications?select=id&event_id=eq."+EVENT,token=external_token)==[]
        assert rpc("mark_notification_read",{"p_congregation_id":CONG,"p_notification_id":notice_ids["admin"]},who=helper_token) is False
        assert rpc("mark_notification_read",{"p_congregation_id":CONG,"p_notification_id":notice_ids["admin"]}) is True
        wait_for("admin","notifications",notice_ids["admin"],"UPDATE",before["admin"])
        print("PASS: R3.2 real notification INSERT/UPDATE, recipient history and mark-read isolation",flush=True)
        people=[{"name":"R21 synthetic passenger","category":"ADULT","day_ids":[DAY],
                 "allocations":[{"event_day_id":DAY,"amount_cents":10000}]}]
        group=rpc("create_passage_group",{"p_event_id":EVENT,"p_buyer_name":"R21 synthetic buyer",
              "p_paid_cents":10000,"p_payment_method":"PIX","p_passengers":people})
        assert group["success"]
        passage=group["passage_id"]
        passenger=sql(f"SELECT id FROM public.event_passengers WHERE event_id='{EVENT}'")
        payment=sql(f"SELECT id FROM public.payments WHERE passage_id='{passage}'")
        allocation_params={"p_passenger_id":passenger,"p_event_day_id":DAY,
                           "p_vehicle_id":BUS,"p_stop_id":None}
        rpc("allocate_passenger_for_day",allocation_params,rejected="STOP_REQUIRED_FOR_VEHICLE")
        assert sql(f"SELECT count(*) FROM public.passenger_allocations a JOIN public.passenger_days d ON d.id=a.passenger_day_id WHERE d.event_passenger_id='{passenger}'")=="0", "rejected allocation mutated data"
        allocation_params["p_stop_id"]=PICKUP
        allocation=rpc("allocate_passenger_for_day",allocation_params)["allocation_id"]
        assert sql(f"SELECT count(*) FROM public.passenger_allocations WHERE id='{allocation}' AND stop_id='{PICKUP}'")=="1"
        print("PASS: R2.1-F3 STOP_REQUIRED_FOR_VEHICLE reproduced; valid pickup allocation succeeded",flush=True)
        assert rpc("set_checkin_outcome",{"p_allocation_id":allocation,"p_trip_direction":"OUTBOUND",
            "p_outcome":"ATTENDED","p_confirm_early":True})["success"]
        check=sql(f"SELECT id FROM public.check_ins WHERE passenger_allocation_id='{allocation}'")
        rows={"events":EVENT,"event_days":DAY,"vehicles":BUS,"vehicle_stops":STOP,
              "event_passengers":passenger,"passenger_allocations":allocation,"check_ins":check,
              "passages":passage,"payments":payment,"notifications":notice_ids["admin"]}
        allowed={"admin":FINANCE|{"notifications"},"helper":FINANCE|{"notifications"},
                 "captain":OPERATIONS|{"notifications"},"member":METADATA,"external":set(),
                 "anon":set(),"anon-public":set(),"admin-public":set(),"filtered":{"vehicles"}}
        for name,tables in allowed.items():
            for table in tables:
                wait_for(name,table,notice_ids[name] if table=="notifications" else rows[table],start=before[name])
        # Mutate protected data with real committed UPDATEs as well.
        sql(f"UPDATE public.payments SET notes='R21 protected update' WHERE id='{payment}';"
            f"UPDATE public.event_passengers SET full_name_snapshot='R21 updated passenger' WHERE id='{passenger}';")
        for name in ("admin","helper"):
            wait_for(name,"payments",payment,"UPDATE",before[name],"notes","R21 protected update")
        for name in ("admin","helper","captain"):
            wait_for(name,"event_passengers",passenger,"UPDATE",before[name],
                     "full_name_snapshot","R21 updated passenger")
        # Bound the negative checks by a later, positively observed change.
        barrier_sequence=0
        def barrier():
            nonlocal barrier_sequence
            barrier_sequence+=1
            marker=f"R21 barrier {barrier_sequence}"
            marks={n:len(c.snapshot()) for n,c in clients.items()}
            sql(f"UPDATE public.events SET theme='{marker}' WHERE id IN ('{EVENT}','{EXT_EVENT}');"
                f"UPDATE public.vehicles SET name='{marker}' WHERE id='{BUS}';")
            for name in ("admin","helper","captain","member"):
                wait_for(name,"events",EVENT,"UPDATE",marks[name],"theme",marker)
            wait_for("external","events",EXT_EVENT,"UPDATE",marks["external"],"theme",marker)
            wait_for("filtered","vehicles",BUS,"UPDATE",marks["filtered"],"name",marker)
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
                if table=="notifications":
                    record=e.get("record") or {}
                    assert record.get("recipient_user_id")==accounts[name][0], "cross-recipient CDC leak"
                    assert record.get("congregation_id")==CONG, "cross-environment notification leak"
                    assert name!="captain" or record.get("audience")!="FINANCE", "finance notification leaked to captain"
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
            f"DELETE FROM public.notifications WHERE id='{notice_ids['admin']}';")
        barrier()
        for name,sub in clients.items():
            assert all(e.get("type")!="DELETE" for e in sub.snapshot()[marks[name]:]),f"{name}: DELETE payload leaked"
        assert sql(f"SELECT count(*) FROM public.vehicle_stops WHERE id='{STOP}'")=="0"
        assert sql(f"SELECT count(*) FROM public.notifications WHERE id='{notice_ids['admin']}'")=="0"
        print("PASS: R2.1 committed deletes produce no WebSocket DELETE payload")
        # Already-open helper JWT: a committed revocation must prevent later
        # raw financial/operational frames. Existing congregation metadata
        # remains readable, exactly as R1 permits.
        assert rpc("revoke_event_access",{"p_assignment_id":HELPER_ASSIGN})["success"]
        revoked_notice=sql(f"SELECT id FROM public.notifications WHERE recipient_user_id='{helper}' AND type='ACCESS_REVOKED'")
        assert revoked_notice
        wait_for("helper","notifications",revoked_notice,"INSERT")
        assert request(key,"/rest/v1/notifications?select=id&event_id=eq."+EVENT,token=helper_token)==[]
        marks={n:len(c.snapshot()) for n,c in clients.items()}
        sql(f"""BEGIN;
          SET LOCAL ROLE authenticated;
          SET LOCAL request.jwt.claim.sub='{admin}';
          SET LOCAL request.jwt.claims='{{"sub":"{admin}","role":"authenticated"}}';
          UPDATE public.events SET theme='R32 post revoke' WHERE id='{EVENT}';
          COMMIT;""")
        after_notice=sql(f"SELECT id FROM public.notifications WHERE event_id='{EVENT}' AND type='EVENT_UPDATED' AND recipient_user_id='{admin}'")
        wait_for("admin","notifications",after_notice,"INSERT",marks["admin"])
        sql(f"UPDATE public.payments SET notes='R21 after revoke' WHERE id='{payment}';"
            f"UPDATE public.event_passengers SET full_name_snapshot='R21 after revoke' WHERE id='{passenger}';"
            f"UPDATE public.vehicles SET name='R21 after revoke' WHERE id='{BUS}';")
        wait_for("admin","payments",payment,"UPDATE",marks["admin"],"notes","R21 after revoke")
        wait_for("captain","event_passengers",passenger,"UPDATE",marks["captain"],
                 "full_name_snapshot","R21 after revoke")
        barrier()
        assert all(e.get("table") in METADATA for e in clients["helper"].snapshot()[marks["helper"]:]),"revoked helper received protected payload"
        print("PASS: R2.1 committed revocation blocks later protected WebSocket frames with original JWT")
        for sub in clients.values():
            sub.check()
        # Observe a heartbeat after the last write on all rejected sockets.
        # This is not a substitute for the preceding positive CDC barriers.
        mark=time.monotonic()
        until=mark+20
        while time.monotonic()<until:
            for name in BLOCKED:
                clients[name].check()
            if all(clients[name].last_heartbeat_reply>mark for name in BLOCKED):
                break
            time.sleep(.1)
        else:
            raise AssertionError("rejected socket heartbeat not observed after last write")
        for name in BLOCKED:
            sub=clients[name]
            assert not sub.snapshot() and not sub.denials, f"{name}: rejected socket received activity"
            assert sub.frame_counts["postgres_changes"]==0, f"{name}: rejected socket received CDC"
        print("PASS: R2.1-F3 rejected sockets stayed live without CDC or activity metadata through final barrier",flush=True)
        anon=clients["anon"]
        assert not anon.snapshot(), "anonymous row payload received"
        # No raw payload or identifier is printed. A strictly validated 401
        # is a denial of row access, NOT a guarantee of no activity leakage.
        with anon.lock:
            denial_count=sum(anon.denials.values())
            denial_tables=len({t for t,_ in anon.denials})
            timestamp_count=anon.denial_timestamps
        print("PASS: R2.1-F2 no anonymous row values, primary keys or column metadata in observed CDC frames",flush=True)
        print(f"R2.1-F2 anonymous activity diagnostics: rowless_401={denial_count}, tables={denial_tables}, commit_timestamps={timestamp_count}",flush=True)
        assert denial_count==0, "anonymous CDC activity metadata disclosed via rowless 401 frames"
        print("PASS: R2.1-F2 no anonymous CDC activity metadata",flush=True)
    print("PASS: R2.1 transport security, live WebSockets and server-side publication boundary")


if __name__=="__main__":
    main()
