# R6.5.3 — Retomada controlada em São Paulo

Partida: `506df6c55558d54dd05bef037dcbc531bce7d5aa`.
Projeto `yrueskoitzobtcqjmjwn`, região `sa-east-1`, organização Nestor Solutions, plano Free, PostgreSQL 17.12, `ACTIVE_HEALTHY`.
Ohio não foi consultado. Não houve `repair` nem `db reset --linked`. Nenhuma migration histórica foi editada. R6 não está homologada.

## Custódia do backup das 72 versões

Pacote preservado: `%LOCALAPPDATA%\SCT\R6.5.2\dumps\20261214T052353Z\partial-72.tar.aes` (2.424.864 bytes, cabeçalho `Salted__`).
Manifesto preservado no mesmo diretório. Snapshot vazio da R6.3 preservado: `%LOCALAPPDATA%\SCT\R6.3\custody\sct-r63-20261214T030319Z.tar.aes` (20.512 bytes).
ACL dos dois arquivos: somente `DESKTOP-V7G7DEO\gabri` com controle total. A senha de custódia ficou no prompt do operador e saiu do processo ao fim da conferência.

Hashes conferidos no texto e de novo depois de descriptografar o `.aes` com AES-256-CBC, salt e PBKDF2 de 200.000 iterações:

| Arquivo | SHA-256 |
|---------|---------|
| `roles.sql` | `d41c55c15597a80ab240c4f7df5d62f738917a6105902a409cd3df8f45784713` |
| `schema.sql` | `c14ef9f3ca395fdaa7a94f9b3a3c38effd8aba68cac5dc4c10299a3428724d92` |
| `data.sql` | `1774cb45a851394dcdf8da828aec6a7a56d6ce39906d6cf97a35771fae8e0f36` |

O banco `restore72` continua com esse catálogo: 72 versões, MD5 `5faeb7e8e9ad06bfa87036b5ad2c375b`, 28 tabelas, bucket `payment-receipts` privado. Papéis relevantes, iguais no hospedado antes da retomada e no restaurado: `postgres` e `service_role` com `BYPASSRLS` e sem superuser; `anon` e `authenticated` sem `BYPASSRLS`; `supabase_admin` superuser com `BYPASSRLS`. O restaurado tem 33 memberships. A normalização dos `ALTER ROLE` está em `tool/r6/r653_normalize_roles.ps1`: lê o `roles.sql` selado, desfaz o escape de `COPY` e grava `SET chave TO 'valor'` fora do pacote. Uma execução de prova gerou 16 linhas citadas e nenhuma `statement_timeout=3s`; o arquivo de prova foi apagado. O pacote original não foi modificado.

Depois da descriptografia, o script removeu só as cópias identificadas: os três SQL, o tar e os `.err` de `20261214T052353Z`; `roles.sql` de `20261214T051540Z` e `20261214T052018Z`; `schema.err` vazio; o diretório vazio `20261214T051007Z`. Status: `PASS custody`. A segunda cópia física independente continua pendente antes de dados reais, como o operador já aceitou em caráter temporário.

## pgTAP

A suíte de 1.075 testes com 78 migrations não foi repetida. As falhas das fixtures históricas num banco de 83 migrations permanecem as da R6.5.2: o trigger de colo da M79 aborta `fase_e1a`, e `fase_e1b4` / `fase_e203` refletem cobertura e capacidade posteriores. A cobertura disso está nos scripts de release que o workflow roda depois da suíte, em `supabase/ci/`: colo e capacidade em `r53_contextual_colo_seat_occupancy_candidate.sql` (`R53_INVALID_COLO_CONTEXT`, `vehicle_daily_capacity_summary`), e M80–M83 nos `r54_m8*_checked_in_release.sh`. Esses scripts exigem `GITHUB_ACTIONS=true` e não foram contornados.

## CI e 57014

Os seis workflows e onze jobs do arquivo não foram alterados. Não houve commit vazio. A causa do `57014` permanece a já registrada: o OPEN morno, depois de restaurar o RLS anterior à M82, estoura o `statement_timeout` de 8 segundos sob o volume 5001. No tip `deb0b98`, o retrigger `535df42` registrou cerca de 8008 ms em `realtime-transport`. O limite não foi ampliado. Os logs do run de `506df6c` não foram lidos por este agente.

## Preflight e aplicação

Pré-flight local: 83 arquivos, prefixo até `20261209212729`, hashes das 11 pendentes conferidos, `PGSSLMODE=verify-full`, CA oficial. Projeto linkado: `yrueskoitzobtcqjmjwn`. Senha só em `SUPABASE_DB_PASSWORD`, removida no `finally`. Sem `--password` na linha, sem `--include-seed`, `--remote` sem referência.

Dry-run da CLI 3.2.0, alvo `Sistema Coordenado de Transporte (SP)` · production, exatamente estas 11 versões e nenhuma semente:

`20261210161937`, `20261211001500`, `20261211004500`, `20261211013000`, `20261211020000`, `20261211023000`, `20261212020618`, `20261212065635`, `20261212151320`, `20261212212959`, `20261213005021`.

O push seguinte, no mesmo formato, terminou com `PASS push`.

## Estado hospedado depois do push

| Marcador | Valor |
|----------|-------|
| Versões | 83, `20261009160000` … `20261213005021` |
| MD5 da ordem | `df5ad2b0d18125dfdb60d0a92c31be1e`, igual aos 83 arquivos do repositório |
| Metadados nulos | 0 |
| `auth.users` / `storage.objects` | 0 / 0 |
| Bucket | `payment-receipts`, privado |
| `public` RLS / policies / functions / views / triggers | 28 / 46 / 138 / 6 / 51 |
| Trigger de colo | 1 |
| View `passage_financial_summary` | presente |
| Push enqueue / registro de dispositivo | `false` / `false` |
| Policy em `realtime.messages` | 1 |
| Tamanho do banco | 16.684.723 bytes (16 MB) |
| `postgres` BYPASSRLS | true, sem superuser |

O ensaio local `supabase_db_sct-r64-rehearsal` tem os mesmos 83, os mesmos 28/46/138/6/51 e os mesmos flags de push. Diferenças gerenciadas de plataforma (papéis internos, schemas `auth`/`storage` da imagem) não foram tratadas como deriva do SCT.

Advisors de segurança: `rls_enabled_no_policy` (INFO), `anon_security_definer_function_executable` (WARN), `authenticated_security_definer_function_executable` (WARN). Desempenho: `unindexed_foreign_keys` (INFO), `unused_index` (INFO), `auth_rls_initplan` (WARN), `multiple_permissive_policies` (WARN). Nenhum foi “corrigido” com migration nova nem com relaxamento de regra.

## O que não entrou nesta execução

R6.6 permanece manual: SMTP, OAuth e política de senha no painel. SMTP externo pode gerar custo e não foi contratado. R6.8 não fez upload sintético, para não criar objeto nem usuário. R6.10 não comprou APM; o único sinal hospedado lido foi o tamanho do banco, dentro do Free. R6.11 e R6.12 não publicam Beta. R7–R10 e F5 não foram iniciados.

Scripts: `tool/r6/r653_verify_custody.ps1`, `tool/r6/r653_normalize_roles.ps1`, `tool/r6/r653_hosted_resume.ps1` (para no dry-run), `tool/r6/r653_hosted_push.ps1`.
