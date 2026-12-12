"""R5.3-C5: real RPC contention with the contextual M79 candidate.
Runs exclusively after all historical gates in the disposable local stack.
The runner restores a clean M78 even on failure; no hosted connection.
"""
import json
import os
from pathlib import Path

from fase_e1b31_financial_rpcs_concurrency_test import race, sql

assert os.environ.get("GITHUB_ACTIONS") == "true"
assert os.environ.get("GITHUB_REF") == "refs/heads/sct/r5-integrated"
assert os.environ.get("SCT_R53_DISPOSABLE_CI") == "1"


def scenario(n, capacity):
    # Distinct real fixture identities per case, no destructive data repair.
    prefix = f"e13{n}0000-0000-4000-8000-"
    admin, _, congregation, event, day1, day2, vehicle = [
        prefix + f"{i:012}" for i in range(1, 8)
    ]
    fixture = Path(__file__).with_name("e1b4_fixture.inc").read_text(encoding="utf-8")
    sql(fixture.replace("e1340000", f"e13{n}0000")
        .replace("admin34@", f"r53admin{n}@").replace("helper34@", f"r53helper{n}@"))
    sql(f"UPDATE public.events SET daily_fare_cents=0 WHERE id='{event}'; "
        f"UPDATE public.vehicles SET local_capacity={capacity} WHERE id='{vehicle}'")
    auth = (f"SET LOCAL ROLE authenticated; SET LOCAL request.jwt.claim.sub='{admin}'; "
            f"SET LOCAL request.jwt.claims='{{\"sub\":\"{admin}\",\"role\":\"authenticated\"}}'; "
            "SET LOCAL statement_timeout='20s';")
    def create(buyer, colos):
        items = [{"id": "guardian", "name": buyer + " guardian", "category": "ADULT",
                  "day_ids": [day1]}]
        items += [{"name": name, "category": "COLO", "birth_date": birth,
                   "document_type": "CPF", "document_number": f"R53{n}{i}",
                   "responsible_passenger_id": "guardian", "day_ids": [day1]}
                  for i, (name, birth) in enumerate(colos)]
        return f"public.create_passage_group('{event}','{buyer}',0,'PIX','{json.dumps(items)}')"
    def pax(name):
        return sql(f"SELECT id FROM public.event_passengers WHERE event_id='{event}' "
                   f"AND full_name_snapshot='{name}'")
    def allocate(name):
        return f"public.allocate_passenger_for_day('{pax(name)}','{day1}','{vehicle}',NULL)"
    def event_edit(age=6, start="2027-07-10"):
        return (f"public.update_transport_event('{event}','R53','REGIONAL_CONVENTION',"
                f"'{start}','2027-07-11',0,{age},NULL,NULL,NULL,false,false,'OPEN')")
    def ok(expr):
        assert sql(f"{auth} SELECT ({expr})->>'success'") == "true"
    def state(seats, people, colos, age, count, start="2027-07-10"):
        actual = json.loads(sql(f"""SELECT json_build_array(
          (SELECT active_allocations_count FROM public.vehicle_daily_capacity_summary
            WHERE vehicle_id='{vehicle}' AND event_day_id='{day1}'),
          (SELECT total_people_count FROM public.vehicle_daily_capacity_summary
            WHERE vehicle_id='{vehicle}' AND event_day_id='{day1}'),
          (SELECT colo_allocations_count FROM public.vehicle_daily_capacity_summary
            WHERE vehicle_id='{vehicle}' AND event_day_id='{day1}'),
          (SELECT minimum_paying_age FROM public.events WHERE id='{event}'),
          (SELECT count(*) FROM public.event_passengers WHERE event_id='{event}'),
          (SELECT start_date::text FROM public.events WHERE id='{event}'),
          (SELECT coalesce(sum(total_expected_cents),0) FROM public.passage_financial_summary WHERE event_id='{event}'),
          (SELECT coalesce(sum(total_paid_cents),0) FROM public.passage_financial_summary WHERE event_id='{event}'),
          (SELECT count(*) FROM public.payments p JOIN public.passages g ON g.id=p.passage_id WHERE g.event_id='{event}'),
          (SELECT count(*) FROM public.event_passengers c
            JOIN public.event_passengers r ON r.id=c.responsible_passenger_id
            JOIN public.passage_passengers cp ON cp.event_passenger_id=c.id
            JOIN public.passage_passengers rp ON rp.event_passenger_id=r.id AND rp.passage_id=cp.passage_id
            WHERE c.event_id='{event}' AND c.category='COLO')
        )"""))
        assert actual == [seats, people, colos, age, count, start, 0, 0, 0,
                          max(0, count-1)], "R53 persisted capacity/finance/family mismatch"
        assert seats <= capacity
    return auth, create, allocate, event_edit, ok, state


def main():
    auth, create, allocate, edit, ok, state = scenario(5, 1)
    ok(create("family", [("below", "2021-07-11")]))
    ok(allocate("family guardian"))
    race("R53 threshold first / allocation", edit(5), allocate("below"),
         "VEHICLE_FULL", auth=auth)
    state(1, 1, 0, 5, 2)
    print("PASS: R53 C5 threshold first rejects newly seat-consuming Colo")

    auth, create, allocate, edit, ok, state = scenario(6, 1)
    ok(create("family", [("below", "2021-07-11")]))
    ok(allocate("family guardian"))
    race("R53 allocation first / threshold", allocate("below"), edit(5),
         "CAPACITY_LESS_THAN_OCCUPANCY", auth=auth)
    state(1, 2, 1, 6, 2)
    print("PASS: R53 C5 allocation first rejects incompatible threshold change")

    auth, create, allocate, edit, ok, state = scenario(7, 2)
    ok(create("family", [("equal", "2021-07-10"), ("above", "2020-07-09")]))
    ok(allocate("family guardian"))
    race("R53 paid Colo last seat", allocate("equal"), allocate("above"),
         "VEHICLE_FULL", auth=auth)
    state(2, 2, 1, 6, 3)
    print("PASS: R53 C5 two paid Colos compete for one seat without overbooking")

    auth, create, allocate, edit, ok, state = scenario(8, 1)
    race("R53 date first / newborn registration", edit(start="2027-07-09"),
         create("family", [("newborn", "2027-07-10")]), "R53_INVALID_COLO_CONTEXT", auth=auth)
    state(0, 0, 0, 6, 0, start="2027-07-09")
    print("PASS: R53 C5 date first rejects invalid concurrent registration")

    auth, create, allocate, edit, ok, state = scenario(9, 1)
    race("R53 newborn registration first / date", create("family", [("newborn", "2027-07-10")]),
         edit(start="2027-07-09"), "R53_INVALID_COLO_CONTEXT", auth=auth)
    state(0, 0, 0, 6, 2)
    print("PASS: R53 C5 registration first rejects incompatible date change")


if __name__ == "__main__":
    main()
