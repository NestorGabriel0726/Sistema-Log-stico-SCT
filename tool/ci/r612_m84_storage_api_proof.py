"""Storage API matrix with M84 on localhost Kong (requires fixture env)."""
from __future__ import annotations

import hashlib
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

PNG = (
    b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01"
    b"\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\rIDATx\x9cc\x00\x01"
    b"\x00\x00\x05\x00\x01\r\n-\xdb\x00\x00\x00\x00IEND\xaeB`\x82"
)


def _base() -> str:
    url = os.environ["SCT_M84_AUTH_URL"].rstrip("/")
    host = (urllib.parse.urlparse(url).hostname or "").lower()
    if host not in ("127.0.0.1", "localhost"):
        sys.exit("REFUSING_NON_LOCAL_STORAGE")
    return url


def _call(method: str, path: str, token: str, body: bytes | None = None, content_type: str | None = "application/json"):
    headers = {"apikey": os.environ["SCT_M84_ANON_KEY"], "Authorization": f"Bearer {token}"}
    if content_type:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(_base() + path, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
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
        sys.exit(f"login_failed:{status}")
    return json.loads(body)["access_token"]


def main() -> None:
    event = os.environ.get("SCT_M84_EVENT_ID")
    pay_a = os.environ.get("SCT_M84_PAYMENT_A")
    pay_b = os.environ.get("SCT_M84_PAYMENT_B")
    if not all((event, pay_a, pay_b)):
        print(json.dumps({"storage": "skipped", "reason": "fixture_env_missing"}))
        return
    admin = _login(os.environ["SCT_M84_ADMIN_EMAIL"], os.environ["SCT_M84_ADMIN_PASSWORD"])
    helper = _login(os.environ["SCT_M84_HELPER_EMAIL"], os.environ["SCT_M84_HELPER_PASSWORD"])
    outsider = _login(os.environ["SCT_M84_OUTSIDER_EMAIL"], os.environ["SCT_M84_OUTSIDER_PASSWORD"])
    path_a = f"{event}/{pay_a}/m84-admin.png"
    path_b = f"{event}/{pay_b}/m84-coord.png"
    s, _ = _call("POST", f"/storage/v1/object/payment-receipts/{path_a}", admin, PNG, "image/png")
    if s not in (200, 201):
        sys.exit(f"admin_upload_{s}")
    s, _ = _call("POST", f"/storage/v1/object/payment-receipts/{path_b}", admin, PNG, "image/png")
    if s not in (200, 201):
        sys.exit(f"coord_upload_{s}")
    s, body = _call("GET", f"/storage/v1/object/payment-receipts/{path_a}", helper, content_type=None)
    if s != 200 or hashlib.sha256(body).hexdigest() != hashlib.sha256(PNG).hexdigest():
        sys.exit("helper_download_fail")
    s, _ = _call("POST", f"/storage/v1/object/payment-receipts/{path_b}", helper, PNG, "image/png")
    if s in (200, 201):
        sys.exit("helper_write_should_fail")
    s, _ = _call("GET", f"/storage/v1/object/payment-receipts/{path_a}", outsider, content_type=None)
    if s == 200 and body:
        sys.exit("outsider_read_should_fail")
    print(json.dumps({"storage": "matrix_ok"}))


if __name__ == "__main__":
    main()