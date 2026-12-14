"""M84 Realtime integrated proof: private admission, revocation, open WS behavior."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time
import urllib.parse

try:
    from websockets.sync.client import connect
except ImportError:
    sys.exit(2)

SYNTH_USER = os.environ.get("SCT_M84_SYNTHETIC_SUB", "11111111-1111-4111-8111-111111111111")
SYNTH_SESSION = os.environ.get("SCT_M84_SYNTHETIC_SESSION", "22222222-2222-4222-8222-222222222222")
TOPIC_PRIVATE = "realtime:sct-r21-m84-integrated"
TOPIC_PUBLIC = "realtime:public:m84-integrated"


def _ws_url() -> str:
    base = os.environ["SCT_M84_AUTH_URL"].rstrip("/")
    host = (urllib.parse.urlparse(base).hostname or "").lower()
    if host not in ("127.0.0.1", "localhost"):
        sys.exit("REFUSING_NON_LOCAL_RT")
    key = os.environ["SCT_M84_ANON_KEY"]
    return (
        base.replace("https://", "wss://").replace("http://", "ws://")
        + "/realtime/v1/websocket?"
        + urllib.parse.urlencode({"apikey": key, "vsn": "1.0.0"})
    )


def _jwt(session_id: str) -> str:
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
        "sub": SYNTH_USER,
        "session_id": session_id,
        "exp": now + 3600,
    }
    header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    body = b64(json.dumps(payload).encode())
    signing = header + b"." + body
    sig = b64(hmac.new(secret, signing, hashlib.sha256).digest())
    return (signing + b"." + sig).decode()


def _sql(sql: str) -> None:
    proc = subprocess.run(
        [
            "docker",
            "exec",
            os.environ["SCT_M84_DB_CONTAINER"],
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
        sys.exit(f"ASSERT_FAIL:sql:{proc.stderr[:200]}")


def _assert_m84_active() -> None:
    live = _sql_scalar(
        "SELECT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'sct_reject_revoked_session')"
    )
    if live != "t":
        sys.exit("ASSERT_FAIL:M84_NOT_ACTIVE_FOR_RT")


def _sql_scalar(sql: str) -> str:
    proc = subprocess.run(
        [
            "docker",
            "exec",
            os.environ["SCT_M84_DB_CONTAINER"],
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
        sys.exit(f"ASSERT_FAIL:sql:{proc.stderr[:200]}")
    return proc.stdout.strip()


def _join(topic: str, jwt: str | None, *, private: bool, pg_changes: bool = False) -> tuple[dict, object]:
    ws = connect(_ws_url(), open_timeout=20, close_timeout=2)
    changes = []
    if pg_changes and jwt:
        changes = [
            {
                "event": "INSERT",
                "schema": "public",
                "table": "notifications",
                "filter": f"recipient_user_id=eq.{SYNTH_USER}",
            }
        ]
    payload = {
        "config": {
            "broadcast": {"ack": False, "self": False},
            "presence": {"key": "", "enabled": False},
            "postgres_changes": changes,
            "private": private,
        },
        "access_token": jwt or os.environ["SCT_M84_ANON_KEY"],
    }
    ws.send(json.dumps({"topic": topic, "event": "phx_join", "payload": payload, "ref": "1", "join_ref": "1"}))
    raw = ws.recv(timeout=15)
    return json.loads(raw), ws


def main() -> None:
    _assert_m84_active()
    # Positive connectivity: REST already checked in runner.
    _sql(
        f"""
        INSERT INTO auth.sessions (id, user_id, created_at, updated_at)
        VALUES ('{SYNTH_SESSION}', '{SYNTH_USER}', now(), now())
        ON CONFLICT (id) DO UPDATE SET user_id = EXCLUDED.user_id, updated_at = now();
        """
    )
    live = _jwt(SYNTH_SESSION)
    before = _join(TOPIC_PUBLIC, None, private=False)
    before[1].close()
    if (before[0].get("payload") or {}).get("status") != "error":
        sys.exit("ASSERT_FAIL:public_join_not_denied")

    ok_reply, ws = _join(TOPIC_PRIVATE, live, private=True, pg_changes=True)
    reply = ok_reply.get("payload") or {}
    if ok_reply.get("event") != "phx_reply" or str(ok_reply.get("ref")) != "1":
        sys.exit(f"ASSERT_FAIL:private_join_envelope:{ok_reply}")
    if reply.get("status") != "ok":
        sys.exit(f"ASSERT_FAIL:private_join_status:{reply.get('status')}")

    # Join acknowledgment alone is not CDC readiness. Require actual positive
    # delivery of a valid ACCESS notification before the revocation diagnostic.
    import uuid
    positive_id = str(uuid.uuid4())
    congregation = "e6128400-0000-4000-8000-000000000008"
    def insert_probe(probe_id: str) -> None:
        _sql(f"""INSERT INTO public.notifications
          (id, recipient_user_id, congregation_id, type, title, body, occurrence_key, audience)
          VALUES ('{probe_id}', '{SYNTH_USER}', '{congregation}', 'ACCESS_REVOKED',
                  'm84 rt probe', 'disposable', 'm84:' || '{probe_id}', 'ACCESS')""")

    def receive_until(predicate, seconds: int) -> bool:
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            try:
                frame = json.loads(ws.recv(timeout=max(0.001, deadline - time.monotonic())))
            except TimeoutError:
                return False
            if predicate(frame):
                return True
        return False

    def is_probe(frame: dict, probe_id: str) -> bool:
        payload = frame.get("payload") or {}
        data = payload.get("data") or {}
        return frame.get("event") == "postgres_changes" and (data.get("record") or {}).get("id") == probe_id

    if not receive_until(lambda f: f.get("event") == "system" and (f.get("payload") or {}).get("extension") == "postgres_changes" and (f.get("payload") or {}).get("status") == "ok", 15):
        sys.exit("ASSERT_FAIL:private_cdc_not_ready")
    insert_probe(positive_id)
    if not receive_until(lambda f: is_probe(f, positive_id), 15):
        sys.exit("ASSERT_FAIL:private_cdc_positive_control")

    _sql(f"DELETE FROM auth.sessions WHERE id = '{SYNTH_SESSION}';")
    held = live
    post_revoke_cdc = "not_observed"
    negative_id = str(uuid.uuid4())
    insert_probe(negative_id)
    if receive_until(lambda f: is_probe(f, negative_id), 3):
        post_revoke_cdc = "observed"
    # Existing socket may remain admitted; record heartbeat still works.
    ws.send(json.dumps({"topic": "phoenix", "event": "heartbeat", "payload": {}, "ref": "2"}))
    hb_ok = receive_until(lambda f: f.get("event") == "phx_reply" and str(f.get("ref")) == "2" and (f.get("payload") or {}).get("status") == "ok", 10)
    ws.close()

    after_reply, after_ws = _join(TOPIC_PRIVATE, held, private=True)
    after_ws.close()
    after_status = (after_reply.get("payload") or {}).get("status")
    if after_status == "ok":
        sys.exit("ASSERT_FAIL:rejoin_after_revoke_accepted")

    new_session = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    _sql(
        f"""
        INSERT INTO auth.sessions (id, user_id, created_at, updated_at)
        VALUES ('{new_session}', '{SYNTH_USER}', now(), now())
        ON CONFLICT (id) DO UPDATE SET user_id = EXCLUDED.user_id, updated_at = now();
        """
    )
    fresh = _jwt(new_session)
    fresh_reply, fresh_ws = _join(TOPIC_PRIVATE, fresh, private=True)
    fresh_ws.close()
    if (fresh_reply.get("payload") or {}).get("status") != "ok":
        sys.exit("ASSERT_FAIL:fresh_session_private_join")

    print(
        json.dumps(
            {
                "public": "rejected",
                "private_live": "ok",
                "positive_cdc": "observed",
                "open_ws_heartbeat_after_revoke": hb_ok,
                "open_ws_post_revoke_cdc": post_revoke_cdc,
                "rejoin_revoked_jwt": after_status,
                "fresh_session": "ok",
            }
        )
    )


if __name__ == "__main__":
    main()
