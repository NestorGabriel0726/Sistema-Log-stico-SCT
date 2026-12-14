# R6.5.1 — backup logico do estado parcial (72 migrations) em Sao Paulo.
# Nao restaura, nao faz push e nao altera o historico.
# A senha nao entra na linha de comando: o pg_dump pede no console.
# Saida separada do snapshot vazio em %LOCALAPPDATA%\SCT\R6.3.

$ErrorActionPreference = 'Stop'
if ($env:PGSSLMODE -ne 'verify-full') {
  Write-Output 'RECUSA: PGSSLMODE precisa ser verify-full.'
  exit 2
}
if ([string]::IsNullOrWhiteSpace($env:PGSSLROOTCERT)) {
  Write-Output 'RECUSA: PGSSLROOTCERT precisa apontar para o CA oficial ja conferido.'
  exit 2
}
if ([string]::IsNullOrWhiteSpace($env:SCT_R651_PGHOST) -or [string]::IsNullOrWhiteSpace($env:SCT_R651_PGUSER)) {
  Write-Output 'RECUSA: defina SCT_R651_PGHOST e SCT_R651_PGUSER no ambiente do console. Nao grave a URI.'
  exit 2
}
$stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
$out = Join-Path $env:LOCALAPPDATA "SCT\R6.5.1\dumps\$stamp"
New-Item -ItemType Directory -Force -Path $out | Out-Null
$pgDump = 'C:\Program Files\PostgreSQL\17\bin\pg_dump.exe'
if (-not (Test-Path -LiteralPath $pgDump)) {
  Write-Output 'RECUSA: pg_dump 17 nao encontrado.'
  exit 2
}
Write-Output "Destino local: $out"
Write-Output 'O pg_dump vai pedir a senha neste console. Nao cole a senha no chat.'
& $pgDump --host=$env:SCT_R651_PGHOST --port=5432 --username=$env:SCT_R651_PGUSER --dbname=postgres --format=custom --file=(Join-Path $out 'partial-72.dump')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Write-Output 'Dump gravado. Cifre com OpenSSL AES-256-CBC e PBKDF2 200000, como na R6.3, antes de propor a retomada.'
Write-Output 'Nao substitua o arquivo sct-r63-20261214T030319Z.tar.aes.'
exit 0
