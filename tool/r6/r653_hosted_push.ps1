# Applies the 11 pending migrations after a fresh dry-run in the same process.
# Password remains only in SUPABASE_DB_PASSWORD and is removed in finally.

$ErrorActionPreference = 'Stop'
$status = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\push-status.txt'
$lock = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\push.lock'
New-Item -ItemType Directory -Force -Path (Split-Path $status) | Out-Null
function Note($line) { Add-Content -LiteralPath $status -Value $line -Encoding utf8 }
if (Test-Path -LiteralPath $lock) { Set-Content -LiteralPath $status -Value 'RECUSA lock' -Encoding utf8; exit 2 }
Set-Content -LiteralPath $lock -Value $PID -Encoding utf8
Set-Content -LiteralPath $status -Value 'start' -Encoding utf8
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$env:PGSSLMODE = 'verify-full'
$env:PGSSLROOTCERT = Join-Path $env:LOCALAPPDATA 'SCT\R6.3\supabase-ca.pem'
$want = '20261210161937,20261211001500,20261211004500,20261211013000,20261211020000,20261211023000,20261212020618,20261212065635,20261212151320,20261212212959,20261213005021'
try {
  if (-not (Test-Path -LiteralPath $env:PGSSLROOTCERT)) { Note 'RECUSA ca'; exit 2 }
  Write-Output 'Senha do banco Sao Paulo. Fica somente neste processo.'
  $sec = Read-Host 'Senha do banco' -AsSecureString
  $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
  try { $env:SUPABASE_DB_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
  finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
  if ([string]::IsNullOrEmpty($env:SUPABASE_DB_PASSWORD)) { Note 'RECUSA senha vazia'; exit 2 }
  $ref = (Get-Content -LiteralPath (Join-Path $repo 'supabase\.temp\project-ref') -Raw).Trim()
  if ($ref -ne 'yrueskoitzobtcqjmjwn') { Note 'RECUSA link'; exit 2 }
  $dry = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\push-dry.json'
  $dryErr = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\push-dry.err'
  $dryProc = Start-Process -FilePath 'npx.cmd' -ArgumentList @('--yes','supabase@3.2.0','db','push','--dry-run','--yes','--skip-vault','--remote') -WorkingDirectory $repo -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $dry -RedirectStandardError $dryErr
  if ($dryProc.ExitCode -ne 0) { Note 'FAIL dry-run'; exit 1 }
  $json = Get-Content -LiteralPath $dry -Raw
  if ($json -notmatch '"project_ref":"yrueskoitzobtcqjmjwn"') { Note 'RECUSA alvo'; exit 2 }
  if ($json -match 'postgres://|eyJ') { Note 'RECUSA segredo no dry-run'; exit 2 }
  $versions = [regex]::Matches($json, '20\d{12}') | ForEach-Object { $_.Value }
  $joined = ($versions -join ',')
  if ($joined -ne $want) { Note 'RECUSA lista'; exit 2 }
  Note 'dry_run_11'
  $out = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\push-out.txt'
  $err = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\push-err.txt'
  $push = Start-Process -FilePath 'npx.cmd' -ArgumentList @('--yes','supabase@3.2.0','db','push','--yes','--skip-vault','--remote') -WorkingDirectory $repo -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err
  if ($push.ExitCode -ne 0) { Note 'FAIL push'; exit 1 }
  Note 'PASS push'
  Write-Output 'Push concluido. Pode fechar esta janela.'
}
finally {
  Remove-Item Env:SUPABASE_DB_PASSWORD -ErrorAction SilentlyContinue
  Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
  if (Test-Path -LiteralPath $lock) { Remove-Item -LiteralPath $lock -Force }
}
exit 0
