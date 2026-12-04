"""E.1B.4: real contention between the allocation gate and financial RPCs."""
import json
from pathlib import Path

from fase_e1b31_financial_rpcs_concurrency_test import race, sql

PREFIX = "e1340000-0000-4000-8000-"
ADMIN, _, _, EVENT, DAY1, DAY2, VEHICLE = [PREFIX + f"{n:012}" for n in range(1, 8)]
AUTH = f"""SET LOCAL ROLE service_role;
SET LOCAL request.jwt.claim.sub='{ADMIN}';
SET LOCAL request.jwt.claims='{{"sub":"{ADMIN}","role":"authenticated"}}';
SET LOCAL statement_timeout='20s';"""


def main():
    fixture = Path(__file__).with_name("e1b32_fixture.inc").read_text(encoding="utf-8")
    sql(fixture.replace("e1320000", "e1340000").replace("admin32@", "admin34@").replace("helper32@", "helper34@"))
    people = [{"name": name, "category": "ADULT", "day_ids": [DAY1]}
              for name in ("First gate", "Second gate", "Third gate", "Fourth gate")]
    passage = sql(f"{AUTH} SELECT (public.create_passage_group('{EVENT}','Gate',0,'PIX','{json.dumps(people)}'))->>'passage_id'")
    def day(name):
        return sql(f"""SELECT pd.id FROM public.passenger_days pd JOIN public.event_passengers ep
         ON ep.id=pd.event_passenger_id JOIN public.passage_passengers pp ON pp.event_passenger_id=ep.id
         WHERE pp.passage_id='{passage}' AND ep.full_name_snapshot='{name}'""")
    def record(d):
        payload = json.dumps([{"passenger_day_id": d, "amount_cents": 10000}])
        return f"public.record_payment('{passage}',10000,'PIX',NULL,NULL,NULL,NULL,true,'{payload}')"
    def allocate(d):
        return f"public.allocate_passenger('{d}','{VEHICLE}',NULL)"
    def void(payment):
        return f"public.void_payment('{payment}','test')"
    def state(d, coverage, seats, history):
        actual = sql(f"""SELECT json_build_array(
            (SELECT coalesce(sum(a.amount_cents),0) FROM public.payment_allocations a
             JOIN public.payments p ON p.id=a.payment_id WHERE p.status='ACTIVE' AND a.passenger_day_id='{d}'),
            (SELECT count(*) FROM public.passenger_allocations WHERE status='ACTIVE' AND passenger_day_id='{d}'),
            (SELECT count(*) FROM public.payment_allocations WHERE passenger_day_id='{d}'))""")
        assert json.loads(actual) == [coverage, seats, history], actual
    d1, d2, d3 = [day(n["name"]) for n in people[:3]]
    p1 = sql(f"{AUTH} SELECT ({record(d1)})->>'payment_id'")
    def fare(c):
        return f"""public.update_transport_event('{EVENT}','E134','REGIONAL_CONVENTION',
            '2027-07-10','2027-07-11',{c},6,NULL,NULL,NULL,false,false,'OPEN')"""
    race("raise fare / allocate", fare(11000), allocate(d1),
         "FINANCIAL_COVERAGE_PENDING", auth=AUTH)
    state(d1, 10000, 0, 1)
    assert sql(f"SELECT daily_fare_cents FROM public.events WHERE id='{EVENT}'") == "11000"
    sql(f"{AUTH} SELECT ({fare(10000)})->>'success'")
    race("allocate / void", allocate(d1), void(p1),
         "ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE", auth=AUTH)
    state(d1, 10000, 1, 1)
    p2 = sql(f"{AUTH} SELECT ({record(d2)})->>'payment_id'")
    race("void / allocate", void(p2), allocate(d2),
         "FINANCIAL_COVERAGE_PENDING", auth=AUTH)
    state(d2, 0, 0, 1)
    race("record / allocate", record(d3), allocate(d3), auth=AUTH)
    state(d3, 10000, 1, 1)
    assert sql(f"SELECT total_paid_cents FROM public.passage_financial_summary WHERE passage_id='{passage}'") == "20000"
    # Make a legacy payment available to ensure the new deficit is still rejected.
    sql(f"{AUTH} SELECT public.record_payment('{passage}',1000,'PIX')")
    # A fully funded third day is already active. The second day needs its own payment.
    sql(f"{AUTH} SELECT ({record(d2)})->>'payment_id'")
    race("allocate / raise fare", allocate(d2), fare(11000),
         "ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE", auth=AUTH)
    state(d2, 10000, 1, 2)
    assert sql(f"SELECT daily_fare_cents FROM public.events WHERE id='{EVENT}'") == "10000"
    assert sql(f"SELECT total_paid_cents FROM public.passage_financial_summary WHERE passage_id='{passage}'") == "31000"
    print("5 financial allocation gate concurrency scenarios passed")


if __name__ == "__main__":
    main()
