"""Create disposable Auth users with fixed IDs for M84 integrated proofs."""
from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

# Canonical synthetic HTTP / session IDs (must match r612_m84_session_gate_test.sql).
SYNTH_USER = "11111111-1111-4111-8111-111111111111"
SYNTH_SESSION = "22222222-2222-4222-8222-222222222222"

P = "e6128400-0000-4000-8000-"
IDS = {
    "admin": P + "000000000001",
    "coordinator": P + "000000000002",
    "helper": P + "000000000003",
    "captain": P + "000000000004",
    "captain_assistant": P + "000000000005",
    "external": P + "000000000006",
    "gotrue": P + "000000000007",
    "gc_worker": P + "00000000000a",
}


def _base() -> str:
    url = os.environ["SCT_M84_AUTH_URL"].rstrip("/")
    host = (urllib.parse.urlparse(url).hostname or "").lower()
    if host not in ("127.0.0.1", "localhost"):
        sys.exit("REFUSING_NON_LOCAL_AUTH_SEED")
    return url


def _admin(method: str, path: str, payload: dict) -> dict:
    headers = {
        "apikey": os.environ["SCT_M84_SERVICE_ROLE_KEY"],
        "Authorization": f"Bearer {os.environ['SCT_M84_SERVICE_ROLE_KEY']}",
        "Content-Type": "application/json",
    }
    data = json.dumps(payload).encode()
    req = urllib.request.Request(_base() + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read())
    except urllib.error.HTTPError as exc:
        raise


def _upsert_user(user_id: str, email: str, password: str) -> None:
    body = {
        "id": user_id,
        "email": email,
        "password": password,
        "email_confirm": True,
        "app_metadata": {"provider": "email", "providers": ["email"]},
    }
    try:
        _admin("POST", "/auth/v1/admin/users", body)
    except urllib.error.HTTPError as exc:
        if exc.code not in (409, 422):
            raise SystemExit(f"admin_create_{exc.code}") from exc
        _admin("PUT", f"/auth/v1/admin/users/{user_id}", body)


def main() -> None:
    pw = os.environ["SCT_M84_INTEGRATED_PASSWORD"]
    _upsert_user(SYNTH_USER, "m84-disposable@example.com", pw)
    for role, uid in IDS.items():
        _upsert_user(uid, f"m84-{role}@example.com", pw)
    print(
        json.dumps(
            {
                "synthetic_user": SYNTH_USER,
                "synthetic_session": SYNTH_SESSION,
                "event_id": P + "000000000010",
                "payment_admin": P + "000000000020",
                "payment_coord": P + "000000000021",
                "password_set": True,
            }
        )
    )


if __name__ == "__main__":
    main()