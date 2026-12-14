# R6.5.1 — procedimento de retomada hospedada. Nao executa push, repair nem dump.
# A causa comprovada esta em docs/r651-apply-block-20261214.md.
# O push sem --password conecta como cli_login_* e faz SET SESSION ROLE postgres.
# session_user continua sendo o papel de login, e os guards M73, M74, M75, M80 e M82
# exigem session_user = postgres. Por isso a retomada usa --password.
# Este script nunca coloca senha em argumento, arquivo ou saida.

$ErrorActionPreference = 'Stop'

Write-Output 'R6.5.1 retomada hospedada: este script nao executa nada no projeto remoto.'
Write-Output 'Bloqueios que permanecem:'
Write-Output '1. ChatGPT ainda precisa liberar o mecanismo.'
Write-Output '2. O backup logico do estado com 72 migrations ainda precisa ser feito e cifrado, separado do snapshot vazio da R6.3.'
Write-Output '3. Nao usar repair para pular migration.'
Write-Output '4. Nao usar db push sem --password. Esse caminho cria cli_login_* e falha em R44_CAPTURE_CONTEXT.'
Write-Output 'Comando oficial, digitado pelo operador no console, com a senha somente no prompt:'
Write-Output 'npx supabase@3.2.0 db push --yes --skip-vault --remote=<ref de Sao Paulo> --password'
Write-Output 'CLI permanece 3.2.0. Sem --include-seed. Sem Ohio. Sem db reset --linked.'
exit 2
