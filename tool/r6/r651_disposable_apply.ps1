# Aplica arquivos SQL originais num Postgres descartavel, como o papel postgres.
# Nao aceita o alvo de restauracao da R6.3 nem o ensaio da R6.4.
# Nao conecta em projeto hospedado. O lock advisory vale pela sessao inteira do psql.
param(
  [Parameter(Mandatory = $true)][string]$Container,
  [Parameter(Mandatory = $true)][string]$MigrationsDir,
  [Parameter(Mandatory = $true)][int]$ExpectedStartCount
)

$ErrorActionPreference = 'Stop'
$blocked = @('supabase_db_restore-target', 'supabase_db_sct-r64-rehearsal')
if ($blocked -contains $Container) {
  Write-Output "RECUSA: $Container esta protegido."
  exit 2
}
if ($Container -notmatch 'r651') {
  Write-Output 'RECUSA: o nome do container precisa identificar o ambiente descartavel R6.5.1.'
  exit 2
}

$explicit = @(
  '20261210161937_r44b2_financial_capture.sql',
  '20261211001500_r44b2_capture_nestloop.sql',
  '20261211004500_r44b2_passage_passengers_passage_idx.sql',
  '20261212151320_r54_receipt_gc.sql',
  '20261212212959_r54_financial_identity_sets.sql',
  '20261213005021_r54_legacy_summary_lateral.sql'
)

$files = Get-ChildItem -LiteralPath $MigrationsDir -Filter '*.sql' | Sort-Object Name
if ($files.Count -eq 0) { Write-Output 'RECUSA: nenhuma migration.'; exit 2 }

$work = Join-Path $env:TEMP 'sct-r651-apply'
New-Item -ItemType Directory -Force -Path $work | Out-Null
$runner = New-Object System.Collections.Generic.List[string]
$runner.Add('\set ON_ERROR_STOP on')
$runner.Add('SELECT pg_advisory_lock(651651);')
$runner.Add("DO `$`$ BEGIN IF (SELECT count(*) FROM supabase_migrations.schema_migrations) <> $ExpectedStartCount THEN RAISE EXCEPTION 'R651_PREFIX'; END IF; END `$`$;")

$index = 0
foreach ($f in $files) {
  $version = ($f.Name -split '_', 2)[0]
  $name = (($f.Name -split '_', 2)[1] -replace '\.sql$', '').Replace("'", "''")
  $destName = '{0:D4}-{1}' -f $index, $f.Name
  $hostCopy = Join-Path $work $destName
  if ($explicit -contains $f.Name) {
    Copy-Item -LiteralPath $f.FullName -Destination $hostCopy
    $runner.Add("\i /tmp/r651/$destName")
    $runner.Add("INSERT INTO supabase_migrations.schema_migrations(version, name) VALUES ('$version', '$name');")
  } else {
    $body = [System.IO.File]::ReadAllText($f.FullName)
    $wrapped = "BEGIN;`n$body`nINSERT INTO supabase_migrations.schema_migrations(version, name) VALUES ('$version', '$name');`nCOMMIT;`n"
    [System.IO.File]::WriteAllText($hostCopy, $wrapped)
    $runner.Add("\i /tmp/r651/$destName")
  }
  $index++
}
$runner.Add('SELECT pg_advisory_unlock(651651);')
$runnerPath = Join-Path $work 'runner.sql'
[System.IO.File]::WriteAllText($runnerPath, ($runner -join "`n"))
docker cp -- $work "${Container}:/tmp/r651" | Out-Null
docker exec -u postgres $Container psql -d postgres -v ON_ERROR_STOP=1 -f /tmp/r651/runner.sql
exit $LASTEXITCODE
