# R6.5.2 backup of the Sao Paulo database at 72 migrations.
# Prompts for the database password and the custody password. Neither is written.
# TLS is verify-full against the official CA already fingerprinted.
# Does not push, repair, or restore onto the hosted project.

$ErrorActionPreference = 'Stop'
$status = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.2\dump-status.txt'
New-Item -ItemType Directory -Force -Path (Split-Path $status) | Out-Null
function Note($line) { Add-Content -LiteralPath $status -Value $line -Encoding utf8 }
Set-Content -LiteralPath $status -Value 'start' -Encoding utf8

# Direct host, not the session pooler. The pooler accepts psql as
# postgres.<ref> and then rejects pg_dump with EINVALUSERINFO. IPv6 :5432
# on db.<ref>.supabase.co is reachable from this machine. User is postgres.
$env:PGSSLMODE = 'verify-full'
$env:PGSSLROOTCERT = Join-Path $env:LOCALAPPDATA 'SCT\R6.3\supabase-ca.pem'
$env:PGHOST = 'db.yrueskoitzobtcqjmjwn.supabase.co'
$env:PGPORT = '5432'
$env:PGUSER = 'postgres'
$env:PGDATABASE = 'postgres'
if (-not (Test-Path -LiteralPath $env:PGSSLROOTCERT)) { Note 'RECUSA ca'; exit 2 }

$pg = 'C:\Program Files\PostgreSQL\17\bin'
$openssl = 'C:\Program Files\Git\mingw64\bin\openssl.exe'
$secure = Read-Host 'Senha do banco Sao Paulo (nao sera gravada)' -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try { $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }

$sql = "SELECT current_user || '|' || session_user || '|' || current_database() || '|' || (SELECT count(*) FROM supabase_migrations.schema_migrations) || '|' || (SELECT max(version) FROM supabase_migrations.schema_migrations) || '|' || (SELECT count(*) FROM auth.users) || '|' || (SELECT count(*) FROM storage.objects) || '|' || (SELECT count(*) FROM storage.buckets_vectors) || '|' || (SELECT count(*) FROM storage.vector_indexes);"
$check = & "$pg\psql.exe" -v ON_ERROR_STOP=1 -tAc $sql
if ($LASTEXITCODE -ne 0) {
  Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
  Note 'FAIL precheck'
  exit 1
}
$line = ($check | Out-String).Trim()
Note "precheck=$line"
$parts = $line.Split('|')
if ($parts.Length -ne 9 -or $parts[0] -ne 'postgres' -or $parts[1] -ne 'postgres' -or $parts[2] -ne 'postgres' -or $parts[3] -ne '72' -or $parts[4] -ne '20261209212729' -or $parts[5] -ne '0' -or $parts[6] -ne '0' -or $parts[7] -ne '0' -or $parts[8] -ne '0') {
  Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
  Note 'RECUSA precheck'
  exit 2
}

$stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
$out = Join-Path $env:LOCALAPPDATA "SCT\R6.5.2\dumps\$stamp"
New-Item -ItemType Directory -Force -Path $out | Out-Null
icacls $out /inheritance:r /grant:r "${env:USERNAME}:(OI)(CI)F" | Out-Null
Note "dir=$out"
$roleSql = @'
COPY (
  SELECT format(
    'DO $r$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = %L) THEN CREATE ROLE %I WITH %s %s %s %s %s %s; END IF; END $r$;',
    rolname, rolname,
    CASE WHEN rolcanlogin THEN 'LOGIN' ELSE 'NOLOGIN' END,
    CASE WHEN rolsuper THEN 'SUPERUSER' ELSE 'NOSUPERUSER' END,
    CASE WHEN rolinherit THEN 'INHERIT' ELSE 'NOINHERIT' END,
    CASE WHEN rolcreatedb THEN 'CREATEDB' ELSE 'NOCREATEDB' END,
    CASE WHEN rolcreaterole THEN 'CREATEROLE' ELSE 'NOCREATEROLE' END,
    CASE WHEN rolreplication THEN 'REPLICATION' ELSE 'NOREPLICATION' END
  )
  FROM pg_roles
  WHERE rolname NOT LIKE 'pg_%'
  ORDER BY rolname
) TO STDOUT;
COPY (
  SELECT format('GRANT %I TO %I;', granted.rolname, member.rolname)
  FROM pg_auth_members m
  JOIN pg_roles granted ON granted.oid = m.roleid
  JOIN pg_roles member ON member.oid = m.member
  ORDER BY 1
) TO STDOUT;
SELECT format(
  'ALTER ROLE %I SET %I TO %L;',
  r.rolname,
  split_part(c.cfg, '=', 1),
  substr(c.cfg, strpos(c.cfg, '=') + 1)
)
FROM pg_roles r
CROSS JOIN LATERAL unnest(r.rolconfig) AS c(cfg)
WHERE r.rolname NOT LIKE 'pg_%'
ORDER BY 1;
'@
$roleFile = Join-Path $out 'roles.sql'
& "$pg\psql.exe" -v ON_ERROR_STOP=1 -tAc $roleSql | Set-Content -LiteralPath $roleFile -Encoding utf8
if ($LASTEXITCODE -ne 0) { Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue; Note 'FAIL roles'; exit 1 }
function Invoke-Dump([string[]]$argList, [string]$errFile) {
  if (Test-Path -LiteralPath $errFile) { Remove-Item -LiteralPath $errFile -Force }
  $proc = Start-Process -FilePath "$pg\pg_dump.exe" -ArgumentList $argList -Wait -PassThru -WindowStyle Hidden -RedirectStandardError $errFile
  return $proc.ExitCode
}
function Fail-Dump([string]$label, [string]$errFile) {
  Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
  $safe = @()
  if (Test-Path -LiteralPath $errFile) {
    $safe = Get-Content -LiteralPath $errFile -ErrorAction SilentlyContinue | Where-Object { $_ -notmatch 'password|PASSWORD|secret' } | Select-Object -First 4
  }
  Note ('FAIL ' + $label + ' ' + ($safe -join ' | '))
  exit 1
}
Write-Output 'Exportando esquema (conexao direta, verify-full).'
$schemaErr = Join-Path $out 'schema.err'
$schemaFile = Join-Path $out 'schema.sql'
$code = Invoke-Dump @('--schema-only', '--quote-all-identifiers', '--file', $schemaFile) $schemaErr
if ($code -ne 0) { Fail-Dump 'schema' $schemaErr }
Write-Output 'Exportando dados, inclusive o historico das migrations.'
$dataErr = Join-Path $out 'data.err'
$dataFile = Join-Path $out 'data.sql'
$code = Invoke-Dump @(
  '--data-only', '--quote-all-identifiers',
  '--exclude-table=storage.buckets_vectors',
  '--exclude-table=storage.vector_indexes',
  '--file', $dataFile
) $dataErr
if ($code -ne 0) { Fail-Dump 'data' $dataErr }
Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue

$names = @('roles.sql', 'schema.sql', 'data.sql')
$lines = foreach ($name in $names) {
  $h = Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $out $name)
  '{0}  {1}' -f $h.Hash.ToLower(), $name
}
$manifest = Join-Path $out 'manifest.sha256'
[System.IO.File]::WriteAllText($manifest, (($lines -join "`n") + "`n"))
Note 'manifest_written'
$tar = Join-Path $out 'partial-72.tar'
tar -cf $tar -C $out roles.sql schema.sql data.sql manifest.sha256
if ($LASTEXITCODE -ne 0) { Note 'FAIL tar'; exit 1 }

Write-Output 'Senha de custodia OpenSSL. Nao e a senha do banco.'
$encSecure = Read-Host 'Senha de custodia' -AsSecureString
$encBstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($encSecure)
try { $env:SCT_R652_ENC = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($encBstr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($encBstr) }
$aes = Join-Path $out 'partial-72.tar.aes'
& $openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -in $tar -out $aes -pass env:SCT_R652_ENC
if ($LASTEXITCODE -ne 0) { Remove-Item Env:SCT_R652_ENC -ErrorAction SilentlyContinue; Note 'FAIL encrypt'; exit 1 }
$plain = Join-Path $out 'decrypt-check.tar'
& $openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in $aes -out $plain -pass env:SCT_R652_ENC
Remove-Item Env:SCT_R652_ENC -ErrorAction SilentlyContinue
if ($LASTEXITCODE -ne 0) { Note 'FAIL decrypt'; exit 1 }
$checkDir = Join-Path $out 'decrypt-check'
New-Item -ItemType Directory -Force -Path $checkDir | Out-Null
tar -xf $plain -C $checkDir
foreach ($name in $names) {
  $h = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $checkDir $name)).Hash.ToLower()
  $expected = ($lines | Where-Object { $_.EndsWith("  $name") }).Split(' ')[0]
  if ($h -ne $expected) { Note "MISMATCH $name"; exit 1 }
}
Remove-Item -LiteralPath $plain -Force
Remove-Item -LiteralPath $checkDir -Recurse -Force
Note "PASS aes=$aes"
Write-Output 'Backup cifrado e hashes conferidos. Pode fechar esta janela.'
exit 0
