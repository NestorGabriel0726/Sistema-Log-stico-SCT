"""Full Storage API matrix with M84 active on localhost Kong."""
from __future__ import annotations

import base64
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
GC_WORKER = "e6128400-0000-4000-8000-00000000000a"
SCHEMA = "sct_receipt_gc_private"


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
        status, body = _call("GET", f"/storage/v1/object/payment-receipts/{path}", token, content_type=None)
    else:
        status, body = _call("POST", f"/storage/v1/object/payment-receipts/{path}", token, PNG, "image/png")
    if not _auth_denied(status) or status >= 500:
        sys.exit(f"ASSERT_FAIL:expected_auth_denial_{method}_{path}_got_{status}")
    try:
        payload = json.loads(body.decode())
        if payload.get("error") in ("Internal Server Error",) or status >= 500:
            sys.exit("ASSERT_FAIL:generic_storage_error_not_auth_proof")
    except json.JSONDecodeError:
        pass


def _subject(token: str) -> str:
    payload = token.split(".")[1]
    claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    return str(uuid.UUID(claims["sub"]))


def _insert_metadata(token: str, payment_id: str, path: str, file_name: str) -> None:
    row = {
        "payment_id": payment_id,
        "storage_path": path,
        "file_name": file_name,
        "mime_type": "image/png",
        "uploaded_by": _subject(token),
    }
    status, body = _call("POST", "/rest/v1/payment_receipts", token, json.dumps(row).encode())
    if status not in (200, 201):
        sys.exit(f"ASSERT_FAIL:metadata_insert_{status}:{body[:120]!r}")


def _metadata_denied(token: str, payment_id: str, path: str) -> None:
    row = {
        "payment_id": payment_id,
        "storage_path": path,
        "file_name": "denied.png",
        "mime_type": "image/png",
        "uploaded_by": _subject(token),
    }
    status, body = _call("POST", "/rest/v1/payment_receipts", token, json.dumps(row).encode())
    if status in (200, 201) or status >= 500:
        sys.exit(f"ASSERT_FAIL:metadata_should_fail_{status}")
    try:
        msg = json.loads(body.decode()).get("message", "")
        if "SESSION_REVOKED" in msg:
            return
    except json.JSONDecodeError:
        pass
    if not _auth_denied(status):
        sys.exit("ASSERT_FAIL:metadata_denial_not_auth")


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


def _sql_scalar(sql: str) -> str:
    name = os.environ["SCT_M84_DB_CONTAINER"]
    # Separate SQL commands over stdin; quiet mode suppresses command tags,
    # not rows or errors. In particular BEGIN/SET/COMMIT are not data.
    proc = subprocess.run(
        [
            "docker",
            "exec",
            "-i",
            name,
            "psql",
            "-X",
            "-w",
            "-qAt",
            "-U",
            "supabase_admin",
            "-d",
            "postgres",
            "-v",
            "ON_ERROR_STOP=1",
            "-f",
            "-",
        ],
        input=sql,
        capture_output=True,
        text=True,
        timeout=30,
    )
    if proc.returncode != 0:
        sys.exit(f"ASSERT_FAIL:sql:{proc.stderr[:120]}")
    return proc.stdout.strip()


def _executor(expr: str) -> str:
    rows = _sql_scalar(
        "BEGIN; SET LOCAL ROLE sct_receipt_gc_executor; "
        "SELECT current_user; "
        f"SELECT {expr}; COMMIT;"
    ).splitlines()
    if len(rows) != 2 or rows[0] != "sct_receipt_gc_executor":
        sys.exit("ASSERT_FAIL:gc_executor_scalar_contract")
    # Closed vocabulary of M81 results; never print unexpected raw output.
    if rows[1] not in ("disabled", "invalid", "already_retired", "referenced",
                       "legacy_protected", "missing", "too_young", "claimed", "0", "1"):
        sys.exit("ASSERT_FAIL:gc_executor_unexpected_result")
    return rows[1]


def _age_disposable_orphan(path: str) -> None:
    # Only the synthetic orphan; no real object data or security trigger
    # changes. Storage v1.96.0's timestamp trigger replaces updated_at with
    # now() on every UPDATE. Fence and restore that exact bookkeeping trigger
    # within one transaction; any exception rolls everything back.
    prefix = f"{EVENT}/{PAY_B}/"
    if not path.startswith(prefix) or not path.endswith(".png"):
        sys.exit("ASSERT_FAIL:gc_age_fixture_path")
    if str(uuid.UUID(path[len(prefix):-4])) + ".png" != path[len(prefix):]:
        sys.exit("ASSERT_FAIL:gc_age_fixture_uuid")
    _sql(f"""
      BEGIN;
      DO $fixture$
      DECLARE changed integer;
      BEGIN
        IF current_user <> 'supabase_admin' OR inet_server_addr() IS NOT NULL
          OR to_regprocedure('public.sct_reject_revoked_session()') IS NULL
          OR (SELECT count(*) FROM supabase_migrations.schema_migrations) <> 83
          OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger t
            JOIN pg_catalog.pg_proc p ON p.oid=t.tgfoid
            WHERE t.tgrelid='storage.objects'::regclass
              AND t.tgname='update_objects_updated_at' AND t.tgenabled='O'
              AND t.tgtype=19 AND NOT t.tgisinternal
              AND p.proname='update_updated_at_column'
              AND regexp_replace(lower(p.prosrc), '\\s+', '', 'g')
                  = 'beginnew.updated_at=now();returnnew;end;')
          OR NOT EXISTS (SELECT 1 FROM {SCHEMA}.paths
            WHERE path='{path}' AND state='open' AND NOT ever_referenced AND NOT legacy_protected)
          OR EXISTS (SELECT 1 FROM public.payment_receipts WHERE storage_path='{path}')
        THEN RAISE EXCEPTION 'R612_GC_AGE_FIXTURE_CONTEXT'; END IF;
        ALTER TABLE storage.objects DISABLE TRIGGER update_objects_updated_at;
        UPDATE storage.objects
          SET created_at=now()-interval '48 hours', updated_at=now()-interval '48 hours'
          WHERE bucket_id='payment-receipts' AND name='{path}';
        GET DIAGNOSTICS changed = ROW_COUNT;
        ALTER TABLE storage.objects ENABLE TRIGGER update_objects_updated_at;
        IF changed <> 1 OR NOT EXISTS (
          SELECT 1 FROM storage.objects WHERE bucket_id='payment-receipts'
            AND name='{path}' AND greatest(created_at,updated_at) <= now()-interval '24 hours'
        ) OR NOT EXISTS (
          SELECT 1 FROM pg_catalog.pg_trigger WHERE tgrelid='storage.objects'::regclass
            AND tgname='update_objects_updated_at' AND tgenabled='O'
        ) THEN RAISE EXCEPTION 'R612_GC_AGE_FIXTURE_NOT_PROVEN'; END IF;
      END;
      $fixture$;
      COMMIT;
    """)
    print("PASS: M84 M81 synthetic orphan age verified and native timestamp trigger restored", flush=True)


def _metadata_get_ok(token: str, path: str) -> None:
    enc = urllib.parse.quote(f"storage_path=eq.{path}", safe="=.")
    status, body = _call("GET", f"/rest/v1/payment_receipts?{enc}&select=id,storage_path", token, content_type=None)
    if status != 200:
        sys.exit(f"ASSERT_FAIL:metadata_read_{status}")
    rows = json.loads(body.decode())
    if not rows or rows[0].get("storage_path") != path:
        sys.exit("ASSERT_FAIL:metadata_read_missing_row")


def _storage_delete(token: str, path: str) -> None:
    payload = json.dumps({"prefixes": [path]}).encode()
    status, body = _call(
        "DELETE",
        "/storage/v1/object/payment-receipts",
        token,
        payload,
    )
    if status < 200 or status >= 300:
        sys.exit(f"ASSERT_FAIL:storage_delete_{status}:{body[:80]!r}")


def _gc_m81_roundtrip(coord_token: str, worker_token: str) -> None:
    orphan = f"{EVENT}/{PAY_B}/{uuid.uuid4()}.png"
    _upload(coord_token, orphan)
    fresh = _executor(f"{SCHEMA}.executor_claim('{orphan}')")
    if fresh != "too_young":
        sys.exit(f"ASSERT_FAIL:gc_grace_expected_too_young_got_{fresh}")
    print("PASS: M84 M81 restricted executor rejects fresh orphan within 24h grace", flush=True)
    _age_disposable_orphan(orphan)
    claimed = _executor(f"{SCHEMA}.executor_claim('{orphan}')")
    if claimed != "claimed":
        sys.exit(f"ASSERT_FAIL:gc_claim_{claimed}")
    ready = _sql_scalar(f"SELECT {SCHEMA}.ready('{orphan}')::int")
    if ready != "1":
        sys.exit(f"ASSERT_FAIL:gc_ready_{ready}")
    dispatched = _executor(f"{SCHEMA}.executor_dispatch('{orphan}')::int")
    if dispatched != "1":
        sys.exit(f"ASSERT_FAIL:gc_dispatch_{dispatched}")
    # Real restricted Auth worker, never a service_role bypass.
    _storage_delete(worker_token, orphan)
    complete = _sql_scalar(f"SELECT {SCHEMA}.complete('{orphan}')::int")
    if complete != "1":
        sys.exit(f"ASSERT_FAIL:gc_complete_{complete}")
    if _sql_scalar(
        f"SELECT count(*) FROM storage.objects WHERE bucket_id='payment-receipts' AND name='{orphan}'"
    ) != "0":
        sys.exit("ASSERT_FAIL:gc_object_still_present")
    retired = _executor(f"{SCHEMA}.executor_claim('{orphan}')")
    if retired != "already_retired":
        sys.exit(f"ASSERT_FAIL:gc_retired_{retired}")
    if _sql_scalar(f"SELECT count(*) FROM {SCHEMA}.paths WHERE path='{orphan}' AND state='deleted' AND NOT ever_referenced") != "1":
        sys.exit("ASSERT_FAIL:gc_retirement_ledger")
    print("PASS: M84 M81 restricted Auth worker Storage deletion and permanent retirement", flush=True)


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
    _insert_metadata(coord, PAY_B, path_coord, f"m84-coord-{suffix}.png")
    _metadata_get_ok(helper, path_coord)
    denied_metadata_path = f"{EVENT}/{PAY_B}/{uuid.uuid4()}.png"
    _upload(coord, denied_metadata_path)
    _metadata_denied(helper, PAY_B, denied_metadata_path)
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
    _metadata_denied(revoked, PAY_A, path_admin)
    print("PASS: M84 Storage role matrix, bytes, metadata and original JWT revocation", flush=True)

    _sql(
        f"UPDATE {SCHEMA}.worker_identity SET user_id = '{GC_WORKER}', "
        "native_expiry_verified = true, enabled = true WHERE singleton"
    )
    try:
        worker = _login("m84-gc_worker@example.com", pw)
        # Global logout revoked the original coordinator's sessions as well.
        fresh_coord = _login("m84-coordinator@example.com", pw)
        _gc_m81_roundtrip(fresh_coord, worker)
        _download_ok(helper_live, path_coord)
        _metadata_get_ok(helper_live, path_coord)
        _expect_denied(worker, "POST", f"{EVENT}/{PAY_B}/m84-worker-upload-{suffix}.png")
    finally:
        _sql(f"UPDATE {SCHEMA}.worker_identity SET enabled = false WHERE singleton")
    print(json.dumps({"storage": "matrix_ok", "suffix": suffix, "gc": "m81_orphan_roundtrip"}))


if __name__ == "__main__":
    main()
