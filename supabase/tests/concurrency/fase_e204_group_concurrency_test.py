"""E.2: exercise public group RPCs in real concurrent authenticated sessions."""
import json
from pathlib import Path
from fase_e1b31_financial_rpcs_concurrency_test import race, sql

PREFIX = "e2040000-0000-4000-8000-"
ADMIN, _, _, EVENT, DAY, _, BUS = [PREFIX + f"{n:012}" for n in range(1, 8)]
TARGET = PREFIX + "000000000009"
AUTH = f"""SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='{ADMIN}';
SET LOCAL request.jwt.claims='{{"sub":"{ADMIN}","role":"authenticated"}}';
SET LOCAL statement_timeout='20s';"""


def main():
    fixture = Path(__file__).with_name("e203_fixture.inc").read_text(encoding="utf-8")
    sql(fixture.replace("e2030000", "e2040000").replace("admin203@", "admin204@").replace("helper203@", "helper204@"))
    sql(f"""UPDATE public.vehicles SET local_capacity=1 WHERE id='{BUS}';
        INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
        VALUES ('{TARGET}','{EVENT}','Target','BUS',40,1,'ACTIVE');""")

    def family(label):
        people = [
            {"id": "guardian", "name": f"Guardian {label}", "category": "ADULT",
             "day_ids": [DAY], "allocations": [{"event_day_id": DAY, "amount_cents": 10000}]},
            {"name": f"Child {label}", "category": "COLO", "birth_date": "2026-01-01",
             "document_type": "CPF", "document_number": f"204{label}", "responsible_passenger_id": "guardian",
             "day_ids": [DAY]},
        ]
        passage = sql(f"{AUTH} SELECT (public.create_passage_group('{EVENT}','Family {label}',10000,'PIX','{json.dumps(people)}'))->>'passage_id'")
        def pax(name):
            return sql(f"""SELECT ep.id FROM public.event_passengers ep JOIN public.passage_passengers pp
             ON pp.event_passenger_id=ep.id WHERE pp.passage_id='{passage}' AND ep.full_name_snapshot='{name} {label}'""")
        return passage, pax("Guardian"), pax("Child")

    def allocate(pax, bus=BUS):
        return f"public.allocate_passenger_for_day('{pax}','{DAY}','{bus}',NULL)"

    def execute(expr, field="success"):
        return sql(f"{AUTH} SELECT ({expr})->>'{field}'")

    def ids_for(passage):
        return json.loads(sql(f"""SELECT coalesce(json_agg(a.id ORDER BY a.id),'[]'::json)
           FROM public.passenger_allocations a JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
           JOIN public.passage_passengers pp ON pp.event_passenger_id=pd.event_passenger_id
           WHERE pp.passage_id='{passage}' AND a.status='ACTIVE'"""))

    def array(ids):
        return "ARRAY[" + ",".join(f"'{i}'::uuid" for i in ids) + "]"

    def move(ids, target):
        return f"public.relocate_travel_group({array(ids)},'{target}',NULL)"

    def desist(ids):
        return f"public.mark_travel_group_desisted({array(ids)},'Test')"

    def single(a):
        return f"public.mark_passenger_desisted('{a}','Test')"

    def state(passage, vehicle, active, moved, desisted):
        actual = json.loads(sql(f"""SELECT json_build_array(
          count(*) FILTER(WHERE a.status='ACTIVE' AND a.vehicle_id='{vehicle}'),
          count(*) FILTER(WHERE a.status='ACTIVE'),
          count(*) FILTER(WHERE a.status='RELOCATED'),
          count(*) FILTER(WHERE a.status='DESISTED'))
          FROM public.passenger_allocations a JOIN public.passenger_days pd ON pd.id=a.passenger_day_id
          JOIN public.passage_passengers pp ON pp.event_passenger_id=pd.event_passenger_id
          WHERE pp.passage_id='{passage}'"""))
        assert actual == [active, active, moved, desisted], actual
        assert sql(f"SELECT total_paid_cents FROM public.passage_financial_summary WHERE passage_id='{passage}'") == "10000"

    p1,g1,c1 = family("1")
    a1 = execute(allocate(g1),"allocation_id")
    race("allocate child / guardian desist",allocate(c1),single(a1),
         "TRAVEL_GROUP_CONFIRMATION_REQUIRED",auth=AUTH)
    state(p1,BUS,2,0,0)
    group = ids_for(p1)
    payment = sql(f"SELECT id FROM public.payments WHERE passage_id='{p1}'")
    race("family move / payment void",move(group,TARGET),f"public.void_payment('{payment}','test')",
         "ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE",auth=AUTH)
    state(p1,TARGET,2,2,0)
    group = ids_for(p1)
    race("family desist / family move",desist(group),move(group,BUS),
         "ALLOCATION_NOT_FOUND_OR_INACTIVE",auth=AUTH)
    state(p1,TARGET,0,2,2)

    p2,g2,c2 = family("2")
    a2 = execute(allocate(g2),"allocation_id")
    race("guardian desist / child allocation",single(a2),allocate(c2),
         "COLO_REQUIRES_RESPONSIBLE_ALLOCATION",auth=AUTH)
    state(p2,BUS,0,0,1)

    # Two independent paid adults compete for the last seat of the same bus.
    def adult(label):
        people = [{"name":f"Seat {label}","category":"ADULT","day_ids":[DAY],
                   "allocations":[{"event_day_id":DAY,"amount_cents":10000}]}]
        passage=execute(f"public.create_passage_group('{EVENT}','Seat {label}',10000,'PIX','{json.dumps(people)}')","passage_id")
        return passage,sql(f"SELECT event_passenger_id FROM public.passage_passengers WHERE passage_id='{passage}'")
    p3,g3=adult("A")
    p4,g4=adult("B")
    race("last seat",allocate(g3),allocate(g4),"VEHICLE_FULL",auth=AUTH)
    state(p3,BUS,1,0,0)
    state(p4,BUS,0,0,0)
    # Check-in must follow the same root locks as group movement. Preserve
    # history on the old allocation instead of copying it to the new vehicle.
    active=ids_for(p3)
    old=active[0]
    def checkin(a):
        return f"public.set_checkin_outcome('{a}','OUTBOUND','ATTENDED',true)"
    race("check-in / relocate",checkin(old),move(active,TARGET),auth=AUTH)
    assert sql(f"SELECT count(*) FROM public.check_ins WHERE passenger_allocation_id='{old}'")=="1"
    state(p3,TARGET,1,1,0)
    active=ids_for(p3)
    race("relocate / stale check-in",move(active,BUS),checkin(active[0]),
         "ALLOCATION_NOT_FOUND_OR_INACTIVE",auth=AUTH)
    state(p3,BUS,1,2,0)
    assert sql(f"SELECT count(*) FROM public.check_ins WHERE passenger_allocation_id='{active[0]}'")=="0"
    old=ids_for(p3)[0]
    sub=execute(allocate(g4,TARGET),"allocation_id")
    transfer=f"public.substitute_with_relocation('{old}','{g4}',{array([sub])},NULL)"
    race("transfer substitute / stale source desist",transfer,single(sub),
         "ALLOCATION_NOT_FOUND_OR_INACTIVE",auth=AUTH)
    state(p3,BUS,0,2,1)
    state(p4,BUS,1,1,0)
    assert sql(f"SELECT count(*) FROM public.passenger_allocations WHERE replacement_from_allocation_id='{old}' AND status='ACTIVE'")=="1"
    print("8 authenticated operational group concurrency scenarios passed")
    # Run the independent R1.3 suite in the same disposable CI stack.
    from r1_3_revocation_concurrency_test import main as revocation_concurrency
    revocation_concurrency()


if __name__ == "__main__":
    main()
