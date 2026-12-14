"""Hosted/disposable Realtime: public phx_join must be explicitly denied."""
from __future__ import annotations

import asyncio
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

try:
    import websockets
except ImportError:
    print(json.dumps({"error": "websockets_missing"}))
    sys.exit(2)


def _allowed_host(url: str) -> None:
    host = (urllib.parse.urlparse(url).hostname or "").lower()
    if host in ("127.0.0.1", "localhost"):
        return
    if host.endswith(".supabase.co") and "yrueskoitzobtcqjmjwn" in host:
        return
    raise SystemExit("REFUSING_HTTP_HOST")


def _rest_health_ok(base: str, key: str) -> None:
    url = base.rstrip("/") + "/rest/v1/"
    req = urllib.request.Request(
        url,
        headers={"apikey": key, "Authorization": f"Bearer {key}"},
        method="GET",
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            if resp.status >= 500:
                raise SystemExit("CONNECTIVITY_FAIL:rest_5xx")
    except urllib.error.HTTPError as exc:
        if exc.code in (200, 401, 404, 406):
            return
        if exc.code >= 500:
            raise SystemExit(f"CONNECTIVITY_FAIL:rest_{exc.code}") from exc
        if exc.code == 403:
            return
    except urllib.error.URLError as exc:
        raise SystemExit(f"CONNECTIVITY_FAIL:{exc.reason}") from exc


async def _join_public(ws_url: str) -> dict:
    ref = "1"
    topic = "realtime:public:test"
    async with websockets.connect(ws_url, open_timeout=20) as ws:
        join = {
            "topic": topic,
            "event": "phx_join",
            "payload": {"config": {"broadcast": {"ack": False}}},
            "ref": ref,
        }
        await ws.send(json.dumps(join))
        raw = await asyncio.wait_for(ws.recv(), timeout=15)
    return json.loads(raw)


def main() -> None:
    if "SCT_RT_URL" not in os.environ or "SCT_RT_KEY" not in os.environ:
        print(json.dumps({"error": "missing_env"}))
        sys.exit(2)
    base = os.environ["SCT_RT_URL"].rstrip("/")
    key = os.environ["SCT_RT_KEY"]
    _allowed_host(base)
    _rest_health_ok(base, key)
    ws = (
        base.replace("https://", "wss://").replace("http://", "ws://")
        + "/realtime/v1/websocket?apikey="
        + urllib.parse.quote(key, safe="")
        + "&vsn=1.0.0"
    )
    try:
        payload = asyncio.run(_join_public(ws))
    except (OSError, asyncio.TimeoutError, websockets.exceptions.WebSocketException) as exc:
        print(json.dumps({"error": "CONNECTIVITY_FAIL", "kind": type(exc).__name__}))
        sys.exit(2)
    event = payload.get("event")
    reply_ref = str(payload.get("ref", ""))
    inner = payload.get("payload") or {}
    status = inner.get("status")
    if event != "phx_reply" or reply_ref != "1":
        print(json.dumps({"error": "UNEXPECTED_REPLY", "event": event, "ref": reply_ref}))
        sys.exit(1)
    if status != "error":
        print(json.dumps({"error": "PUBLIC_JOIN_NOT_DENIED", "status": status}))
        sys.exit(1)
    print(json.dumps({"public_join": "rejected", "event": event, "status": status}))


if __name__ == "__main__":
    main()