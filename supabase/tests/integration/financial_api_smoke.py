"""Exercise actual Auth + PostgREST contracts used by the remote Flutter UI.

Runs only in the disposable Actions stack. No remote URL or production key
is accepted. Tokens/passwords are never printed.
"""
import json
import base64
import os
from pathlib import Path
import re
import secrets
import subprocess
import urllib.error
import urllib.parse
import urllib.request

BASE = "http://127.0.0.1:54321"
DSN = "postgresql://postgres:postgres@127.0.0.1:54322/postgres"
ROOT = Path(__file__).resolve().parents[3]
PREFIX = "e1350000-0000-4000-8000-"
EVENT = PREFIX + "000000000004"
DAY = PREFIX + "000000000005"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())


def local_key():
    proc = subprocess.run(["supabase", "status", "-o", "env"], check=True,
                          capture_output=True, text=True)
    env = {}
    for line in proc.stdout.splitlines():
        match = re.fullmatch(r'([A-Z_]+)=(?:"([^"]*)"|([^\s]+))', line.strip())
        if match:
            env[match[1]] = match[2] if match[2] is not None else match[3]
    assert env.get("API_URL") == BASE, "unexpected local API address"
    key = env.get("ANON_KEY") or env.get("PUBLISHABLE_KEY")
    assert key, "local API key missing"
    return key


def request(key, path, *, token=None, payload=None, rejected=None):
    headers = {"apikey": key, "Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request(BASE + path, headers=headers, data=data)
    try:
        with OPENER.open(req, timeout=30) as response:
            body = json.loads(response.read())
    except urllib.error.HTTPError as exc:
        try:
            body = json.loads(exc.read())
        except ValueError:
            raise AssertionError(f"{path.split('?')[0]} HTTP {exc.code}") from None
        if rejected is not None:
            assert body.get("message") == rejected and body.get("code") == "P0001", (
                f"unexpected rejection at {path.split('?')[0]}: HTTP {exc.code}"
            )
            return None
        raise AssertionError(f"{path.split('?')[0]} HTTP {exc.code}, code={body.get('code')}") from None
    assert rejected is None, "unauthorized operation unexpectedly succeeded"
    return body


def signup(key, email):
    password = secrets.token_urlsafe(30)
    auth = request(key, "/auth/v1/signup",
                   payload={"email": email, "password": password})
    if not auth.get("access_token"):
        auth = request(key, "/auth/v1/token?grant_type=password",
                       payload={"email": email, "password": password})
    user_id = auth["user"]["id"]
    assert re.fullmatch(r"[0-9a-f-]{36}", user_id)
    return user_id, auth["access_token"]


def main():
    key = local_key()
    admin, admin_token = signup(key, "admin35@example.test")
    helper, helper_token = signup(key, "helper35@example.test")
    fixture = (ROOT / "supabase/tests/concurrency/e1b4_fixture.inc").read_text()
    fixture = fixture[fixture.index("INSERT INTO public.profiles"):]
    fixture = fixture.replace("e1340000", "e1350000").replace("admin34@", "admin35@").replace("helper34@", "helper35@").replace("'E134'", "'E135'")
    fixture = fixture.replace(PREFIX + "000000000001", admin).replace(PREFIX + "000000000002", helper)
    subprocess.run(["psql", DSN, "-v", "ON_ERROR_STOP=1", "-q"],
                   input=fixture, text=True, check=True, capture_output=True)
    def rpc(name, payload, token=admin_token, rejected=None):
        return request(key, "/rest/v1/rpc/" + name, token=token, payload=payload, rejected=rejected)

    create = {
        "p_event_id": EVENT, "p_buyer_name": "API family", "p_paid_cents": 3000,
        "p_payment_method": "PIX",
        "p_passengers": [{"name": "API Passenger", "category": "ADULT",
                          "day_ids": [DAY], "allocations": [{"event_day_id": DAY, "amount_cents": 3000}]}],
        "p_notes": "Initial", "p_confirm_bypass": False,
        "p_registration_date": "2026-12-03", "p_payment_date": "2026-12-04",
        "p_payer_person_id": None, "p_payer_name_snapshot": "Initial payer",
    }
    result = rpc("create_passage_group_detailed", create)
    assert result["success"] is True
    passage_id = result["passage_id"]
    # Read the exact embedded relationship used in Dart, including history.
    select = ("*, passage_passengers(event_passenger_id), "
              "payments(id, amount_cents, payment_method, notes, payment_date, "
              "payer_person_id, payer_name_snapshot, allocations_known, status, "
              "voided_at, void_reason, payment_allocations(amount_cents, "
              "passenger_name_snapshot, event_date_snapshot, "
              "passenger_days(event_passenger_id,event_day_id)))")
    query = "/rest/v1/passages?" + urllib.parse.urlencode({"select": select, "id": "eq." + passage_id})

    def read(token=admin_token):
        rows = request(key, query, token=token)
        assert len(rows) == 1
        return rows[0]

    row = read()
    assert row["registration_date"] == "2026-12-03"
    pax = row["passage_passengers"][0]["event_passenger_id"]
    first = row["payments"][0]
    assert first["status"] == "ACTIVE" and first["amount_cents"] == 3000
    assert first["payment_date"] == "2026-12-04" and first["payer_name_snapshot"] == "Initial payer"
    assert first["allocations_known"] is True
    # Real private Storage round trip using the same authenticated identity.
    image=base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")
    path=f"{EVENT}/{first['id']}/receipt.png"
    endpoint="/storage/v1/object/payment-receipts/"+path
    def storage_call(route,token,method="GET",body=None,deny=False):
        req=urllib.request.Request(BASE+route,data=body,method=method,headers={
          "apikey":key,"Authorization":"Bearer "+token,"Content-Type":"image/png","x-upsert":"false"})
        try:
            with OPENER.open(req,timeout=30) as response: value=response.read()
        except urllib.error.HTTPError as exc:
            assert deny and exc.code in (400,401,403,404),f"unexpected storage HTTP {exc.code}"
            return None
        assert not deny,"unauthorized Storage operation succeeded"
        return value
    storage_call(endpoint,helper_token,"POST",image,deny=True)
    storage_call(endpoint,admin_token,"POST",image)
    metadata_req=urllib.request.Request(BASE+"/rest/v1/payment_receipts",headers={
      "apikey":key,"Authorization":"Bearer "+admin_token,"Content-Type":"application/json","Prefer":"return=representation"},
      data=json.dumps({"payment_id":first["id"],"storage_path":path,"file_name":"receipt.png","mime_type":"image/png","uploaded_by":admin}).encode())
    with OPENER.open(metadata_req,timeout=30) as response:
        assert json.loads(response.read())[0]["storage_path"]==path
    download="/storage/v1/object/authenticated/payment-receipts/"+path
    assert storage_call(download,helper_token)==image
    outsider,outsider_token=signup(key,"receipt-outsider35@example.test")
    storage_call(download,outsider_token,deny=True)
    metadata="/rest/v1/payment_receipts?"+urllib.parse.urlencode({"payment_id":"eq."+first["id"]})
    assert len(request(key,metadata,token=helper_token))==1
    assert not request(key,metadata,token=outsider_token)
    print("PASS: private receipt upload and financial-role download")
    allocation = first["payment_allocations"][0]
    assert allocation["amount_cents"] == 3000
    assert allocation["passenger_name_snapshot"] == "API Passenger"
    assert allocation["event_date_snapshot"] == "2027-07-10"
    assert allocation["passenger_days"] == {"event_passenger_id": pax, "event_day_id": DAY}

    payment = {
        "p_passage_id": passage_id, "p_amount_cents": 4000, "p_payment_method": "CASH",
        "p_notes": "Second", "p_payment_date": "2026-12-04", "p_payer_person_id": None,
        "p_payer_name_snapshot": "Second payer", "p_allocations_known": True, "p_allocations": [],
    }
    rpc("record_payment", payment, token=helper_token, rejected="PERMISSION_DENIED")
    second = rpc("record_payment", payment)
    assert second["success"] is True and second["allocations_count"] == 0 and second["allocations_known"] is True
    second_id = second["payment_id"]
    reconcile = {"p_payment_id": second_id,
                 "p_allocations": [{"passenger_id": pax, "event_day_id": DAY, "amount_cents": 4000}]}
    rpc("reconcile_payment_allocations", reconcile, token=helper_token, rejected="PERMISSION_DENIED")
    result = rpc("reconcile_payment_allocations", reconcile)
    assert result["success"] is True and result["allocations_count"] == 1
    void = {"p_payment_id": first["id"], "p_reason": "API correction"}
    rpc("void_payment", void, token=helper_token, rejected="PERMISSION_DENIED")
    result = rpc("void_payment", void)
    assert result["success"] is True and result["status"] == "VOIDED"
    # Try the Storage API deletion route with the financial administrator token.
    # Storage may return an empty result rather than a permission error.
    deletion=urllib.request.Request(BASE+"/storage/v1/object/payment-receipts",
      headers={"apikey":key,"Authorization":"Bearer "+admin_token,"Content-Type":"application/json"},
      data=json.dumps({"prefixes":[path]}).encode(),method="DELETE")
    try:
        with OPENER.open(deletion,timeout=30) as response:
            response.read()
    except urllib.error.HTTPError as exc:
        assert exc.code in (400,401,403,404),f"unexpected delete HTTP {exc.code}"
    assert storage_call(download,admin_token)==image
    assert storage_call(download,helper_token)==image
    assert len(request(key,metadata,token=helper_token))==1
    for token in (admin_token, helper_token):
        records = read(token)["payments"]
        assert len(records) == 2
        by_id = {r["id"]: r for r in records}
        assert sum(r["amount_cents"] for r in records if r["status"] == "ACTIVE") == 4000
        assert by_id[first["id"]]["status"] == "VOIDED"
        assert by_id[first["id"]]["void_reason"] == "API correction"
        assert by_id[first["id"]]["voided_at"]
        assert by_id[first["id"]]["payment_allocations"][0]["amount_cents"] == 3000
        assert by_id[second_id]["payment_allocations"][0]["amount_cents"] == 4000
        assert by_id[second_id]["payment_allocations"][0]["passenger_days"] == {"event_passenger_id": pax, "event_day_id": DAY}
    print("PASS: local Auth + PostgREST create, read, record, reconcile, void and helper read-only contracts")


if __name__ == "__main__":
    main()
