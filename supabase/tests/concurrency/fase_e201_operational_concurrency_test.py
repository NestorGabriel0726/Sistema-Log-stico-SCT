"""E.2.1: real lock contention between stop update, relocation and desist."""
import json
from pathlib import Path
from fase_e1b31_financial_rpcs_concurrency_test import race, sql

PREFIX = "e2020000-0000-4000-8000-"
ADMIN, _, _, EVENT, DAY, _, VEHICLE = [PREFIX + f"{n:012}" for n in range(1, 8)]
TARGET = PREFIX + "000000000009"
STOP1, STOP2 = [PREFIX + f"{n:012}" for n in (11, 12)]
AUTH = f"""SET LOCAL ROLE service_role;
SET LOCAL request.jwt.claim.sub='{ADMIN}';
SET LOCAL request.jwt.claims='{{"sub":"{ADMIN}","role":"authenticated"}}';
SET LOCAL statement_timeout='20s';"""


def main():
    fixture = Path(__file__).with_name("e201_fixture.inc").read_text(encoding="utf-8")
    sql(fixture.replace("e2010000", "e2020000").replace("admin201@", "admin202@").replace("helper201@", "helper202@"))
    sql(f"""INSERT INTO public.vehicles(id,event_id,name,type,physical_capacity,local_capacity,status)
        VALUES ('{TARGET}','{EVENT}','Target','BUS',40,40,'ACTIVE');
        INSERT INTO public.vehicle_stops(id,vehicle_id,name,sequence)
        VALUES ('{STOP1}','{VEHICLE}','Original',1),('{STOP2}','{TARGET}','Destination',1);""")
    people = [{"name": n, "category": "ADULT", "day_ids": [DAY],
               "allocations": [{"event_day_id": DAY, "amount_cents": 10000}]}
              for n in ("First", "Second")]
    passage = sql(f"{AUTH} SELECT (public.create_passage_group('{EVENT}','Operational family',20000,'PIX','{json.dumps(people)}'))->>'passage_id'")
    def day(name):
        return sql(f"""SELECT pd.id FROM public.passenger_days pd JOIN public.event_passengers ep ON ep.id=pd.event_passenger_id
          JOIN public.passage_passengers pp ON pp.event_passenger_id=ep.id WHERE pp.passage_id='{passage}' AND ep.full_name_snapshot='{name}'""")
    d1, d2 = [day(n) for n in ("First", "Second")]
    a1, a2 = [sql(f"{AUTH} SELECT (public.allocate_passenger('{d}','{VEHICLE}',NULL))->>'allocation_id'") for d in (d1,d2)]
    def stop(a):
        return f"public.update_allocation_stop('{a}','{STOP1}')"
    def move(a):
        return f"public.relocate_passenger('{a}','{TARGET}','{STOP2}')"
    def desist(a):
        return f"public.mark_passenger_desisted('{a}','Test')"
    race("stop / relocate", stop(a1), move(a1), auth=AUTH)
    assert json.loads(sql(f"SELECT json_build_array(status,stop_id) FROM public.passenger_allocations WHERE id='{a1}'")) == ["RELOCATED", STOP1]
    new_id = sql(f"SELECT relocated_to_allocation_id FROM public.passenger_allocations WHERE id='{a1}'")
    assert json.loads(sql(f"SELECT json_build_array(status,stop_id,vehicle_id) FROM public.passenger_allocations WHERE id='{new_id}'")) == ["ACTIVE", STOP2, TARGET]
    race("desist / stop", desist(a2), stop(a2), "ALLOCATION_NOT_FOUND_OR_INACTIVE", auth=AUTH)
    assert json.loads(sql(f"SELECT json_build_array(status,stop_id) FROM public.passenger_allocations WHERE id='{a2}'")) == ["DESISTED", None]
    assert sql(f"SELECT total_paid_cents FROM public.passage_financial_summary WHERE passage_id='{passage}'") == "20000"
    print("2 operational lock contention scenarios passed")


if __name__ == "__main__":
    main()
