# R6.5 — Aplicação hospedada em São Paulo (2026-12-14)

Branch: `sct/r5-integrated`. CLI: **3.2.0** (`npx supabase@3.2.0`). Destino: Sistema Coordenado de Transporte (SP), sufixo `mjwn`, região `sa-east-1`, Postgres 17.12, plano Free da organização. Ohio não foi usado. `db reset --linked` não foi executado. Nenhum arquivo histórico foi editado.

## Autorização

Nestor Gabriel homologou a R6.3, aprovou a R6.4 local e autorizou a aplicação das 83 migrations somente em São Paulo, com a ressalva da segunda cópia física antes de dados reais.

## Preflight

| Check | Resultado |
|-------|-----------|
| Custódia | `%LOCALAPPDATA%\SCT\R6.3\custody\sct-r63-20261214T030319Z.tar.aes`, 20512 bytes, cabeçalho `Salted__` |
| CA DER | `807025AD50D4ED219D2C9C7D299C004F824EB00CF7F65AFEF607D07B72E6CAFA` |
| Integridade local | PASS 83/83, agregado `8343dfad6827dd6666eab823463e9c6172b4393614eb379e294053fb6e9bf3ef` |
| Catálogo antes do push | histórico SCT ausente, 0 tabelas `public`, 0 usuários, 0 buckets, 11155123 bytes |
| TLS | `verify-full` permanece obrigatório; a CLI autenticada fez o push |

O estado relevante coincidia com o snapshot R6.3. Não houve novo backup.

## Dry-run

`db push --dry-run --remote=<sufixo mjwn> --skip-vault --yes`, início da lista `20261009160000_initial_schema.sql`, fim `20261213005021_r54_legacy_summary_lateral.sql`. 83 arquivos, na ordem do diretório. Sem `--include-seed`. Sem alteração de infraestrutura externa.

## Aplicação

| Campo | Valor |
|-------|-------|
| Início UTC | 2026-12-14T04:29:45Z |
| Término UTC | 2026-12-14T04:30:12Z |
| Duração | 27 s |
| Exit | 1 |
| Arquivo que falhou | `20261210161937_r44b2_financial_capture.sql` |
| Erro | `R44_CAPTURE_CONTEXT` (`SQLSTATE P0001`) no primeiro `DO` |

O comando confirmou o destino pelo nome São Paulo e pelo sufixo `mjwn` antes de aplicar. Não houve segundo push.

## Prefixo gravado

O histórico remoto ficou com **72** versões. A primeira é `20261009160000`. A última é `20261209212729` (`r42_fixed_helper_search_path`). A migration que falhou **não** está no histórico: a transação dela foi desfeita.

Depois da parada, no mesmo projeto: `current_user` e `session_user` são `postgres`; `postgres` não é superuser; o executor não tem `CREATE` no schema privado; `postgres` pode `SET ROLE` no executor; a versão `20261209212729` existe; 0 usuários em `auth.users`; 0 objetos de Storage; o bucket `payment-receipts` existe e `public=false`; 28 tabelas em `public`; tamanho 16479923 bytes. Não há dados operacionais.

## Causa

O guard da migration exige, entre outras condições que agora estão satisfeitas, `count(*) = 72` em `supabase_migrations.schema_migrations`. Essas condições estáticas conferem **depois** do rollback. A exceção disparada é a do guard de contexto, não `R44_CAPTURE_BODY_DRIFT`. A diferença possível dentro da transação do `db push` é a própria versão em aplicação já visível, o que tornaria a contagem 73. O ensaio local da R6.4 passou com a mesma CLI porque o runner local não apresenta essa contagem ao corpo.

O mesmo tipo de contagem exata aparece, e ainda não foi executado, em:

| Arquivo | Contagem exigida |
|---------|------------------|
| `20261210161937_r44b2_financial_capture.sql` | 72 |
| `20261211001500_r44b2_capture_nestloop.sql` | 73 |
| `20261211004500_r44b2_passage_passengers_passage_idx.sql` | 74 |
| `20261212020618_r53_contextual_colo_seat_occupancy.sql` | 78 |
| `20261212065635_r54_capture_generic_plan.sql` | 79 |
| `20261212151320_r54_receipt_gc.sql` | 80 |

Uma migration nova não consegue rodar antes desse arquivo. Corrigir o guard exige alterar um arquivo histórico ou uma decisão explícita do operador. Não houve repair, exclusão de objetos, `db reset --linked` nem restore hospedado.

## Efeito nas etapas seguintes

R6.5 não está homologada. R6.6, R6.7, R6.8, R6.9, R6.10, R6.11 e R6.12 não foram executadas. A segunda cópia física do backup continua obrigatória antes de dados reais. R7 e F5 não foram iniciadas.

## Correção posterior

A hipótese de contagem deste arquivo foi testada na R6.5.1 e não é a causa do push. O predicado que falha é `session_user <> 'postgres'`, porque a CLI 3.2.0 sem `--password` conecta como `cli_login_*` e só então faz `SET SESSION ROLE postgres`. A prova, a paridade 72→83 e o procedimento de retomada estão em [r651-apply-block-20261214.md](r651-apply-block-20261214.md). São Paulo não foi alterado de novo.
