"""Assertive HTTP proof for M84 on a disposable PostgREST/Kong base URL."""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


def _require_local(url: str) -> None:
    parsed = urllib.parse.urlparse(url)
    host = (parsed.hostname or "").lower()
    if host not in ("127.0.0.1", "localhost"):
        raise SystemExit("REFUSING_NON_LOCAL_HTTP_TARGET")


def _b64(data: bytes) -> bytes:
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def _jwt(secret: bytes, payload: dict) -> str:
    header = _b64(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    body = _b64(json.dumps(payload).encode())
    signing = header + b"." + body
    signature = _b64(hmac.new(secret, signing, hashlib.sha256).digest())
    return (signing + b"." + signature).decode()


def _http(method: str, url: str, headers: dict, body: bytes | None = None) -> tuple[int, str]:
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=25) as resp:
            return resp.status, resp.read().decode(errors="replace")
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode(errors="replace")


def _rest_token_call(base: str, method: str, path: str, token: str, body: dict | None = None) -> tuple[int, str]:
    data = None if body is None else json.dumps(body).encode()
    headers = {
        "Authorization": f"Bearer {token}",
        "apikey": os.environ["SCT_M84_ANON_KEY"],
        "Content-Type": "application/json",
    }
    return _http(method, base.rstrip("/") + path, headers, data)


def _assert(cond: bool, message: str) -> None:
    if not cond:
        raise SystemExit(f"ASSERT_FAIL:{message}")


def _assert_revoked(status: int, body: str) -> None:
    _assert(status == 403, f"expected_403_got_{status}")
    _assert("SESSION_REVOKED" in body, "expected_SESSION_REVOKED")


def _assert_ok(status: int) -> None:
    _assert(200 <= status < 300, f"expected_2xx_got_{status}")


def _login_password(auth_base: str, email: str, password: str) -> tuple[str, str]:
    anon = os.environ["SCT_M84_ANON_KEY"]
    payload = json.dumps({"email": email, "password": password}).encode()
    headers = {"apikey": anon, "Content-Type": "application/json"}
    status, body = _http(
        "POST",
        auth_base.rstrip("/") + "/auth/v1/token?grant_type=password",
        headers,
        payload,
    )
    _assert(status == 200, f"password_login_{status}")
    data = json.loads(body)
    token = data["access_token"]
    user_id = data["user"]["id"]
    return token, user_id


def _logout_global(auth_base: str, access_token: str) -> None:
    anon = os.environ["SCT_M84_ANON_KEY"]
    headers = {
        "apikey": anon,
        "Authorization": f"Bearer {access_token}",
        "Content-Type": "application/json",
    }
    status, _ = _http("POST", auth_base.rstrip("/") + "/auth/v1/logout?scope=global", headers, b"{}")
    _assert(status == 204, f"logout_{status}")


def main() -> None:
    rest = os.environ["SCT_M84_URL"]
    _require_local(rest)
    secret = os.environ.get("SCT_M84_JWT_SECRET", "").encode()
    phase = os.environ.get("SCT_M84_PHASE", "synthetic")
    auth_base = os.environ.get("SCT_M84_AUTH_URL", rest.replace(":3000", ":54321"))
    synth_sub = os.environ.get("SCT_M84_SYNTHETIC_SUB", "11111111-1111-4111-8111-111111111111")
    synth_session = os.environ.get("SCT_M84_SYNTHETIC_SESSION", "22222222-2222-4222-8222-222222222222")

    if phase == "synthetic":
        _assert(secret, "missing_SCT_M84_JWT_SECRET")
        now = int(time.time())
        live = _jwt(
            secret,
            {
                "aud": "authenticated",
                "role": "authenticated",
                "sub": synth_sub,
                "session_id": synth_session,
                "exp": now + 600,
            },
        )
        anon = _jwt(secret, {"role": "anon", "exp": now + 600})
        token_file = os.environ["SCT_M84_GOTRUE_TOKEN_FILE"] + ".synthetic"
        if os.environ.get("SCT_M84_SUBPHASE") == "before":
            with open(token_file, "w", encoding="utf-8") as handle:
                handle.write(live)
            s, anon_body = _rest_token_call(rest, "GET", "/congregations?select=id", anon)
            _assert(s in (401, 403) or (s == 200 and anon_body.strip() in ("[]", "")), "anon_unexpected_access")
            s, body = _rest_token_call(rest, "GET", "/congregations?select=id", live)
            _assert_ok(s)
            _assert(any(r.get("id") == "e6128400-0000-4000-8000-000000000008" for r in json.loads(body)), "synthetic_live_member_visible")
            s, _ = _rest_token_call(rest, "POST", "/rpc/get_my_congregations", live, {})
            _assert_ok(s)
        else:
            with open(token_file, encoding="utf-8") as handle:
                live = handle.read().strip()
            _assert(live, "empty_synthetic_token_file")
            s, b = _rest_token_call(rest, "GET", "/congregations?select=id", live)
            _assert_revoked(s, b)
            s, b = _rest_token_call(rest, "POST", "/rpc/get_my_congregations", live, {})
            _assert_revoked(s, b)
            s, b = _rest_token_call(
                rest,
                "PATCH",
                f"/congregations?id=eq.{synth_sub}",
                live,
                {"name": "no"},
            )
            _assert_revoked(s, b)
        print(json.dumps({"phase": phase, "subphase": os.environ.get("SCT_M84_SUBPHASE", "after")}))
        return

    if phase == "gotrue":
        email = os.environ["SCT_M84_TEST_EMAIL"]
        password = os.environ["SCT_M84_TEST_PASSWORD"]
        subphase = os.environ.get("SCT_M84_SUBPHASE", "before")
        token_file = os.environ.get("SCT_M84_GOTRUE_TOKEN_FILE", "")
        if subphase == "before":
            token, _uid = _login_password(auth_base, email, password)
            if token_file:
                with open(token_file, "w", encoding="utf-8") as handle:
                    handle.write(token)
            s, _ = _rest_token_call(rest, "GET", "/congregations?select=id", token)
            _assert_ok(s)
            s, _ = _rest_token_call(rest, "POST", "/rpc/get_my_congregations", token, {})
            _assert_ok(s)
            print(json.dumps({"phase": "gotrue", "subphase": "before", "ok": True}))
            return
        _assert(token_file, "missing_GOTRUE_TOKEN_FILE")
        with open(token_file, encoding="utf-8") as handle:
            held = handle.read().strip()
        _assert(held, "empty_GOTRUE_TOKEN_FILE")
        _logout_global(auth_base, held)
        s, b = _rest_token_call(rest, "GET", "/congregations?select=id", held)
        _assert_revoked(s, b)
        s, b = _rest_token_call(rest, "POST", "/rpc/get_my_congregations", held, {})
        _assert_revoked(s, b)
        print(json.dumps({"phase": "gotrue", "subphase": "after", "ok": True}))
        return

    raise SystemExit(f"unknown_phase:{phase}")


if __name__ == "__main__":
    main()
