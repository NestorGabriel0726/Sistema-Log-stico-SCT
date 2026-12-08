#!/usr/bin/env bash
# Sourced only in the disposable Database Validation job; never use linked/hosted projects.
set -euo pipefail
test "${GITHUB_ACTIONS:-}" = true
test "${SCT_I14_DISPOSABLE_CI:-}" = 1
umask 077
export SCT_I14_TLS_DIR
SCT_I14_TLS_DIR="$(mktemp -d "$RUNNER_TEMP/sct-i14-tls.XXXXXX")"
trap 'rm -rf -- "$SCT_I14_TLS_DIR"' EXIT
mapfile -t databases < <(docker ps --format '{{.Names}}' | grep '^supabase_db_')
test "${#databases[@]}" = 1
db="${databases[0]}"
# Ensure the target is the isolated runner's bound local DB.
docker port "$db" 5432/tcp | grep -Eq ':54322$'
admin() { docker exec -i "$db" psql -X -w -q -t -A -h /var/run/postgresql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 "$@"; }
test "$(admin -c "SELECT current_user='supabase_admin' AND inet_server_addr() IS NULL AND (SELECT rolsuper FROM pg_roles WHERE rolname=current_user)")" = t
# Local ephemeral CA and SAN-specific server certificate. Never print key material.
(
 cd "$SCT_I14_TLS_DIR"
 openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 1 -subj '/CN=SCT disposable TLS CA' -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign'
 openssl req -x509 -newkey rsa:2048 -nodes -keyout wrong-ca.key -out wrong-ca.pem -days 1 -subj '/CN=SCT wrong disposable CA' -addext 'basicConstraints=critical,CA:TRUE'
 openssl req -new -newkey rsa:2048 -nodes -keyout server.key -out server.csr -subj '/CN=sct-db.test'
 printf '%s\n' 'basicConstraints=critical,CA:FALSE' 'keyUsage=critical,digitalSignature,keyEncipherment' 'extendedKeyUsage=serverAuth' 'subjectAltName=DNS:sct-db.test' > server.ext
 openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 1 -out server.pem -extfile server.ext
 openssl verify -CAfile ca.pem -verify_hostname sct-db.test server.pem
 rm -f ca.key wrong-ca.key server.csr ca.srl
) > /dev/null 2>&1
docker exec -u 0 "$db" mkdir -m 700 /tmp/sct-i14-tls
docker cp "$SCT_I14_TLS_DIR/server.key" "$db:/tmp/sct-i14-tls/server.key"
docker cp "$SCT_I14_TLS_DIR/server.pem" "$db:/tmp/sct-i14-tls/server.pem"
docker exec -u 0 "$db" chown -R postgres:postgres /tmp/sct-i14-tls
docker exec -u 0 "$db" chmod 600 /tmp/sct-i14-tls/server.key
rm -f "$SCT_I14_TLS_DIR/server.key"
admin -c "ALTER SYSTEM SET ssl_cert_file='/tmp/sct-i14-tls/server.pem'"
admin -c "ALTER SYSTEM SET ssl_key_file='/tmp/sct-i14-tls/server.key'"
admin -c "ALTER SYSTEM SET ssl_min_protocol_version='TLSv1.2'"
admin -c "ALTER SYSTEM SET ssl='on'"
test "$(admin -c 'SELECT pg_reload_conf()')" = t
# Never allow plaintext fallback in the TLS probe. Retain the original local
# transport tests separately; this configuration lives only until stack teardown.
ready=false
for attempt in 1 2 3 4 5 6 7 8 9 10; do
 if test "$(PGPASSWORD=postgres PGSSLMODE=verify-full PGGSSENCMODE=disable PGSSLROOTCERT="$SCT_I14_TLS_DIR/ca.pem" PGHOSTADDR=127.0.0.1 PGCONNECT_TIMEOUT=2 psql -X -w -q -t -A -h sct-db.test -p 54322 -U postgres -d postgres -v ON_ERROR_STOP=1 -c "SELECT ssl AND version IN ('TLSv1.2','TLSv1.3') FROM pg_stat_ssl WHERE pid=pg_backend_pid()" 2>/dev/null)" = t; then
  ready=true
  break
 fi
 sleep 1
done
test "$ready" = true
echo 'PASS: R3.6-F4 disposable PostgreSQL certificate and TLS probe'
