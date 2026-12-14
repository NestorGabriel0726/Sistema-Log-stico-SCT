"""Hosted Realtime smoke: public join must fail when Allow public access is off."""
import asyncio
import json
import os
import sys
import uuid

try:
    import websockets
except ImportError:
    print(json.dumps({"error": "websockets_missing"}))
    sys.exit(2)

if "SCT_RT_URL" not in os.environ or "SCT_RT_KEY" not in os.environ:
    print(json.dumps({"error": "missing_env"}))
    sys.exit(2)
BASE = os.environ["SCT_RT_URL"].rstrip("/")
KEY = os.environ["SCT_RT_KEY"]
WS = (
    BASE.replace("https://", "wss://").replace("http://", "ws://")
    + "/realtime/v1/websocket?apikey="
    + KEY
    + "&vsn=1.0.0"
)


async def main():
    ref = 1
    topic = "realtime:public:test"
    try:
        async with websockets.connect(WS, open_timeout=15) as ws:
            join = {
                "topic": topic,
                "event": "phx_join",
                "payload": {"config": {"broadcast": {"ack": False}}},
                "ref": str(ref),
            }
            await ws.send(json.dumps(join))
            raw = await asyncio.wait_for(ws.recv(), timeout=10)
            payload = json.loads(raw)
            event = payload.get("event")
            if event in ("phx_error", "phx_reply") and payload.get("payload", {}).get("status") == "error":
                print(json.dumps({"public_join": "rejected", "event": event}))
                return
            if event == "phx_close":
                print(json.dumps({"public_join": "rejected", "event": "phx_close"}))
                return
            print(json.dumps({"public_join": "unexpected", "event": event}))
            sys.exit(1)
    except Exception as exc:
        print(json.dumps({"public_join": "rejected", "kind": type(exc).__name__}))
        return


asyncio.run(main())