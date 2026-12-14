# Reproducible recovery step for the sealed R6.5.2 roles.sql.
# The sealed file is not modified. COPY text escaped one backslash as two,
# and rolconfig was emitted as SET key=value, which PostgreSQL rejects
# for values such as 3s. This writes SET key TO 'value' beside the caller.
# Usage: .\r653_normalize_roles.ps1 -Source <roles.sql> -Destination <roles-apply.sql>

param(
  [Parameter(Mandatory = $true)][string]$Source,
  [Parameter(Mandatory = $true)][string]$Destination
)
$ErrorActionPreference = 'Stop'
$srcFull = (Resolve-Path -LiteralPath $Source).Path
$dstFull = [System.IO.Path]::GetFullPath($Destination)
if ($srcFull -eq $dstFull) { Write-Output 'RECUSA: destino igual a origem'; exit 2 }
$sealed = Join-Path $env:LOCALAPPDATA 'SCT\R6.5.2\dumps\20261214T052353Z'
if ($dstFull.StartsWith($sealed, [System.StringComparison]::OrdinalIgnoreCase)) {
  Write-Output 'RECUSA: nao grave a normalizacao dentro do pacote selado'
  exit 2
}
$lines = [System.IO.File]::ReadAllLines($srcFull)
$out = New-Object System.Collections.Generic.List[string]
foreach ($line in $lines) {
  if (-not $line.StartsWith('ALTER ROLE ')) { $out.Add($line); continue }
  $raw = $line.Replace('\\', '\')
  if ($raw -notmatch '^ALTER ROLE (\S+) SET ([^=]+)=(.*);$') {
    Write-Output 'RECUSA: linha ALTER ROLE nao reconhecida'
    exit 2
  }
  $role = $Matches[1]
  $key = $Matches[2]
  $value = $Matches[3].Replace("'", "''")
  $out.Add("ALTER ROLE $role SET $key TO '$value';")
}
$parent = Split-Path -Parent $dstFull
if (-not [string]::IsNullOrWhiteSpace($parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
$utf8 = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllLines($dstFull, $out, $utf8)
Write-Output "normalizado=$($out.Count)"
exit 0
