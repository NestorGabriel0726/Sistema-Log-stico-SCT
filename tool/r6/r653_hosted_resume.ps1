# R6.5.3 hosted resume. Dry-run first. Push only when the pending list is exactly M73-M83.
# Password stays in SUPABASE_DB_PASSWORD for this process. It is never an argument.
# Bare --remote uses the linked project. --remote=<ref> would ignore the password.

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$status = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\resume-status.txt'
$lock = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\resume.lock'
New-Item -ItemType Directory -Force -Path (Split-Path $status) | Out-Null
function Note($line) { Add-Content -LiteralPath $status -Value $line -Encoding utf8 }
if (Test-Path -LiteralPath $lock) { Set-Content -LiteralPath $status -Value 'RECUSA lock' -Encoding utf8; exit 2 }
Set-Content -LiteralPath $lock -Value $PID -Encoding utf8
Set-Content -LiteralPath $status -Value 'start' -Encoding utf8

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$env:PGSSLMODE = 'verify-full'
$env:PGSSLROOTCERT = Join-Path $env:LOCALAPPDATA 'SCT\R6.3\supabase-ca.pem'
if (-not (Test-Path -LiteralPath $env:PGSSLROOTCERT)) { Note 'RECUSA ca'; Remove-Item -LiteralPath $lock -Force; exit 2 }
$pending = @(
  '20261210161937',
  '20261211001500',
  '20261211004500',
  '20261211013000',
  '20261211020000',
  '20261211023000',
  '20261212020618',
  '20261212065635',
  '20261212151320',
  '20261212212959',
  '20261213005021'
)
try {
  $preOut = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\preflight.txt'
  $pre = Start-Process -FilePath 'powershell.exe' -WorkingDirectory $PSScriptRoot -ArgumentList @('-NoProfile','-File','.\r652_hosted_resume_preflight.ps1') -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $preOut
  $preText = ''
  if (Test-Path -LiteralPath $preOut) { $preText = Get-Content -LiteralPath $preOut -Raw }
  if ($pre.ExitCode -ne 2 -or $preText -match 'RECUSA' -or $preText -notmatch 'Este preflight nao envia migrations') {
    Note 'RECUSA preflight'
    exit 2
  }
  Note 'preflight_ok'

  Write-Output 'Senha do banco Sao Paulo. Fica somente neste processo.'
  $sec = Read-Host 'Senha do banco' -AsSecureString
  $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
  try { $env:SUPABASE_DB_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
  finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
  if ([string]::IsNullOrEmpty($env:SUPABASE_DB_PASSWORD)) { Note 'RECUSA senha vazia'; exit 2 }

  Push-Location $repo
  try {
    npx --yes supabase@3.2.0 link --project-ref yrueskoitzobtcqjmjwn --yes
    if ($LASTEXITCODE -ne 0) { Note 'FAIL link'; exit 1 }
    $refFile = Join-Path $repo 'supabase\.temp\project-ref'
    $ref = ''
    if (Test-Path -LiteralPath $refFile) { $ref = (Get-Content -LiteralPath $refFile -Raw).Trim() }
    if ($ref -ne 'yrueskoitzobtcqjmjwn') { Note 'RECUSA link'; exit 2 }
    Note 'link_ok'

    $dry = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\dry-run.txt'
    $dryErr = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\dry-run.err'
    $dryProc = Start-Process -FilePath 'npx.cmd' -ArgumentList @('--yes','supabase@3.2.0','db','push','--dry-run','--yes','--skip-vault','--remote') -WorkingDirectory $repo -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $dry -RedirectStandardError $dryErr
    if ($dryProc.ExitCode -ne 0) { Note 'FAIL dry-run'; exit 1 }
    $text = (Get-Content -LiteralPath $dry -Raw) + (Get-Content -LiteralPath $dryErr -Raw)
    if ($text -match 'postgres://|PGPASSWORD|eyJ') { Note 'RECUSA dry-run contem segredo'; exit 2 }
    $found = @()
    foreach ($version in $pending) {
      if ($text -notmatch $version) { Note "RECUSA dry-run sem $version"; exit 2 }
      $found += $version
    }
    $extra = [regex]::Matches($text, '20\d{12}') | ForEach-Object { $_.Value } | Sort-Object -Unique
    foreach ($version in $extra) {
      if ($pending -notcontains $version) { Note "RECUSA dry-run extra $version"; exit 2 }
    }
    if ($found.Count -ne 11) { Note 'RECUSA contagem'; exit 2 }
    Note 'dry_run_11'
    Note 'STOP antes do push'
    Write-Output 'Dry-run aceito. O push nao foi executado por este script.'
  }
  finally { Pop-Location }
}
finally {
  Remove-Item Env:SUPABASE_DB_PASSWORD -ErrorAction SilentlyContinue
  Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
  if (Test-Path -LiteralPath $lock) { Remove-Item -LiteralPath $lock -Force }
}
exit 0
