# R6 — CAPTURE / PostgreSQL 57014 investigation

Date: 2026-12-13. Branch: `sct/r5-integrated`. **No timeout↑. No volume↓. No security weaken.**

## 1. Incident under review

| Field | Value |
|-------|-------|
| Tip | `e30c61c` (docs-only vs green `b34d0a9`) |
| Job | realtime-transport `151086041341` |
| Stage | `r42c2b_root_volume_baseline_warm` |
| Signal | PostgREST `code=57014` · `R42C2B_OPEN mode=event … elapsed_ms=8012` |
| Cascade | R5.2 J01/J02 `TimeoutException` 3m after F7 aborted |
| Same job prior | `R54_M82_INSTALLED_CAPTURE … elapsed_ms=1470` (healthy) |
| Diagnostics | db/rest `statement_timeout: 1`; realtime healthy |
| Retrigger | empty `ed571e4` → **11/11** |

Classification: **CI flake / product stress residual**, not R6 documentary regression.

## 2. What CAPTURE is

`sct_financial_snapshot_private.open_snapshot` materializes a financial graph for an event into private snapshot rows, then pages out. CI stress volume: **5001** active roots → **25013** rows / **251** pages. Fixed SQL `statement_timeout='8s'` inside the live harness path (unchanged). App Beta pilot target remains ~100 passengers — this 5001 path is a **local CI stress gate**, not Free-plan hosted load.

## 3. Evidence-backed cause hypothesis

### Primary hypothesis (high confidence)

**Original (pre-M82) RLS shape on financial tables, after identity-candidate restore, under runner contention, exceeds the fixed 8s statement timeout during event-wide OPEN.**

Supporting evidence:

1. **Same job contrast:** M82 installed CAPTURE completed in **1470 ms**; immediately after `setIdentityCandidate(false)` restores original policies, warm OPEN hit **57014 ~8012 ms** (`tool/ci/realtime_private_r21_live_test.dart` around the `r42c2b_root_volume_baseline_warm` step).
2. **M82 intent:** `20261212212959_r54_financial_identity_sets.sql` rewrites correlated `EXISTS`/`is_event_*` predicates into `event_id IN (SELECT … FROM events WHERE …)` forms — historically shown to cut capture latency dramatically when installed.
3. **Warm is preparatory, not acceptance:** comments require a disposable warm OPEN + re-ANALYZE after policy restore before the timed baseline; warm itself still executes the real RPC under Postgres 8s `statement_timeout`, so contention can fail the stage before the timed gate.
4. **Historical lineage:** R4/R5 docs repeatedly show 5001-root OPEN cancelling at ~8004–8013 ms with db/rest `statement_timeout`, while independent projection/staging/generic-plan SQL often completes in ~2–3 s — capture path cost dominated by **authorized multi-relation materialization under live JWT/RLS**, not a simple table scan.
5. **Already-shipped mitigations still in tree:** nest-loop LATERAL (`20261211001500`), `force_generic_plan` on `open_snapshot` (`20261212065635` / M80), M82 identity sets, warm+ANALYZE sequence, failure-only diagnostics — none raise the 8s budget.

### Secondary factors (medium)

| Factor | Role |
|--------|------|
| Shared CI CPU / IO noise | Explains intermittency (same tip class greens elsewhere) |
| Cold vs warm plan cache | Warm after policy swap is a **different plan** than M82 path; first original-RLS OPEN can be worst case |
| PostgREST wrapping | Surfaces SQLSTATE 57014 as HTTP error; not a separate PostgREST bug |
| Concurrent suite load | Same Dart process continues heavy work; advisory/contention historically documented |

### Rejected / not claimed

| Claim | Why rejected |
|-------|--------------|
| R6 docs caused 57014 | Delta was tracker text only |
| Need timeout↑ | Violates hard gate; masks residual |
| Need volume↓ | Violates hard gate |
| Hosted Free Beta will hit this | Pilot ~100 pax ≪ 5001 CI stress |

## 4. Mitigations already in tree vs residual

| Mitigation | Status | Effect |
|------------|--------|--------|
| Nest-loop LATERAL capture body | Released migration | Reduces join blow-ups |
| `plan_cache_mode=force_generic_plan` on open_snapshot | Released (M80) | Stabilizes plan choice |
| M82 identity-set RLS rewrite | Released | Fast path when installed |
| Warm OPEN + ANALYZE before timed baseline | Harness | Reduces cold-plan surprise |
| Failure-only sanitized diagnostics | Harness | Classify without secrets |
| Empty tip retrigger after docs flake | Process | Recover CI without product change |

**Residual risk:** After temporarily restoring original RLS for baseline comparison, warm OPEN can still 57014 under contention. Mandatory timed baseline then never runs; suite aborts. Risk is **CI stress residual**, documented since R4/R5 — not a new R6 defect.

## 5. Recommended monitoring (no spend)

1. Grep CI logs for `R54_M82_INSTALLED_CAPTURE elapsed_ms=` and `R54_ROOT_ORIGINAL_WARM elapsed_ms=` / `57014`.
2. Keep `R42C2B db/rest diagnostic_counts` on failure.
3. Track flake rate of docs-only tips separately from functional tips.
4. Hosted Beta: monitor Dashboard DB CPU and slow queries only if/when remote exists — do not run 5001 CAPTURE on Free.

## 6. Decision for R6 offline work

- **No code fix justified** this turn: flake already recovered on empty `ed571e4`; root cause class understood; changing RLS/timeout/volume forbidden without stronger product justification.
- Document residual; keep empty-retrigger policy for docs-only tips.
- Do **not** claim CAPTURE SLA or cold-path guarantee.

## 7. Local re-proof this environment

Docker **unavailable** in the earlier agent VM. Authority remains the GitHub job, not a local re-run of the 5001 CAPTURE.

## 8. Recurrence on the R6.3 docs tips

| Tip | Realtime | Recorded signal |
|-----|----------|-----------------|
| `7720cd5` | failure | docs tip; empty retrigger `b827a4e` was cancelled by the next merge |
| `876edbb` | failure, job `151374265645`, step 17 | commit `1918e38` records warm OPEN after M82→original RLS, ~8004 ms, SQLSTATE 57014 |
| `533df41` | **success**, job `151381884553`, step 17 success 03:54:30Z–04:06:29Z | diagnostics step skipped; 57014 did not recur |

No timeout was raised, no volume was reduced, and no assert was weakened. The 8s `statement_timeout` stays the gate. Step 17 is the step that greps the CAPTURE markers, including the fixed 8s root-volume path. It passed on this tip, so there is no failing assertion to change. The log body remains 403 without a token, so the millisecond line was not re-read; the job conclusion is the evidence. The residual class on docs-only tips remains. An empty retrigger is not a fix and was not used for `533df41`.

## 9. Recurrence — R6.12 checkpoint `9b15c87` (job `151686630996`)

| Field | Value |
|-------|-------|
| Workflow | realtime-transport (hosted smoke) |
| Job | `151686630996` |
| Stage | `r42c2b_root_volume_baseline_warm` |
| Signal | `R42C2B_OPEN mode=event outcome=error postgrest code=57014 elapsed_ms=8006` |
| M84 on São Paulo | **not applied** (83/83 historical only) |

**Interpretation (unchanged class):** warm OPEN after identity-candidate restore still executes `open_snapshot` under the fixed **8 s** SQL `statement_timeout` with **5001** roots / **25013** rows. ~8006 ms is consistent with statement cancel, not PostgREST misconfiguration. Allow-public Realtime was already disabled by the operator; this failure is independent of Realtime public join policy.

**Required follow-up (R6.12):** collect failure-only diagnostics when the stage reds (`R42C2B db/rest diagnostic_counts`, plan/hash markers already in harness); run the same warm stage on a **local disposable 83-migration** database with and without **M84 candidate** applied to see whether session-gate / receipt-path changes shift capture latency (expected: negligible for OPEN path). No timeout↑, no volume↓, no assert weaken.

**M84 local latency note (2026-12-14):** M84 candidate SQL proof on disposable `83|20261213005021` does not install identity-set RLS; CAPTURE comparison remains **M82-installed vs original RLS**, not “São Paulo + M84”.


## 10. Medições atualizadas — 144ae296 (15/12/2026)

Fonte: Realtime job 152707073540. M82 instalada 1128 ms; controle histórico inicial 6856 ms; warm CAPTURE 8036 ms (57014). A original: 8027/8005/8005 ms, todas canceladas. B M83: 5495/5585/5460 ms; C M84: 5026/4926/4838 ms; D rollback: 5584/5500/5518 ms. As nove medições bem-sucedidas mantiveram 25013 linhas e 251 páginas. Tempos cancelados são duração até erro, não latência de execução completa. Comparação de componentes original/M82: roots 430.747/143.167 ms; days 3611.054/610.557 ms; allocations 1867.996/1365.864 ms. Diferença observada em days: 3000.497 ms (aprox. 83.1% menor na variante otimizada); medições isoladas não são aditivas nem demonstram causalidade. Ambos os modos de plano da consulta histórica completa falharam. M84 integrada e rollback exato passaram; J11 passou. R6 não encerrada. Recomendação: priorizar perfil de desempenho de days em banco descartável, com consulta e configuração homologadas intactas; não repetir CI sem mudança ou hipótese verificável. Sem stack Docker/PostgreSQL local disponível nesta sessão, não há nova medição de banco nem correção causal demonstrada. Novo teste offline do verificador: 12/12 casos, incluindo 8000/8001 ms, volume, falha, paridade e cardinalidade do conjunto de medições. Não substitui benchmark, não altera parser ou gate histórico. Sem aumento de limite, redução de volume, mudanças de políticas ou migrations.


## 11. Comparação longitudinal de execução (15/12/2026)

Fonte: logs Realtime 152061788560 (HEAD 7b99cf5, verde) e 152707073540 (HEAD 144ae296, vermelho). Duas coleções completas de 12 medições verificadas, volumes exatos nas respostas bem-sucedidas. Valores em ms; média somente para operações concluídas, não para cancelamentos.

| Cenário | Verde: sucesso | Verde: média ms | Vermelho: sucesso | Vermelho: média ms | Variação |
|---|---:|---:|---:|---:|---:|
| A_original_rls | 3/3 | 5569.0 | 0/3 | N/A (canceladas) | N/A |
| B_m83_identity | 3/3 | 3548.0 | 3/3 | 5513.3 | 55.4% |
| C_m84_applied | 3/3 | 3245.7 | 3/3 | 4930.0 | 51.9% |
| D_m84_rollback | 3/3 | 3581.3 | 3/3 | 5534.0 | 54.5% |

No job vermelho A cancelou em 8027/8005/8005 ms, sem observação do tempo final. B/C/D também ficaram aproximadamente 52–55% mais lentos no job vermelho, mesmo aprovados: existe efeito de execução compartilhado entre cenários, sem prova de qual fator ambiental ou de carga o explica. Não é suficiente atribuir toda a variação exclusivamente ao componente days. Em days, shared_hit histórico foi 260209 e 260200, com 0 leituras de disco em ambas as amostras; tempos 2225.778 e 3611.054 ms. O volume de acesso a buffers praticamente igual com tempo diferente indica custo por execução variável, não demonstra causa interna. Medições isoladas não são aditivas.

Próxima prova: reproduzir o benchmark de desempenho existente em stack descartável autorizada e registrar comparabilidade de recursos e fases usando métricas já disponíveis. Manter consultas, dados, contexto, critérios e limite de oito segundos intactos. Nenhuma hipótese causal homologada e nenhum teste obrigatório substituído. Sem Docker/PostgreSQL disponíveis na sessão ChatGPT; não houve nova execução de banco.

Regressão offline: 12/12 casos executados em cópias dos arquivos de HEAD 1ae9408, com blobs Git conferidos (6332c42d9c555337d3fee4a39c8569f4f29d747e e 7470484896b0c3e6357b41d9f65db795597df4cb). Inventário: 83/83 nomes, tamanhos e blobs Git iguais; inventário SHA-256 sem alteração. Matriz: 49 referências localizadas em oito arquivos/commits (28 intervalos, 19 marcadores literais, dois gerados), 41 dimensões vinculadas e nenhuma homologação individual definitiva. Candidato documental sem alterar produção, migrations, testes ou limites; não integrar durante gates ativos.


## 12. Recorrência confirmada — 1ae9408 (15/12/2026)

Realtime 152742697413: verificador offline 12/12 aprovado no próprio CI; 14 marcadores M83 e J11 aprovados. M82 instalada 1211 ms, controle histórico inicial 6990 ms, warm posterior 8037 ms (57014). CAPTURE: 12 medições únicas, nove respostas completas com 25013 linhas e 251 páginas; três cancelamentos históricos. M84 integrada e rollback exato aprovados, porém job Realtime reprovado. Database 152742696198: 1075 pgTAP/46 suítes, fingerprints 77 exatos e provas prioritárias e de criação concorrente aprovadas. Flutter 1518 testes e 191 apontamentos históricos; builds Android/Windows, Firebase e Keystore aprovados; 10/11 jobs considerando quatro já conferidos.

| Cenário | Rodadas ms | Sucesso | Média de concluídas ms | Variação vs verde 152061788560 |
|---|---:|---:|---:|---:|
| A_original_rls | 8025 / 8005 / 8005 | 0/3 | N/A — canceladas | N/A |
| B_m83_identity | 5611 / 5603 / 5663 | 3/3 | 5625.7 | 58.6% |
| C_m84_applied | 5003 / 5039 / 4998 | 3/3 | 5013.3 | 54.5% |
| D_m84_rollback | 5655 / 5641 / 5641 | 3/3 | 5645.7 | 57.6% |

Componentes histórico/M82 (ms): roots 440.724/145.993, days 3691.196/601.877, allocations 1934.732/1373.412. days histórico novamente 260200 shared_hit e zero shared_read; tempo 3.69 s contra 3.61 s no checkpoint vermelho anterior. Em 13 amostras de contadores (warm + 12 rodadas), runner_nr_throttled=0 e host_steal_ticks=0 em todas; pressão CPU some entre 5178 e 19649 us nas janelas observadas. Esses contadores não demonstram throttling ou steal nas amostras, mas não excluem diferenças de hardware, frequência, processos ou carga. Modos de plano custom e generic históricos completos cancelaram. O padrão se repetiu em dois checkpoints consecutivos; não classificar como incidente isolado nem atribuir causa a contenção sem prova. Próxima investigação deve medir o benchmark inalterado e o consumo de CPU em ambiente descartável comparável; nenhuma mudança de consulta, política, identidade, volume ou limite justificada nesta sessão. Não há nova reprodução local do banco. Não reexecutar apenas para obter resultado verde.


## 13. Checkpoint verde 387f704 — 15/12/2026

6/6 workflows, 11/11 jobs concluídos com sucesso. Realtime 152757230315: R612_CAPTURE_CHECKER 12/12; CAPTURE 12/12 assinadas com volume exato; 14 paridades M83, J11, M84 integrada e rollback exato aprovados. Database 152757231632: 1075 pgTAP/46 suítes, catálogo 77 exato, provas prioritárias e criação concorrente aprovadas. Flutter 1518/191; 103 contratos offline; Firebase, Keystore e demais builds aprovados. Inventário 83/83 nomes, tamanhos e blobs Git coincidentes. Matriz 49 referências/41 dimensões, sem homologação individual definitiva.

A: 6685/6635/6631 ms (pior 6685, margem 1315 ms); B: 4147/4118/4114; C: 3689/3651/3635; D: 4137/4127/4153. M82 instalada 877 ms; controle histórico inicial 5203 ms. R612_EARLY_COMPONENT não acionado. Componente days histórico 2794.668 ms, 260206 shared_hit, zero shared_read. Os 13 contadores não registraram throttling. Comparando 1ae9408 com 387f704, tempos médios concluídos B/C/D caíram 26.65%/27.03%/26.69% aproximadamente; CPU agregada nas janelas caiu também, mas não é métrica exclusiva do PostgreSQL. O cenário A foi censurado nas duas execuções vermelhas, portanto não calcular melhora percentual da latência completa. A oscilação se repete sem alteração funcional entre os checkpoints mais recentes. Causa definitiva não demonstrada.

Registro estruturado: [r612-capture-benchmark-observations-20261215.json](r612-capture-benchmark-observations-20261215.json), extração offline de quatro logs (48 medições, 52 contadores e 24 medições de componentes), validação de cardinalidade/volumes, médias apenas das operações concluídas. Manter checkpoint 387f704 como baseline verde e não reexecutar CI apenas para obter outra aprovação. Próxima prova causal exige ambiente descartável comparável e medição controlada de recursos, sem alterar o benchmark ou seus gates. R6.12 continua aberta; sem R7/F5, sem alteração hospedada.


## 14. Recorrência anterior às séries A/B/C/D — de2d3ec (15/12/2026)

Realtime 152776259814: R612_CAPTURE_CHECKER 12/12 aprovado. M82 instalada 1485 ms, 25013 linhas/251 páginas; controle histórico inicial cancelado 57014 em 8016 ms. R612_EARLY_COMPONENT executado, sem resíduo de snapshot; componentes isolados concluídos, sem leitura de disco ou temporários nas amostras. As quatro séries A/B/C/D, J11 e as 14 paridades M83 integradas não foram alcançadas. Não adicionar medições inexistentes ao registro das quatro execuções completas. M84 integrada e rollback exato passaram independentemente. Causa definitiva não comprovada. Não modificar consultas, contexto de execução, autorização, volumes ou oito segundos para obter aprovação. Database 152776260443 aprovado e Flutter 152776259909 confirmou 1522 testes, incluindo quatro novos casos financeiros, e 191 apontamentos. Builds Android/Web/Windows, Firebase e Keystore aprovados. Total 10/11 jobs. Baseline integral verde permanece 387f704; novo benchmark controlado depende de infraestrutura descartável. Nenhum rerun solicitado.


## 15. Delimitação da próxima prova de desempenho

Comparação de 387f704 com de2d3ec: sete arquivos alterados, todos documentos e um teste Flutter unitário. Nenhum código de produção, migration ou workflow de benchmark alterado. O novo cancelamento antecipado não comprova regressão introduzida pelos quatro testes financeiros. Inventário 83/83 nomes, tamanhos e blobs Git novamente coincidente. Nos quatro registros completos, o componente days histórico varia de 2225.778 a 3691.196 ms, com 260200–260209 shared_hit e zero shared_read. A variação é real, mas não estabelece causa. Uma nova comparação precisa registrar versão do stack, recursos disponíveis, fase do benchmark, tempos concluídos/cancelados e contadores já coletados, mantendo a configuração de referência e todos os gates. Sem stack descartável local, sem nova medição nem correção causal nesta sessão. Não disparar novo CI exclusivamente por documentos.


## 16. Reavaliação quantitativa dos quatro registros completos

Os quatro tempos isolados do componente days histórico variam por um fator de 1.658 (máximo/mínimo), enquanto o número de acessos a buffers difere por apenas 9 entre os extremos de contagem, com zero leituras de disco nas quatro amostras. Essa comparação é descritiva: volume de buffers semelhante não equivale a equivalência de custo por operação. Nenhuma medição nova de banco, nenhum ajuste no benchmark. Próxima prova depende de stack descartável e coleta comparável; não inferir causa a partir de quatro execuções observacionais.


## 17. Resultado 697df8b (15/12/2026)

Realtime 152790404994: verificador offline 12/12, M82 instalada 1170 ms (25013 linhas/251 páginas), controle histórico inicial 6900 ms, J11 e 14 paridades M83 aprovadas. Warm CAPTURE cancelado 8027 ms, A cancelada 8021/8005/8005 ms. B/C/D 9/9 com volume exato. M84 integrada e rollback exato aprovados. CAPTURE 9/12, CI 10/11.

| Cenário | Concluídas | Média concluída (ms) |
|---|---:|---:|
| A_original_rls | 0/3 | N/A — canceladas |
| B_m83_identity | 3/3 | 5619.3 |
| C_m84_applied | 3/3 | 4931.3 |
| D_m84_rollback | 3/3 | 5578.0 |

Registro JSON ampliado para cinco séries completas: 60 tentativas, 51 concluídas, 9 canceladas; 65 registros de recursos, 30 componentes. A execução de2d3ec, que falhou antes das séries, permanece registrada separadamente na seção 14. Componente days histórico 3644.652 ms e 260200 buffers, sem leituras de disco. O padrão permanece semelhante aos checkpoints vermelhos anteriores; sem prova causal ou alteração no benchmark. Flutter 152790403799: 1523 testes, novo ensaio familiar aprovado; Database 152790403621: 1075 pgTAP/46 suítes. Preservar 387f704 como baseline integral verde. Nenhum rerun solicitado.


## 18. Auditoria 72e23ae — falha antes das séries

Realtime 152807129078: M82 instalada 1487 ms (25013 linhas/251 páginas), warm histórico 57014 em 8006 ms, R612_EARLY_COMPONENT read_only_no_snapshot_leak=true. As 12 operações A/B/C/D, J11 e 14 paridades não alcançadas; não incluir medições inexistentes no JSON das cinco séries completas. Checker 12/12 e M84 integrada/rollback aprovados. Sem causa comprovada, sem alteração especulativa. Relatório de Sérgio aceito no escopo da auditoria independente; testes locais dele não reexecutados. Plano proposto: [reprodução controlada](r612-capture-controlled-reproduction-plan.md). Sem novo CI.


## 11ª série — a0f172b (15/12/2026 BRT)

Realtime 152997879599 / 49671877065, baseline 6/6 workflows e 11/11 jobs. Warm histórico: 5211 ms. Os braços A/B/C/D concluíram 12/12 operações reais, com 25013 linhas e 251 páginas por operação, máximo de 6595 ms e limite inalterado de 8000 ms. J11, 14 paridades M83, M84 integrada descartável e rollback exato passaram. O [inventário](r612-capture-benchmark-observations-20261215.json) agora contém 132 tentativas em 11 séries, 117 concluídas e 15 canceladas. A 11ª série contém as 12 medições, 13 amostras de contadores do runner e seis medições por componente. Nenhum resultado anterior foi substituído.

Não houve prova causal do 57014 nem mudança no plano de reprodução. A stack descartável equivalente não estava disponível nesta sessão. O verde não autoriza reduzir critérios, aplicar M84 em São Paulo nem encerrar R6.12.

## 12ª série — 5a44c30 (15/12/2026 BRT)

[Realtime 153019045809 / 49677891234](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/49677891234/job/153019045809): M82 instalada 1107 ms (25013 linhas / 251 páginas); controle histórico inicial 5982 ms; o posterior R612_CAPTURE_WARM cancelou em 8021 ms com 57014. As doze tentativas reais foram alcançadas:

| Braço | Rodadas (ms) | Resultado |
|---|---|---|
| A, RLS original | 8009 / 8005 / 8005 | 0/3, três cancelamentos 57014 |
| B, M83 identidade | 5394 / 5621 / 5351 | 3/3 |
| C, M84 descartável | 4902 / 4923 / 4730 | 3/3 |
| D, rollback | 5460 / 5408 / 5228 | 3/3 |

As nove conclusões mantiveram 25013 linhas / 251 páginas. Verificador offline 12/12, distinto das operações reais 9/12. J11, 14 paridades M83, prova integrada descartável M84 e rollback exato passaram separadamente. O [inventário](r612-capture-benchmark-observations-20261215.json) preserva as 11 séries anteriores e agora soma **12 séries, 144 tentativas, 126 concluídas e 18 canceladas**. A extração registrou 13 janelas de recursos e seis medições por componente nesta série.

Os diagnósticos do plano efetivo cancelaram tanto no modo custom (8042 ms) quanto no generic (8043 ms); trocar o modo não é correção demonstrada. Os componentes isolados não registraram leitura física de buffers; days foi 3158,762 ms no original e 524,117 ms com a identidade M82 (260200 vs. 75273 hits). Não somar os subplanos como se fossem uma abertura nem atribuir os contadores do runner exclusivamente ao PostgreSQL. Isso delimita o problema no custo do caminho histórico, mas não estabelece a causa da oscilação. O plano controlado permanece aberto, sem stack descartável comparável disponível nesta sessão. Baseline verde a0f172b preservada; sem mudança de timeout, volume, autenticação ou workflow.

## 13ª série: 2baeedc (15/12/2026 BRT)

[Realtime 153036387668 / 49682828619](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/49682828619/job/153036387668): M82 instalada 1168 ms (25013 linhas / 251 páginas), controle histórico inicial 6833 ms, aquecimento posterior 8026 ms com 57014.

| Braço | Rodadas (ms) | Resultado |
|---|---|---|
| A, RLS original | 8021 / 8005 / 8005 | 0/3, três cancelamentos 57014 |
| B, M83 identidade | 5540 / 5453 / 5442 | 3/3 |
| C, M84 descartável | 4858 / 4879 / 4934 | 3/3 |
| D, rollback | 5531 / 5545 / 5562 | 3/3 |

As nove conclusões mantiveram 25013 linhas / 251 páginas. Verificador offline 12/12; operações reais 9/12. J11, as 14 paridades M83, a prova integrada M84 descartável e rollback exato passaram separadamente. O inventário soma 13 séries, 156 tentativas, 135 conclusões e 21 cancelamentos, preservando as 12 séries anteriores. Nesta série: 13 janelas de recursos e seis componentes. Os planos efetivos custom e generic cancelaram (8046 e 8043 ms). Days histórico: 3561,364 ms e 260200 hits, sem leitura física de buffers; identidade M82: 592,319 ms, 75273 hits. Os dados não demonstram a causa da oscilação, nem substituem o plano controlado em stack descartável equivalente, ainda indisponível. Baseline verde a0f172b e limite de 8000 ms preservados.

## 14ª série: 4a78f2b (16/12/2026 BRT)

[Realtime 153356706712 / 49778909663](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/49778909663/job/153356706712): M82 instalada 892 ms, controle histórico inicial 5249 ms. Os quatro braços concluíram as três rodadas:

| Braço | Rodadas (ms) |
|---|---|
| A, RLS original | 6622 / 6589 / 6622 |
| B, M83 identidade | 4143 / 4124 / 4151 |
| C, M84 descartável | 3642 / 3661 / 3644 |
| D, rollback | 4202 / 4159 / 4099 |

Verificador offline 12/12; 12/12 operações reais com 25013 linhas / 251 páginas. Margem mínima 1378 ms sob o limite de 8000 ms. J11, 14 paridades M83, M84 descartável e rollback exato confirmados. A série contém 13 janelas de recursos e seis medições de componentes; inventário total 14 séries / 168 tentativas / 147 conclusões / 21 cancelamentos. As treze séries anteriores foram preservadas. A nova baseline verde 4a78f2b não invalida os cancelamentos anteriores nem prova a causa do 57014. O plano controlado segue aberto; não houve ambiente descartável equivalente para executá-lo nesta sessão.

## 15ª série: ea2b890 (16/12/2026 BRT)

[Realtime 153395666395 / 49790243869](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/49790243869/job/153395666395): M82 instalada 1082 ms (25013 linhas / 251 páginas); controle histórico inicial 6092 ms; aquecimento posterior cancelado em 8021 ms com 57014.

| Braço | Rodadas (ms) | Resultado |
|---|---|---|
| A, RLS original | 8013 / 8005 / 8004 | 0/3, três cancelamentos 57014 |
| B, M83 identidade | 5245 / 5396 / 5634 | 3/3 |
| C, M84 descartável | 4697 / 4857 / 4881 | 3/3 |
| D, rollback | 5404 / 5322 / 5369 | 3/3 |

As nove conclusões mantiveram 25013 linhas / 251 páginas. Verificador offline 12/12, operações reais 9/12. J11, 14 paridades M83 e M84 integrada descartável com rollback exato passaram separadamente. Inventário: 15 séries, 180 tentativas, 156 concluídas e 24 canceladas; as 14 séries anteriores foram preservadas. A 15ª contém 13 janelas de recursos e seis medições de componentes. Planos efetivos custom e generic cancelaram em 8044 e 8047 ms; days isolado 3152,301 ms no histórico e 522,210 ms com M82, ambos sem leituras físicas de buffers. A causa permanece sem prova; stack descartável equivalente indisponível. Limite de 8000 ms, plano controlado, volumes e baseline 4a78f2b preservados.

## Auditoria 08e4545: falha no aquecimento, sem nova série

[Realtime 153412584213 / 49795160997](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/49795160997/job/153412584213): M82 instalada completou 25013 linhas e 251 páginas em 1450 ms. No aquecimento do caminho histórico, `r42c2b_root_volume_baseline_warm` retornou PostgreSQL 57014 em 8010 ms observados pelo cliente, com o limite de oito segundos inalterado. As doze operações A/B/C/D não chegaram a iniciar; J11 e as 14 paridades M83 desse job também não foram alcançados. O verificador offline passou 12/12. A prova descartável integrada M84 e o rollback exato passaram separadamente. Não anexar esta ocorrência como a 16ª série: permanecem 15 séries, 180 tentativas, 156 concluídas e 24 canceladas.

Nos diagnósticos deste job, days levou 5170,229 ms em full_json_only e 1213,466 ms em full_with_sub, ambos com 142871 hits e zero leituras físicas/temporárias. Em allocations, os tempos foram 4325,195 e 982,910 ms, respectivamente, sem leituras físicas/temporárias. São comparações diagnósticas, não uma proposta de alterar o contexto autenticado. Não demonstram a causa da oscilação. Nenhum ambiente descartável equivalente foi encontrado para a reprodução controlada. Baseline integrada 4a78f2b preservada.

## Auditoria 26e1855: aquecimento histórico não completado

[Realtime 153471447209 / 49812058618](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/49812058618/job/153471447209): M82 instalada completou 25013 linhas e 251 páginas em 1491 ms. O aquecimento histórico retornou 57014 em 8005 ms observados no cliente, antes das 12 operações A/B/C/D, J11 e 14 paridades M83 desse job. O verificador offline passou 12/12; M84 integrada descartável e rollback exato passaram separadamente. Sem 16ª série no inventário: 15 séries, 180 tentativas, 156 concluídas, 24 canceladas.

Nos componentes isolados, days levou 5182,735 ms em full_json_only e 1190,066 ms em full_with_sub, com os mesmos 142871 hits e zero leituras físicas/temporárias. Allocations levou 4399,163 ms e 974,129 ms, respectivamente, também sem leituras físicas/temporárias. A associação não estabelece causa; não propõe alteração de autenticação ou do caminho aceito. Plano de reprodução e baseline 4a78f2b preservados.
