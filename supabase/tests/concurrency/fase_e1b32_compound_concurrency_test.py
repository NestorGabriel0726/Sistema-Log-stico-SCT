"""Compound passage and event RPCs against financial writers on the CI stack."""
import json
from pathlib import Path

from fase_e1b31_financial_rpcs_concurrency_test import race, sql

PREFIX = "e1320000-0000-4000-8000-"
ADMIN, _, _, EVENT, DAY1, DAY2, VEHICLE = [PREFIX + f"{n:012}" for n in range(1, 8)]
AUTH = f"""SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub='{ADMIN}';
SET LOCAL request.jwt.claims='{{"sub":"{ADMIN}","role":"authenticated"}}';
SET LOCAL statement_timeout='20s';"""


def main():
    sql(Path(__file__).with_name("e1b32_fixture.inc").read_text(encoding="utf-8"))
    passengers = [{"name": name, "category": "ADULT", "day_ids": [DAY1, DAY2]}
                  for name in ("First", "Second")]
    create = f"public.create_passage_group('{EVENT}','Family',0,'PIX','{json.dumps(passengers)}')"
    passage = sql(f"{AUTH} SELECT ({create})->>'passage_id'")
    for passenger in passengers:
        passenger["id"] = sql(f"""SELECT ep.id FROM public.event_passengers ep
            JOIN public.passage_passengers pp ON pp.event_passenger_id=ep.id
            WHERE pp.passage_id='{passage}' AND ep.full_name_snapshot='{passenger["name"]}'""")
    first = passengers[0]["id"]
    day = sql(f"SELECT id FROM public.passenger_days WHERE event_passenger_id='{first}' AND event_day_id='{DAY1}'")
    alloc = json.dumps([{"passenger_day_id": day, "amount_cents": 10000}])
    record = f"public.record_payment('{passage}',10000,'PIX',NULL,NULL,NULL,NULL,true,'{alloc}')"
    replace = f"public.replace_passenger_days('{first}',ARRAY['{DAY2}'::uuid])"
    race("record / remove day", record, replace, "PASSENGER_DAY_HAS_FINANCIAL_HISTORY", auth=AUTH, sqlstate="23503")
    payment = sql(f"SELECT id FROM public.payments WHERE passage_id='{passage}'")
    reconcile = f"public.reconcile_payment_allocations('{payment}','{alloc}')"
    update = f"public.update_passage_group('{passage}','{EVENT}','Edited','PIX','{json.dumps(passengers)}')"
    race("edit group / reconcile", update, reconcile, auth=AUTH)
    assert sql(f"SELECT buyer_name_snapshot FROM public.passages WHERE id='{passage}'") == "Edited"
    sql(f"""INSERT INTO public.passenger_allocations(id,passenger_day_id,vehicle_id,position,status,assigned_by)
            VALUES(gen_random_uuid(),'{day}','{VEHICLE}',1,'ACTIVE','{ADMIN}')""")
    event = f"""public.update_transport_event('{EVENT}','E132','REGIONAL_CONVENTION','2027-07-10',
            '2027-07-11',11000,6,NULL,NULL,NULL,false,false,'OPEN')"""
    race("reconcile / raise fare", reconcile, event, "ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE", auth=AUTH)
    assert sql(f"SELECT daily_fare_cents FROM public.events WHERE id='{EVENT}'") == "10000"
    second = passengers[1]["id"]
    remove = f"public.remove_passenger_from_passage('{passage}','{second}')"
    race("remove unrelated passenger / void", remove, f"public.void_payment('{payment}','test')",
         "ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE", auth=AUTH)
    assert sql(f"SELECT count(*) FROM public.event_passengers WHERE id='{second}'") == "0"
    result = sql(f"""SELECT json_build_array(p.status, s.total_paid_cents, a.amount_cents,
            seat.status,(SELECT count(*) FROM public.passenger_days WHERE event_passenger_id='{first}'))
            FROM public.payments p JOIN public.passage_financial_summary s USING(passage_id)
            JOIN public.payment_allocations a ON a.payment_id=p.id
            JOIN public.passenger_allocations seat ON seat.passenger_day_id=a.passenger_day_id
            WHERE p.id='{payment}' AND a.passenger_day_id='{day}'""")
    assert json.loads(result) == ["ACTIVE", 10000, 10000, "ACTIVE", 2], result
    print("4 compound RPC concurrency scenarios passed")


if __name__ == "__main__":
    main()
