"""HTTP proof for the disposable M84 PostgREST. Prints statuses only."""
import base64
import hashlib
import hmac
import json
import os
import time
import urllib.error
import urllib.request

URL = os.environ["SCT_M84_URL"]
SECRET = os.environ["SCT_M84_JWT_SECRET"].encode()


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def jwt(payload):
    header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    body = b64(json.dumps(payload).encode())
    signing = header + b"." + body
    signature = b64(hmac.new(SECRET, signing, hashlib.sha256).digest())
    return (signing + b"." + signature).decode()


def call(method, path, token, body=None):
    data = None if body is None else json.dumps(body).encode()
    headers = {"Authorization": "Bearer " + token, "apikey": token, "Content-Type": "application/json"}
    req = urllib.request.Request(URL + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            return resp.status
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode(errors="replace")
        if "SESSION_REVOKED" in raw:
            return f"{exc.code}:SESSION_REVOKED"
        return f"{exc.code}:{raw[:80]}"


now = int(time.time())
live = jwt({
    "aud": "authenticated",
    "role": "authenticated",
    "sub": "11111111-1111-4111-8111-111111111111",
    "session_id": "22222222-2222-4222-8222-222222222222",
    "exp": now + 600,
})
anon = jwt({"role": "anon", "exp": now + 600})
phase = os.environ.get("SCT_M84_PHASE", "before")
token = anon if phase == "anon" else live
if phase == "before":
    results = {
        "anon_get": call("GET", "/congregations?select=id", anon),
        "live_get": call("GET", "/congregations?select=id", live),
        "live_rpc": call("POST", "/rpc/get_my_congregations", live, {}),
    }
else:
    results = {
        "revoked_get": call("GET", "/congregations?select=id", token),
        "revoked_post": call("POST", "/rpc/get_my_congregations", token, {}),
        "revoked_patch": call("PATCH", "/congregations?id=eq.11111111-1111-4111-8111-111111111111", token, {"name": "no"}),
    }
print(json.dumps(results))
