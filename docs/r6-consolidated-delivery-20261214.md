# R6 — Entrega consolidada (auditoria)

HEAD de referência: checkpoint auditado `9b15c8772cfdf2586b32ce75d663f8570e0000a6` + trabalho R6.12 nesta sessão (ainda não publicado até commit). **R6 integral não está homologada.**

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

Arquivos: `supabase/ci/r612_m84_session_gate.sql`, `*_test.sql`, `*_rollback.sql`, `r612_m84_catalog_fingerprint.sql`, `tool/ci/r612_m84_local_proof.sh`, `r612_m84_atomic_proof.sh`, `r612_m84_integrated_proof.sh`, `r612_m84_http_proof.py`, `r612_m84_realtime_local_proof.py`, `r612_m84_storage_api_proof.py` (matriz parcial; fixture por env).

- `CREATE OR REPLACE` em `can_access_receipt_storage_path` **sem mudar OID**; três políticas dependentes verificadas no teste.
- Grant de `sct_session_private.session_is_live()` ao **owner** da função de comprovante (commit `8b5da81`).
- `pgrst.db_pre_request = public.sct_reject_revoked_session` no papel `authenticator`.
- Sessão: `auth.sessions` + `banned_until` + claims; `anon` e `service_role` isentos no gate.
- Policy restritiva opcional em `realtime.messages` para ambiente descartável com M84.
- Marcador `/tmp/sct-m84-disposable` + histórico 83/83 obrigatórios para apply.
- Apply/rollback envolvidos em `BEGIN`/`COMMIT`; abort induzido via `sct.m84.induced_abort` não altera fingerprint.
- Rollback restaura `pgrst.db_pre_request` a partir de `/tmp/m84-pre-request.txt` (não sobrescreve hook anterior em silêncio).

Provas descartáveis executadas (2026-12-14):

| Prova | Resultado |
|-------|-----------|
| `PGPORT=54342 bash tool/ci/r612_m84_local_proof.sh` | **PASS** |
| `PGPORT=54342 bash tool/ci/r612_m84_atomic_proof.sh` | **PASS** (fingerprint, induced abort, marker guard) |
| PostgREST HTTP efêmero (sessão anterior) | 200 vivo → 403 `SESSION_REVOKED` → rollback 200 |
| `r612_m84_http_proof.py` | Assertivas `ASSERT_FAIL` em cenários synthetic/gotrue (apenas localhost) |
| `r612_hosted_realtime_public_reject.py` | Exige REST saudável + `phx_reply` ref=1 status=error; rede/TLS → exit 2 |

CI (`supabase-database-validation.yml`, branch `sct/r5-integrated`): `local_proof` + `atomic_proof` + `integrated_proof` (Kong/Auth HTTP + Realtime local; Storage skipped sem fixture).

Pendentes antes de autorizar hospedagem:

- Storage API completo (P3): fixture SQL + usuários Auth reais, GC M81, concorrência, JWT revogado, revogação de atribuição — `SCT_M84_SKIP_STORAGE=1` no CI até fixture existir.
- Realtime hospedado: reexecutar job com script corrigido (57014 em `r42c2b_root_volume_baseline_warm` job `151686630996` permanece classe CAPTURE, ver §9 do doc 57014).
- Medição CAPTURE local com M84 aplicada (sem alterar limite 8 s).

## R6.6 — Autenticação

Separado e comprovado em rodadas anteriores: confirmação administrativa ≠ link; `generate_link` + verify + login com a mesma senha.

**URLs exatas:** ver `docs/r612-auth-callback-urls.md` (web: `http://localhost:8080` / `http://127.0.0.1:8080` alinhados ao servidor de `build/web`; mobile: `com.projetonestor.transportlogistics://login-callback/` e `://invite`).

## R6.7 — Segurança (amostra hosted)

- SECURITY DEFINER em `public` executáveis por `authenticated`: **77** (consulta catalogo 2026-12-14).
- `peek_environment_invitation` executável por `anon`: **1**.
- Teste M84: `anon` chama `peek_environment_invitation` com token inválido e recebe erro de negócio, não `SESSION_REVOKED`.

Consulta reprodutível: `supabase/ci/r612_security_definer_inventory.sql` (colunas schema, nome, owner, ACL, dependências). No disposable 83|20261213005021: **77** em `public` + peek `anon` em `peek_environment_invitation`; relatório narrativo linha a linha ainda não anexado ao doc.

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

## Errata de rastreabilidade — 15/12/2026

O esquema URI correto consta de `lib/core/config/auth_redirect.dart:21`, `android/app/src/main/AndroidManifest.xml:33-34,42-43` e `ios/Runner/Info.plist`: `com.projetonestor.transportlogistics`. A grafia com underscores acima foi corrigida apenas neste documento; nenhuma mudança no código ou na configuração hospedada. O override compilado `SCT_AUTH_REDIRECT_URL` tem precedência inclusive na Web, conforme o resolver (linhas 11–17); a origem dinâmica é o comportamento sem override. O arquivo de URLs da R6.12 foi esclarecido para refletir esse contrato. A prova interativa de callback continua pendente. Compilação CI não é teste de entrega de link em dispositivo físico.
