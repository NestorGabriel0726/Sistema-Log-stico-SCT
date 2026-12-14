# R6.5.2 preflight for the hosted resume. It never runs db push or repair.
# Password: type it only at the prompt. The process keeps it in SUPABASE_DB_PASSWORD.
# Do not pass --password on the command line. An empty password still mints cli_login_*.
# --remote=<ref> ignores SUPABASE_DB_PASSWORD. Bare --remote uses the linked project.

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$mig = Join-Path $repo 'supabase\migrations'
$expected = [ordered]@{
  '20261210161937_r44b2_financial_capture.sql' = '0d96f0db07b877f2603750d2e5b9209cd68a676f624c163773d81360598e71b9'
  '20261211001500_r44b2_capture_nestloop.sql' = '27b54327aee86dc8cddec94cb87b4f942876c24c1c7ba2a699713e596257f243'
  '20261211004500_r44b2_passage_passengers_passage_idx.sql' = '26c1daf206fc777e4d5379e745bd1b69b87db1caafae147c1027c4ca5f64bd78'
  '20261211013000_beta_inapp_push_suspend.sql' = '4818a450291af0e44277e49ec7a324fecc61a99c5e0798a09b484e8ab07af1ee'
  '20261211020000_beta_inapp_open_context_block.sql' = '408ae6b73dfbc71f260345ce5fc8eac99288792a2f3abd8807b1b310cc2bba90'
  '20261211023000_beta_inapp_expand_gate.sql' = 'c41681d056f1eabb5b68d4f320980b412bff7690e7654003128ffeea27773ae2'
  '20261212020618_r53_contextual_colo_seat_occupancy.sql' = 'afb2d66e212e311d386f21b21bcec2ed25b08ea353e7690d98b491eef25dda94'
  '20261212065635_r54_capture_generic_plan.sql' = '47977ad6de3b1d433135cce2d359b0ff2cc7ec1222d22f16e958dc5fb40158a1'
  '20261212151320_r54_receipt_gc.sql' = 'e8736e305d4915f487fd14301859201d6d9d951fb8a4f3b3cfee5d62cf3d5c52'
  '20261212212959_r54_financial_identity_sets.sql' = '16ed9b5adf72e2f7c13c5baf50533229b295490e19d5584118a5a1c771222922'
  '20261213005021_r54_legacy_summary_lateral.sql' = '7a335834a3e34a7a74795d8b985c8093440d40f4cad393dc96d83c91588b5256'
}
$files = Get-ChildItem -LiteralPath $mig -Filter '*.sql' | Sort-Object Name
if ($files.Count -ne 83) { Write-Output "RECUSA: migrations=$($files.Count)"; exit 2 }
if ($files[0].Name -ne '20261009160000_initial_schema.sql') { Write-Output 'RECUSA: prefixo inicial'; exit 2 }
if ($files[71].Name -ne '20261209212729_r42_fixed_helper_search_path.sql') { Write-Output 'RECUSA: prefixo das 72'; exit 2 }
$pending = @($files | Select-Object -Skip 72)
if ($pending.Count -ne 11) { Write-Output 'RECUSA: pendentes'; exit 2 }
for ($i = 0; $i -lt 11; $i++) {
  $name = $pending[$i].Name
  if (-not $expected.Contains($name)) { Write-Output "RECUSA: arquivo inesperado $name"; exit 2 }
  $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $pending[$i].FullName).Hash.ToLower()
  if ($hash -ne $expected[$name]) { Write-Output "RECUSA: hash $name"; exit 2 }
}
Write-Output 'Hashes das 11 pendentes conferem. Prefixo local termina em 20261209212729.'
Write-Output 'Destino unico: projeto yrueskoitzobtcqjmjwn, regiao sa-east-1, banco postgres.'
Write-Output 'Nao execute um segundo db push ao mesmo tempo. A CLI nao serializa o projeto remoto.'
Write-Output 'Nao use repair. Se o SQL commitou sem linha no historico, pare e comprove o catalogo.'
if ($env:PGSSLMODE -ne 'verify-full') {
  Write-Output 'RECUSA: exporte PGSSLMODE=verify-full antes da CLI. O padrao dela e verify-ca, sem checagem de hostname.'
  exit 2
}
if ([string]::IsNullOrWhiteSpace($env:PGSSLROOTCERT)) {
  Write-Output 'RECUSA: exporte PGSSLROOTCERT para o CA oficial ja conferido.'
  exit 2
}
if (-not (Test-Path -LiteralPath $env:PGSSLROOTCERT)) {
  Write-Output 'RECUSA: PGSSLROOTCERT nao existe.'
  exit 2
}
Write-Output 'Este preflight nao envia migrations.'
Write-Output 'Identidade exigida na sessao da CLI com senha nao vazia: current_user=postgres, session_user=postgres, current_database=postgres.'
Write-Output 'Comando, depois da liberacao, no diretorio linkado a Sao Paulo, com SUPABASE_DB_PASSWORD definido pelo prompt:'
Write-Output 'npx supabase@3.2.0 db push --yes --skip-vault --remote'
exit 2
