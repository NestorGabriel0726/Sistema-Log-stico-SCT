"""Full Storage API matrix with M84 active on localhost Kong."""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import uuid
import urllib.error
import urllib.parse
import urllib.request

PNG = (
    b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01"
    b"\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\rIDATx\x9cc\x00\x01"
    b"\x00\x00\x05\x00\x01\r\n-\xdb\x00\x00\x00\x00IEND\xaeB`\x82"
)

EVENT = "e6128400-0000-4000-8000-000000000010"
PAY_A = "e6128400-0000-4000-8000-000000000020"
PAY_B = "e6128400-0000-4000-8000-000000000021"
HELPER_ASSIGN = "e6128400-0000-4000-8000-000000000031"


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _base() -> str:
    url = os.environ["SCT_M84_AUTH_URL"].rstrip("/")
    host = (urllib.parse.urlparse(url).hostname or "").lower()
    if host not in ("127.0.0.1", "localhost"):
        sys.exit("REFUSING_NON_LOCAL_STORAGE")
    return url


def _assert_m84_active() -> None:
    name = os.environ["SCT_M84_DB_CONTAINER"]
    proc = subprocess.run(
        [
            "docker",
            "exec",
            name,
            "psql",
            "-U",
            "supabase_admin",
            "-d",
            "postgres",
            "-v",
            "ON_ERROR_STOP=1",
            "-Atc",
            "SELECT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'sct_reject_revoked_session')",
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )
    if proc.returncode != 0 or proc.stdout.strip() != "t":
        sys.exit("ASSERT_FAIL:M84_NOT_ACTIVE_FOR_STORAGE")


def _call(method: str, path: str, token: str, body: bytes | None = None, content_type: str | None = "application/json"):
    headers = {"apikey": os.environ["SCT_M84_ANON_KEY"], "Authorization": f"Bearer {token}"}
    if content_type:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(_base() + path, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=45) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read()


def _login(email: str, password: str) -> str:
    payload = json.dumps({"email": email, "password": password}).encode()
    status, body = _call(
        "POST",
        "/auth/v1/token?grant_type=password",
        os.environ["SCT_M84_ANON_KEY"],
        payload,
    )
    if status != 200:
        sys.exit(f"ASSERT_FAIL:login_{email}_{status}")
    return json.loads(body)["access_token"]


def _auth_denied(status: int) -> bool:
    return status in (400, 401, 403)


def _upload(token: str, path: str) -> None:
    status, _ = _call("POST", f"/storage/v1/object/payment-receipts/{path}", token, PNG, "image/png")
    if status not in (200, 201):
        sys.exit(f"ASSERT_FAIL:upload_{path}_{status}")


def _download_ok(token: str, path: str) -> None:
    status, body = _call("GET", f"/storage/v1/object/payment-receipts/{path}", token, content_type=None)
    if status != 200 or _sha(body) != _sha(PNG):
        sys.exit(f"ASSERT_FAIL:download_{path}_{status}")


def _expect_denied(token: str, method: str, path: str) -> None:
    if method == "GET":
        status, _ = _call("GET", f"/storage/v1/object/payment-receipts/{path}", token, content_type=None)
    else:
        status, _ = _call("POST", f"/storage/v1/object/payment-receipts/{path}", token, PNG, "image/png")
    if not _auth_denied(status) or status >= 500:
        sys.exit(f"ASSERT_FAIL:expected_auth_denial_{method}_{path}_got_{status}")


def _sql(sql: str) -> None:
    name = os.environ["SCT_M84_DB_CONTAINER"]
    proc = subprocess.run(
        [
            "docker",
            "exec",
            name,
            "psql",
            "-U",
            "supabase_admin",
            "-d",
            "postgres",
            "-v",
            "ON_ERROR_STOP=1",
            "-Atc",
            sql,
        ],
        capture_output=True,
        text=True,
        timeout=30,
    )
    if proc.returncode != 0:
        sys.exit(f"ASSERT_FAIL:sql:{proc.stderr[:120]}")


def _logout(access_token: str) -> None:
    status, _ = _call("POST", "/auth/v1/logout?scope=global", access_token, b"{}")
    if status != 204:
        sys.exit(f"ASSERT_FAIL:logout_{status}")


def _gc_roundtrip(path: str) -> None:
    _sql(f"SELECT sct_receipt_gc_private.claim('{path}')")
    _sql(f"SELECT sct_receipt_gc_private.ready('{path}')::int")
    _sql(f"SELECT sct_receipt_gc_private.complete('{path}')::int")


def main() -> None:
    pw = os.environ["SCT_M84_INTEGRATED_PASSWORD"]
    _assert_m84_active()
    suffix = uuid.uuid4().hex[:12]
    path_admin = f"{EVENT}/{PAY_A}/m84-admin-{suffix}.png"
    path_coord = f"{EVENT}/{PAY_B}/m84-coord-{suffix}.png"
    path_denied_write = f"{EVENT}/{PAY_B}/m84-denied-write-{suffix}.png"

    admin = _login("m84-admin@example.com", pw)
    coord = _login("m84-coordinator@example.com", pw)
    helper = _login("m84-helper@example.com", pw)
    captain = _login("m84-captain@example.com", pw)
    cap_asst = _login("m84-captain_assistant@example.com", pw)
    outsider = _login("m84-external@example.com", pw)

    _upload(admin, path_admin)
    _upload(coord, path_coord)
    _download_ok(helper, path_admin)
    _expect_denied(helper, "POST", path_denied_write)
    _expect_denied(captain, "GET", path_admin)
    _expect_denied(captain, "POST", path_denied_write)
    _expect_denied(cap_asst, "GET", path_admin)
    _expect_denied(cap_asst, "POST", path_denied_write)
    _expect_denied(outsider, "GET", path_admin)
    _expect_denied(outsider, "POST", path_denied_write)
    anon_status, _ = _call(
        "GET",
        f"/storage/v1/object/payment-receipts/{path_admin}",
        os.environ["SCT_M84_ANON_KEY"],
        content_type=None,
    )
    if not _auth_denied(anon_status):
        sys.exit(f"ASSERT_FAIL:anon_read_{anon_status}")

    _sql(f"UPDATE public.access_assignments SET revoked_at = now() WHERE id = '{HELPER_ASSIGN}'")
    _expect_denied(helper, "GET", path_admin)
    _sql(f"UPDATE public.access_assignments SET revoked_at = NULL WHERE id = '{HELPER_ASSIGN}'")
    helper_live = _login("m84-helper@example.com", pw)
    _download_ok(helper_live, path_admin)

    revoked = _login("m84-coordinator@example.com", pw)
    _upload(revoked, f"{EVENT}/{PAY_B}/m84-pre-revoke-{suffix}.png")
    _logout(revoked)
    _expect_denied(revoked, "GET", path_admin)
    _expect_denied(revoked, "POST", f"{EVENT}/{PAY_A}/m84-revoked-upload-{suffix}.png")

    _gc_roundtrip(path_admin)
    print(json.dumps({"storage": "matrix_ok", "suffix": suffix}))


if __name__ == "__main__":
    main()