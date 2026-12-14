# Confirms the sealed partial backup, then removes only identified plaintext copies.
# Does not touch partial-72.tar.aes, manifest.sha256, or the R6.3 empty snapshot.

$ErrorActionPreference = 'Stop'
$status = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\custody-status.txt'
New-Item -ItemType Directory -Force -Path (Split-Path $status) | Out-Null
function Note($line) { Add-Content -LiteralPath $status -Value $line -Encoding utf8 }
Set-Content -LiteralPath $status -Value 'start' -Encoding utf8

$dump = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.2\dumps\20261214T052353Z'
$aes = Join-Path $dump 'partial-72.tar.aes'
$manifestPath = Join-Path $dump 'manifest.sha256'
$r63 = Join-Path $env:LOCALAPPDATA 'SCT\R6.3\custody\sct-r63-20261214T030319Z.tar.aes'
$expected = @{
  'roles.sql' = 'd41c55c15597a80ab240c4f7df5d62f738917a6105902a409cd3df8f45784713'
  'schema.sql' = 'c14ef9f3ca395fdaa7a94f9b3a3c38effd8aba68cac5dc4c10299a3428724d92'
  'data.sql' = '1774cb45a851394dcdf8da828aec6a7a56d6ce39906d6cf97a35771fae8e0f36'
}
if (-not (Test-Path -LiteralPath $aes)) { Note 'RECUSA aes'; exit 2 }
if ((Get-Item -LiteralPath $r63).Length -ne 20512) { Note 'RECUSA r63'; exit 2 }
$header = New-Object byte[] 8
$fs = [System.IO.File]::OpenRead($aes)
try { [void]$fs.Read($header, 0, 8) } finally { $fs.Close() }
if ([System.Text.Encoding]::ASCII.GetString($header) -ne 'Salted__') { Note 'RECUSA header'; exit 2 }
foreach ($name in $expected.Keys) {
  $plain = Join-Path $dump $name
  if (-not (Test-Path -LiteralPath $plain)) { Note "RECUSA ausente $name"; exit 2 }
  $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $plain).Hash.ToLower()
  if ($hash -ne $expected[$name]) { Note "RECUSA hash $name"; exit 2 }
}
Note 'plaintext_hashes_ok'

$openssl = 'C:\Program Files\Git\mingw64\bin\openssl.exe'
Write-Output 'Senha de custodia do backup parcial. Nao e a senha do banco.'
$sec = Read-Host 'Senha de custodia' -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
try { $env:SCT_R653_ENC = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
$work = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.3\decrypt-check'
if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
New-Item -ItemType Directory -Force -Path $work | Out-Null
$tar = Join-Path $work 'partial-72.tar'
try {
  & $openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in $aes -out $tar -pass env:SCT_R653_ENC
  if ($LASTEXITCODE -ne 0) { Note 'FAIL decrypt'; exit 1 }
  tar -xf $tar -C $work
  foreach ($name in $expected.Keys) {
    $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $work $name)).Hash.ToLower()
    if ($hash -ne $expected[$name]) { Note "MISMATCH $name"; exit 1 }
  }
  Note 'decrypt_hashes_ok'
}
finally {
  Remove-Item Env:SCT_R653_ENC -ErrorAction SilentlyContinue
  if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}

$remove = @(
  (Join-Path $dump 'roles.sql'),
  (Join-Path $dump 'schema.sql'),
  (Join-Path $dump 'data.sql'),
  (Join-Path $dump 'partial-72.tar'),
  (Join-Path $dump 'schema.err'),
  (Join-Path $dump 'data.err'),
  (Join-Path $env:LOCALAPPDATA 'SCT\R6.5.2\dumps\20261214T051540Z\roles.sql'),
  (Join-Path $env:LOCALAPPDATA 'SCT\R6.5.2\dumps\20261214T052018Z\roles.sql'),
  (Join-Path $env:LOCALAPPDATA 'SCT\R6.5.2\dumps\20261214T052018Z\schema.err')
)
foreach ($path in $remove) {
  $full = [System.IO.Path]::GetFullPath($path)
  if ($full -eq [System.IO.Path]::GetFullPath($aes)) { Note 'RECUSA tentativa de apagar aes'; exit 2 }
  if ($full -eq [System.IO.Path]::GetFullPath($manifestPath)) { Note 'RECUSA tentativa de apagar manifesto'; exit 2 }
  if ($full -eq [System.IO.Path]::GetFullPath($r63)) { Note 'RECUSA tentativa de apagar r63'; exit 2 }
  if (Test-Path -LiteralPath $full) {
    Remove-Item -LiteralPath $full -Force
    Note "removed $full"
  }
}
$empty = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.2\dumps\20261214T051007Z'
if ((Test-Path -LiteralPath $empty) -and -not (Get-ChildItem -LiteralPath $empty -Force -ErrorAction SilentlyContinue)) {
  Remove-Item -LiteralPath $empty -Force
  Note 'removed empty 20261214T051007Z'
}
if (-not (Test-Path -LiteralPath $aes)) { Note 'RECUSA aes sumiu'; exit 2 }
if ((Get-Item -LiteralPath $r63).Length -ne 20512) { Note 'RECUSA r63 alterado'; exit 2 }
Note 'PASS custody'
Write-Output 'Custodia conferida. Copias em claro identificadas foram removidas. Pode fechar esta janela.'
exit 0
