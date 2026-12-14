# R6 — Entrega consolidada (auditoria)

HEAD de referência após sincronização: `0497051` e trabalho local subsequente nesta sessão. **R6 integral não está homologada por este agente.**

## Estado aceito

| Item | Evidência |
|---|---|
| R6.1–R6.5 | Homologadas; São Paulo com 83 migrations; tip `20261213005021` |
| Contas sintéticas | 4 banidas; 0 sessões; 0 refresh ativos; 0 objetos Storage |
| M84 | Candidato em `supabase/ci/`; **não aplicado em São Paulo** |
| Android | `build\app\outputs\flutter-apk\app-debug.apk`, Gradle exit 0 (~49 min) |
| Web | `build\web`, exit 0 (sessão anterior) |
| Windows local | Visual Studio ausente; workload **Desktop development with C++** pendente |
| Windows CI | Aprovado no histórico da branch |
| Backend padrão | `SCT_BACKEND=local` inalterado |
| Realtime SP | Operador desligou **Allow public access**; join público anônimo recusado (`phx_reply` error) |
| Backups | Criptografados; **segunda cópia física** ainda obrigatória |

## M84 — diff funcional (candidato)

Arquivos: `supabase/ci/r612_m84_session_gate.sql`, `r612_m84_session_gate_test.sql`, `r612_m84_session_gate_rollback.sql`, `tool/ci/r612_m84_local_proof.sh`, `tool/ci/r612_m84_http_proof.py`.

- `CREATE OR REPLACE` em `can_access_receipt_storage_path` **sem mudar OID**; três políticas dependentes verificadas no teste.
- Grant de `sct_session_private.session_is_live()` ao **owner** da função de comprovante (commit `8b5da81`).
- `pgrst.db_pre_request = public.sct_reject_revoked_session` no papel `authenticator`.
- Sessão: `auth.sessions` + `banned_until` + claims; `anon` e `service_role` isentos no gate.
- Policy restritiva opcional em `realtime.messages` para ambiente descartável com M84.
- Marcador `/tmp/sct-m84-disposable` + histórico 83/83 obrigatórios para apply.

Provas descartáveis executadas nesta missão:

- `PGPORT=54342 bash tool/ci/r612_m84_local_proof.sh` → **PASS** (apply, assertivas, rollback).
- PostgREST HTTP (sessão anterior): vivo 200; revogado 403 `SESSION_REVOKED`; rollback restaura 200.

Pendentes antes de autorizar hospedagem:

- Storage API real com upload de objeto novo (coordenador) e negativas (caphelp, externo) no stack completo + M84.
- Realtime com M84: WebSocket após revogação e cache (só descartável com Realtime + gate).
- Medição de regressão CAPTURE com candidato aplicado localmente (sem alterar limite 8 s).

## R6.6 — Autenticação

Separado e comprovado em rodadas anteriores: confirmação administrativa ≠ link; `generate_link` + verify + login com a mesma senha.

**Callback e sessão pelo app:** `lib/core/config/auth_redirect.dart` usa `Uri.base.origin` na web e deep link `com.projeto_nestor.transport_logistics://login-callback/` no mobile. Exige URL de redirect cadastrada no painel Auth de São Paulo. Bloqueio atual: redirect efetivo do hosted aponta para `localhost:3000` se não houver override; callback local HTTP não recebeu o fragmento na prova anterior.

**Intervenção humana:** cadastrar redirect do operador (ex. origem do `flutter run -d chrome` ou deep link) no Dashboard Auth; depois exercitar `supabase_auth_repository` com link real.

## R6.7 — Segurança (amostra hosted)

- SECURITY DEFINER em `public` executáveis por `authenticated`: **77** (consulta catalogo 2026-12-14).
- `peek_environment_invitation` executável por `anon`: **1**.
- Teste M84: `anon` chama `peek_environment_invitation` com token inválido e recebe erro de negócio, não `SESSION_REVOKED`.

Auditoria linha a linha dos 77: pendente de relatório dedicado (search_path vazio, identity, scope) sem migration.

## R6.8 — Storage

Matriz de leitura do ajudante com `SPECIFIC_EVENT` já homologada em São Paulo. Upload coordenador com objeto novo, negativas caphelp/externo, fluxo metadado completo e limpeza com histórico: **pendente** de nova execução `r612c-*` (contas banidas impedem reutilizar usuários `r612b`; exige admin novo ou prova só descartável).

## R6.9 — Realtime

Hosted **sem M84**: `tool/ci/r612_hosted_realtime_public_reject.py` com chave pública via ambiente → join em `realtime:public:test` → **rejeitado** (`phx_reply`).

Provas CI completas continuam em `.github/workflows/supabase-realtime-validation.yml` (stack local). Push/FCM/worker: desligados.

## R6.10 — CAPTURE 57014

Causa documentada em `docs/r6-capture-57014-investigation.md` (OPEN morno pós-M82, RLS original, ~8 s). Sem aumento de timeout, sem redução de volume, sem commit vazio.

## R6.11 — Beta prep

- Android: não repetir build de 49 min; APK existente com `--dart-define-from-file` (chave pública, `SCT_AUTH_MODE=supabase`).
- Web: servir `build/web` e validar inicialização Supabase com defines; integração manual pendente se defines não estiverem no artefato sem rebuild.
- Windows: `flutter doctor -v` — único problema = Visual Studio; instalação não executada (restrição do operador).

## R6.12 — Gates numéricos preservados

83 migrations, M82/M83, 1518 Flutter, 1075 pgTAP baseline, 191 infos, 103 contratos offline, 6 workflows / 11 jobs — **não alterados nesta sessão**.

## Checkpoints publicados

- `9360c89` / `533739c` / `592e186` — M84 e banimentos.
- `0497051` — correções M84 (owner OID, LF, grants).
- Próximo: commit desta entrega + peek no teste + smoke Realtime hosted + doc consolidado.

## Não executado (restrições)

- Aplicar M84 em São Paulo.
- Ohio, SMTP, Beta publish, Push/FCM, R7/F5, cobrança, dados operacionais reais.