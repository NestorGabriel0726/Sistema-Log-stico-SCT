"""Realtime on local Kong: private join ok, public join denied (with M84 applied)."""
from __future__ import annotations

import asyncio
import json
import os
import sys
import time
import urllib.parse

try:
    import websockets
except ImportError:
    sys.exit(2)


def _ws_base() -> str:
    url = os.environ["SCT_M84_AUTH_URL"].rstrip("/")
    host = (urllib.parse.urlparse(url).hostname or "").lower()
    if host not in ("127.0.0.1", "localhost"):
        sys.exit("REFUSING_NON_LOCAL_RT")
    key = os.environ["SCT_M84_ANON_KEY"]
    return (
        url.replace("https://", "wss://").replace("http://", "ws://")
        + "/realtime/v1/websocket?apikey="
        + urllib.parse.quote(key, safe="")
        + "&vsn=1.0.0"
    )


async def _join(topic: str, token: str | None) -> dict:
    ref = "42"
    headers = None
    if token:
        headers = {"Authorization": f"Bearer {token}"}
    async with websockets.connect(_ws_base(), extra_headers=headers, open_timeout=20) as ws:
        await ws.send(
            json.dumps(
                {
                    "topic": topic,
                    "event": "phx_join",
                    "payload": {"config": {"broadcast": {"ack": False}}},
                    "ref": ref,
                }
            )
        )
        raw = await asyncio.wait_for(ws.recv(), timeout=15)
    msg = json.loads(raw)
    if str(msg.get("ref")) != ref:
        raise SystemExit(f"ref_mismatch:{msg.get('ref')}")
    return msg


def _jwt_live() -> str:
    import base64
    import hashlib
    import hmac

    secret = os.environ["SCT_M84_JWT_SECRET"].encode()
    now = int(time.time())

    def b64(data: bytes) -> bytes:
        return base64.urlsafe_b64encode(data).rstrip(b"=")

    payload = {
        "aud": "authenticated",
        "role": "authenticated",
        "sub": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        "session_id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
        "exp": now + 600,
    }
    header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    body = b64(json.dumps(payload).encode())
    signing = header + b"." + body
    sig = b64(hmac.new(secret, signing, hashlib.sha256).digest())
    return (signing + b"." + sig).decode()


async def _main() -> None:
    live = _jwt_live()
    priv = await _join("realtime:private:m84-proof", live)
    priv_status = (priv.get("payload") or {}).get("status")
    if priv_status != "ok":
        raise SystemExit(f"private_join_fail:{priv_status}")
    pub = await _join("realtime:public:m84-proof", None)
    pub_status = (pub.get("payload") or {}).get("status")
    if pub_status != "error":
        raise SystemExit(f"public_join_not_denied:{pub_status}")
    print(json.dumps({"private": "ok", "public": "rejected"}))


if __name__ == "__main__":
    asyncio.run(_main())