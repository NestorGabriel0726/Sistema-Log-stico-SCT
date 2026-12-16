# R6 — Living tracker (Supabase São Paulo prep)

**Branch:** `sct/r5-integrated` only. **No merge** to main/freeze. **No R7–R10.** Beta remains in-app-only (Push/FCM/worker real OFF).

Updated: 2026-12-16 (baseline CI verde 4a78f2b; M84 só descartável; R6 integral aberta).

## Authority

- R5 J12 accepted on functional SHA `290f065`; docs aceite `afdb389`.
- R6 authorized on this branch. **R6 NOT integrally homologated.** ChatGPT accepted the disposable-target corrections and local R6.4 at `876edbb`. Portable custody and the CA fingerprint are recorded; Realtime on that tip failed and the numeric CI counts were not read from logs.
- ChatGPT remote packet: [r6-chatgpt-remote-handoff.md](r6-chatgpt-remote-handoff.md).

## HEADs and ancestry

| Role | Value |
|------|-------|
| Tip (last CI green) | `4a78f2b38d9feba9275edf6e779867564f871d0b` (6/6 workflows; 11/11 jobs; CAPTURE 12/12) |
| Baselines verdes anteriores preservadas | `76f52ec7a9a8ac7b6674f4c2eac0b27b75ff6004`, `387f704c1a39bc6b40fe72370ce2b4790365989f` |
| R5 functional | `290f065203d1f164b60313da500661ab137e96bd` |
| R5 docs aceite | `afdb389c5d15a3463e000f5277c9e94eaec3f097` |
| Freeze / Beta ancestors | `92123da` / `9a165e0` OK |

## Stage board

| Stage | Status |
|-------|--------|
| R6.1 Inventory | **Local/doc DONE** — [r61-infra-inventory.md](r61-infra-inventory.md) |
| R6.2 Sizing | **Doc DONE** — [r62-sizing.md](r62-sizing.md) |
| R6.3 Backup/restore | **HOMOLOGADA** pelo operador em 2026-12-14; segunda cópia física pendente antes de dados reais |
| R6.4 Migrations | **Ledger + local rehearsal PASS** (83/83) at `876edbb`; hosted prefix **83/83** |
| R6.5 Homologation env | **HOMOLOGADA** pelo auditor; 83 versões em São Paulo; evidência em [r653-hosted-resume-20261214.md](r653-hosted-resume-20261214.md) |
| R6.6 Auth | **CLASSIFICADA** — JWT antigo ainda lê dados protegidos; `session_is_live()` recusou o snapshot; evidência em [r612-final-gates-20261214.md](r612-final-gates-20261214.md) |
| R6.7 Security/RLS | **AUDITADA** — seis perfis com sessão própria; peek intencional |
| R6.8 Storage | **MATRIZ SINTÉTICA** — ajudante lê e não grava; capitães negados; metadado pelo fluxo normal |
| R6.9 Realtime in-app-only | **PARCIAL** — push continua desligado; Allow public access do painel não conferido |
| R6.10 Perf/monitoring | **AMOSTRA** — 16 MB no Free; sem carga e sem APM |
| R6.11 Beta prep | **LOCAL** — backend padrão permanece local; sem publicação |
| R6.12 Final homologation | **OPEN** — ver [r6-consolidated-delivery-20261214.md](r6-consolidated-delivery-20261214.md) |

## CAPTURE 57014

Investigated: [r6-capture-57014-investigation.md](r6-capture-57014-investigation.md). Recorrências em 144ae296 e 1ae9408; 387f704 integralmente verde. Causa definitiva não demonstrada; preservar limite de oito segundos e não repetir CI apenas para obter verde.

## Offline scripts

- `tool/r6/verify_migration_integrity.sh` (PASS this run)
- `tool/r6/local_backup_restore_dryrun.sh` (SKIP without Docker)
- `tool/r6/hosted_apply_checklist.sh` (safe default)
- Markers: `tool/r6/remote_smoke_markers.md`

## Blockers

- **R6-HOST-AUTH** — administrative connector now available for catalog reads; terminal DB password still operator-custody only
- **R6-BACKUP-AUDIT** — disposable-target corrections and local R6.4 accepted at `876edbb`. Portable AES-256 custody verified. Hosted apply of the 83 migrations is complete. The second physical copy is still required before real data.
- **R6-COST-*** — auto-backup / PITR / anti-pause need Nestor if required

## Latest tests

| Tip | Result |
|-----|--------|
| `535df42` | Empty retrigger after `deb0b98`. `realtime-transport` failed: warm OPEN 57014 ~8008 ms after M82. Timeout not raised. |
| `533df41` | 11/11 success. Realtime step 17 success; 57014 did not recur. Counts 1518/1075/191 not read (logs 403). |
| `876edbb` | 10/11 success; realtime-transport failed (step 17). |
| `1918e38` | empty retrigger after recorded CAPTURE warm 57014 (~8004 ms). Timeout not raised. |
| `844c208` | 11/11 success (older green tip) |
| `ed571e4` | 11/11 success (empty after 57014 flake) |
| `b34d0a9` | 11/11 success (pre-flake package) |
| `e30c61c` | realtime 57014 flake (docs-only) |
| `290f065` | R5 functional accepted |

## Status line

**São Paulo permanece com 83 versões. As quatro contas `r612b` estão banidas, sem sessão e sem refresh token ativo; a congregação e as quatro atribuições revogadas permanecem. A proposta M84 está em `supabase/ci` e foi provada só no banco descartável `sct-r651-repro`; não foi aplicada em São Paulo. O login depois do verify oficial passou com a mesma senha; o callback não recebeu o redirect, que aponta para `localhost:3000`. R6 integral não está homologada. Sem R7/F5.**

## Remote preflight update — 2026-12-13

See [remote preflight evidence](r6-remote-preflight-20261213.md): that paragraph described the gap before the local proof. The hosted apply later completed at 83/83 and R6.5 was homologated. The open items are the final gates in [r612-final-gates-20261214.md](r612-final-gates-20261214.md). No spend.

## R6.3 execution-path decision — 2026-12-13

See section 9 of [backup/restore procedure](r63-backup-restore.md). Public repo + main with no workflows + unverified secrets/protection: no secret-bearing Actions workflow. Trusted operator machine selected, three logical exports and isolated verified restore required. No spend or hosted write; no migration apply, no R7/F5.

## R6.3 local proof — 2026-12-14

Dump `20261214T030319Z` and isolated restore exit 0 are recorded in [r63-execution-20261214.md](r63-execution-20261214.md). ChatGPT accepted the two disposable-target corrections and the local R6.4 rehearsal at `876edbb`. Portable custody is OpenSSL AES-256-CBC with PBKDF2; decrypt exit 0 and the three SHA-256 values matched the manifest before plaintext SQL was removed. DPAPI envelopes remain. No second writable volume. No SSD secure wipe. Hosted apply remains the gate.


## Atualização 15/12/2026 — baseline e pendências

- 387f704: 6/6 workflows, 11/11 jobs; 1518 Flutter, 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, CAPTURE e verificador 12/12, 83 migrations, M84 descartável e rollback aprovados. Registro estruturado de quatro execuções em `docs/r612-capture-benchmark-observations-20261215.json`.
- R6.6: conferência estática do retorno Web/nativo concluída; prova interativa permanece aberta. R6.8/R6.9: provas integradas descartáveis passaram; não equivalem à homologação hospedada. O documento consolidado de 14/12 registra rejeição do canal público; não foi reconsultado o painel nesta sessão.
- R6.11: builds CI Android/Web/Windows aprovados; configuração do artefato e execução em dispositivos reais não comprovadas neste checkpoint. Backend padrão local.
- R6.12: 77 funções inventariadas, 46 suítes indexadas, 49 referências e 41 dimensões vinculadas. Avaliação de aplicabilidade e homologação individual permanecem pendentes. Segunda cópia física de backup permanece obrigatória antes de dados reais. Sem alteração hospedada, sem M84 em São Paulo, sem R7/F5.


## Lote candidato funcional — preparação de aplicativos

Quatro testes adicionais de limites financeiros e roteiro de conferência dos artefatos em `docs/r612-app-artifact-checklist-20261215.md`. Baseline histórica de 1518 preservada; expectativa 1522 se os novos casos passarem. Nenhuma execução Flutter local, nenhum resultado antecipado. Sem publicação, ambiente hospedado ou promoção.


## Resultado de2d3ec (15/12/2026)

1522 Flutter aprovados, quatro novos casos financeiros confirmados. 1075 pgTAP/46 suítes; 191 apontamentos; 83/83 nomes, tamanhos e blobs Git. Realtime 57014 no controle histórico inicial (8016 ms), verificador 12/12, M84 integrada e rollback exato aprovados; demais sete jobs consultados aprovados, três já aprovados anteriormente. CAPTURE A/B/C/D e paridades M83 integradas não alcançados. Baseline verde integral permanece 387f704. Inventário local de artefatos preparado e testado com fixtures fictícias; artefatos reais e ensaio interativo pendentes. Sem mudança hospedada, sem R7/F5.


## Candidato de ensaio funcional local

Suite Python 10/10 reconfirmada no candidato 3595f1a, com hashes Git exatos. Novo caso Flutter integrado de família, financeiro, ocupação, lista e recuperação do estado local preparado, ainda não executado; total esperado 1523 sem remover os 1522 anteriores. Nenhum CI disparado; HEAD de2d3ec e baseline verde 387f704 preservados. Provas em artefatos e dispositivos reais, CAPTURE causal e homologações individuais continuam abertas.


## Resultado 697df8b — 15/12/2026

1523 Flutter aprovados incluindo ensaio familiar persistido; 1075 pgTAP/46 suítes, 191 apontamentos, 83/83 blobs/tamanhos, 10 testes Python preservados. 10/11 jobs, Realtime CAPTURE 9/12, verificador 12/12, J11, 14 paridades M83 e M84 integrada/rollback aprovados. Baseline integral verde 387f704 preservada. Registro de cinco séries completas atualizado, sem imputar tentativas da execução interrompida de2d3ec. Ensaios reais, causa do CAPTURE e demais pendências de homologação permanecem abertas. Sem novo CI.


## Candidato de coleta de evidências dos builds

Acrescentadas duas etapas ao Flutter CI existente, limitadas à branch de integração: suíte Python 10/10 esperada e três marcadores R612_ARTIFACT_INVENTORY após compilação. Prova offline do corpo Bash: 4/4 (três plataformas com fixtures e rejeição de diretório vazio). Execução real pendente; não confundir digest do manifesto com assinatura ou instalação do binário. Nenhum upload de binários ou alteração hospedada. 1523 Flutter, 1075 pgTAP, 83 migrations, volumes e oito segundos preservados. Sem atualização da branch nesta rodada.


## Auditoria do relatório de Sérgio — 15/12/2026

SHA 72e23ae: 5/6 workflows, 10/11 jobs. 1523 Flutter, 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, dez testes Python no CI, 83/83 migrations (nomes/tamanhos/blobs). R6.12-G homologada no escopo CI: Android/Web/Windows 3/3 marcadores, hashes e jobs em [auditoria](r612-auditoria-sergio-20261215.md). R6.12-F aberta: warm histórico 57014 em 8006 ms; A/B/C/D, J11 e 14 paridades não alcançadas; M84 integrada/rollback e checker 12/12 aprovados. Baseline 387f704 preservada. Matriz 41/462, 49 referências, 421 dimensões pendentes, nenhuma homologação individual definitiva. Frentes independentes: [plano de reprodução descartável](r612-capture-controlled-reproduction-plan.md) e [ficha de ensaio dos aplicativos](r612-app-physical-rehearsal.md), ambos não executados. Callback, ensaios físicos, segunda cópia de backup e homologação final continuam pendentes. Sem alteração hospedada, sem CI adicional, sem R7/F5.


## Candidato funcional — quitação diária e persistência

Revisado o candidato 7643fc9, mantendo auditoria e homologação R6.12-G. Novo teste local de saldo de um centavo por diária, liberação após pagamento adicional, preservação do primeiro registro e das alocações após duas recuperações do estado. Expectativa 1524 Flutter; ainda não executado. H09/H10 adicionados ao roteiro físico, total planejado 30 verificações em três plataformas, nenhuma executada. 1523 Flutter e 1075 pgTAP históricos, dez testes Python e 83/83 migrations preservados; CAPTURE e seu plano inalterados. HEAD 72e23ae e baseline verde 387f704 preservados, sem CI ou alteração hospedada.


## Revisão do lote funcional e novo cenário de histórico operacional

Candidato 7f88b25 revisado: métodos de criação, quitação, destinação diária, alocação, serialização e recuperação conferidos no código; nenhuma execução Flutter local. Adicionado teste de realocação com confirmação, desistência, histórico e manutenção do pagamento integral após hydrate. Expectativa 1525 Flutter (dois novos testes não executados; 1523 aprovados históricos preservados). H11/H12 adicionados: 36 verificações físicas planejadas em três plataformas, nenhuma executada. 83/83 nomes, tamanhos e blobs Git e dois blobs dos arquivos Python conferidos. R6.12-G permanece homologada no escopo CI do SHA 72e23ae; CAPTURE e plano de reprodução intactos. Nenhum CI adicional nem alteração hospedada.


## Homologação do lote funcional d7378da — 15/12/2026

- Evidência: [Realtime Transport 49624642186 / job 152828976874](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/49624642186/job/152828976874), checkout exato `d7378da2f03b3aaaa75070ed70653f19dec46311`, conclusão success, stack isolada encerrada. Com os dez jobs aprovados na auditoria anterior, 6/6 workflows e 11/11 jobs. Nenhum job anterior reconsultado ou reexecutado.
- Homologados os dois testes locais de quitação diária com diferença de um centavo e realocação/desistência com histórico e persistência: 1525 Flutter; 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, dez testes Python e três inventários Android/Web/Windows conforme auditoria anterior do mesmo SHA. R6.12-G mantém aceite estritamente CI. Ensaios físicos H01–H12 nas três plataformas (36 verificações planejadas) não executados.
- CAPTURE: checker offline 12/12; controle histórico warm 4282 ms; 5001 registros em cada uma das cinco categorias raiz; 25013 linhas/251 páginas por operação. A/B/C/D via HTTP autenticado, três rodadas, respectivamente A 5488/5653/5558, B 3618/3527/3591, C 3216/3257/3306, D 3508/3590/3634 ms. Doze operações reais aprovadas, zero falhas, máximo 5653 ms, limite inalterado 8000 ms. Marcador final de comparação aprovado. Causa definitiva das recorrências 57014 ainda não demonstrada; manter R6.12-F aberta para reprodução controlada, não reexecutar CI apenas para obter verde.
- J01–J11, incluindo J11 arquivo/metadados/histórico/ACL, 14 paridades M83 SQL/HTTP (IDs, ordem, 12 colunas, sem divergências), M83 instalada com 82 arquivos históricos exatos, M84 integrada descartável e rollback com fingerprint exato aprovados. Gate financeiro 8437 linhas e provas históricas do workflow aprovados. Não promover M84 para migrations ou ambiente hospedado.
- Registrar d7378da como novo checkpoint integralmente verde de CI; preservar explicitamente 387f704 como baseline histórica, os 83 arquivos de migrations e respectivos hashes. Nenhuma alteração funcional, de SQL, timeout, volume ou configuração de ambiente neste registro.
- Pendências independentes: plano de reprodução controlada CAPTURE ainda não executado; homologação individual das 77 funções (41/462 dimensões vinculadas, 421 pendentes de classificação, 49 referências); retorno interativo de Auth; ensaios reais Android/Web/Windows; segunda cópia física do backup; homologação integral da R6.12 aberta. Sem R7/F5, sem deploy, sem alteração hospedada.


## Consolidação comportamental — 15/12/2026

- Lote 4bf7483: 18 dimensões e 26 referências novas, oito funções e seis suítes; 59/462 vinculadas, 75 referências, 403 pendentes.
- Lote seguinte sobre 4bf7483: 13 dimensões e 18 referências novas, seis funções e quatro suítes financeiras. Total **72/462** dimensões vinculadas, **93 referências**, **390 pendentes**, 77 funções, 46 suítes indexadas; zero homologações individuais definitivas. Matriz: [r612-security-definer-behavior-matrix.json](r612-security-definer-behavior-matrix.json). Evidências por linha e SHA histórico 48c0355, Database job 152070903970; blobs das quatro suítes iguais no checkpoint atual, cada suíte reportou ok. Escopo: criação detalhada, edição de passagens, exclusão elegível, reconciliação, estorno lógico, atomicidade de pagamento. Não se inferem dimensões adicionais de uma suíte aprovada; claims sintéticos não substituem HTTP autenticado real.
- Checkpoints verdes d7378da e 387f704 mantidos. 1525 Flutter, 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, dez testes Python, três inventários e 83 migrations são resultados históricos, não nova execução. R6.12-G mantida no escopo CI; plano CAPTURE intacto, limite 8s, 25013 linhas e 251 páginas. Sem correção especulativa, sem mudança hospedada, sem R7/F5; homologação integral aberta.


## Lote operacional — 15/12/2026

- Revisão sobre 68d461c: dez funções, quatro suítes históricas aprovadas no Database job 152070903970 (48c0355), blobs das suítes iguais no checkpoint atual. Acrescentadas 20 dimensões e 27 referências exatas. Total **92/462** dimensões vinculadas, **120 referências**, **370 pendentes**, 77 funções, 46 suítes indexadas. Zero homologações individuais definitivas.
- Escopo comprovado pelas asserções: alocação familiar, capacidade contextual, realocação integral, desistência coletiva, substituição com preservação de histórico e receita, alteração de ponto e independência das direções de check-in. Rollback vinculado apenas aos estados observados; resultado retornado não equivale sozinho a persistência, nem prova concorrência/revogação.
- Checkpoints d7378da e 387f704 preservados, 1525 Flutter, 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, dez testes Python, três inventários e 83 migrations como evidência histórica. R6.12-G no escopo CI, CAPTURE 25013 linhas/251 páginas e 8s, plano controlado intacto e ainda não executado. Sem nova execução, correção especulativa, alteração hospedada, R7 ou F5.


## Lote de eventos, veículos, equipes e passagens — 15/12/2026

- Revisão sobre 0b50f68: seis funções e cinco suítes históricas aprovadas no Database job 152070903970 (48c0355), blobs iguais no checkpoint atual. Acrescentadas 12 dimensões e 20 referências. Total **104/462** dimensões vinculadas, **140 referências**, **358 pendentes**, 77 funções, 46 suítes indexadas. Zero homologações individuais definitivas.
- Escopo: criação e edição de veículos, preservação de paradas históricas, designação e persistência de equipe, criação de passagem e destinações, rejeições sem registros parciais, edição de tarifa com preservação do valor anterior, contagens reais de impacto e listagem operacional/histórica de eventos. Criação de evento apenas como fixture não promovida a evidência individual. Nenhuma inferência de concorrência/revogação ou homologação final.
- Checkpoints verdes d7378da e 387f704, 1525 Flutter, 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, dez testes Python, três inventários e 83 migrations permanecem evidências históricas. R6.12-G no escopo CI; CAPTURE 25013 linhas/251 páginas e 8s; plano controlado intacto, não executado. Sem correções especulativas, nova execução solicitada, alteração hospedada ou R7/F5.


## Lote de criação de eventos e convites — 15/12/2026

- Revisão sobre 3949476: três funções, 4 dimensões e 9 referências adicionais. Total **108/462** dimensões vinculadas, **149 referências**, **354 pendentes**, 77 funções, 46 suítes indexadas. Zero homologações individuais definitivas.
- Criação de evento confirmada por J03 real (Realtime 152828976874, d7378da), com datas civis, tarifa, idade mínima e dois dias persistidos; mapeamento do repositório para RPC conferido. Convites: criação, normalização de e-mail, validade e rotação funcional, pgTAP job 152070903970 (48c0355). Arquivos de origem idênticos no checkpoint atual. Consultas de equipes e demais fluxos de identidade não promovidos neste lote.
- Checkpoints verdes d7378da e 387f704, 1525 Flutter, 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, dez testes Python, três inventários e 83 migrations mantidos como resultados históricos. R6.12-G no CI; CAPTURE 25013 linhas/251 páginas e 8s; plano controlado intacto e não executado. Sem nova execução solicitada, mudança de código funcional, alteração hospedada ou R7/F5.


## Lote integrado J10/J11 — 15/12/2026

- Revisão sobre c37c9df: duas dimensões e duas referências novas, total **110/462** dimensões vinculadas, **151 referências**, **352 pendentes**, 77 funções, 46 suítes indexadas. Zero homologações individuais definitivas.
- Evidência Realtime 152828976874 no checkpoint d7378da: consulta histórica de veículo arquivado J11; marcação simultânea de notificações distintas J10, com persistência de leitura e idempotência sequencial. Não equivale à concorrência na mesma linha. Arquivos de origem idênticos no checkpoint atual. Demais jornadas e consultas ainda exigem vinculação individual específica.
- Preservados d7378da, 387f704, 1525 Flutter, 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, dez testes Python, três inventários e 83 migrations como evidências históricas. R6.12-G no escopo CI; CAPTURE 25013 linhas/251 páginas e 8s, plano controlado intacto e não executado. Sem nova execução solicitada, alterações funcionais, hospedadas ou R7/F5.


## Lote de concorrência funcional e classificação de pendências — 15/12/2026

- Revisão sobre 5decef4: 14 dimensões de concorrência e 29 referências adicionais, cinco suítes Python históricas com blobs iguais em 48c0355 e 5decef4. Database job 152070903970 registrou 7, 4, 2, 8 e 5 cenários aprovados (26 no total). Total **124/462** dimensões vinculadas, **180 referências**, **338 pendentes**, 77 funções, 46 suítes pgTAP indexadas. Zero homologações individuais definitivas.
- Escopo: concorrência financeira, alterações compostas, tarifa, capacidade, alocação familiar, pontos, desistência, realocação, presença e substituição com preservação do estado e histórico nos casos testados. Não se generaliza para todas as interações possíveis.
- Classificação das 338 pendências por dimensão: positivo 31; negativo 39; isolamento 70; revogação 74; concorrência 61; rollback 63. Cada dimensão mantém seu estado pendente. Primeiro localizar e validar evidência histórica específica; se insuficiente, registrar necessidade de prova nova ou decisão de aplicabilidade fundamentada, sem dispensas automáticas. A classificação não significa que todas as 338 exigem novos testes, nem que qualquer uma foi dispensada.
- Preservados d7378da, 387f704, 1525 Flutter, 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, dez testes Python de inventário, três inventários e 83 migrations como resultados históricos. CAPTURE 25013 linhas/251 páginas, 8s, plano controlado intacto ainda não executado. R6.12-G no escopo CI. Sem nova execução solicitada, alteração funcional, ambiente hospedado ou R7/F5.


## Lote de atomicidade e preservação de estado — 15/12/2026

- Revisão sobre d007ea8: seis dimensões de rollback, 11 referências novas; total **130/462** dimensões vinculadas, **191 referências**, **332 pendentes**, 77 funções e 46 suítes pgTAP indexadas. Zero homologações individuais definitivas. Três suítes Python históricas (48c0355, Database 152070903970) e jornada J03 (d7378da, Realtime 152828976874), com quatro blobs de origem idênticos. Escopo observado: última vaga, desistência familiar, ponto de embarque, presença, estorno e horários; não é garantia universal de rollback.
- Pendências classificadas: positivo 31; negativo 39; isolamento 70; revogação 74; concorrência 61; rollback 57. Necessidades específicas ainda sem prova suficiente nas fontes examinadas: replace_passenger_days (comparação imediata após rejeição, sem edição intermediária); patch_event_checkin_settings (estado das flags após atualização vazia); mark_travel_group_desisted (comparação direta após rejeição de operação coletiva). Buscar prova histórica equivalente antes de propor teste novo; nenhuma dispensa automática.
- Preservados d7378da, 387f704, 1525 Flutter, 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, dez testes Python de inventário, três inventários e 83 migrations como resultados históricos. R6.12-G no CI; CAPTURE 25013 linhas/251 páginas e 8s, plano controlado intacto e não executado. Sem nova execução solicitada, alterações funcionais, ambientes hospedados ou R7/F5.


## Lote J07/J08 — atomicidade e provas complementares — 15/12/2026

- Revisão sobre 55c7025: cinco dimensões e oito referências adicionais, total **135/462** dimensões vinculadas, **199 referências**, **327 pendentes**, 77 funções e 46 suítes indexadas. Zero homologações individuais definitivas. Realtime 152828976874 no checkpoint d7378da; jornada e dois repositórios de mapeamento com blobs iguais no checkpoint atual.
- J07: desistência coletiva rejeitada mantém estado persistido e auditoria, seguida de desistência válida; prova complementar anterior resolvida nesse cenário. J08: rejeições de presença e reversão sobre alocação histórica; reversão rejeitada preserva check-ins, auditoria, alocações e financeiro medidos. Não é prova universal de rollback.
- Duas necessidades anteriores permanecem: replace_passenger_days, comparação direta após remoção rejeitada; patch_event_checkin_settings, comparação das configurações após atualização vazia rejeitada. A revisão de fontes históricas não encontrou prova suficiente para esses casos. Nenhuma dispensa automática. Pendências: positivo 31; negativo 36; isolamento 70; revogação 74; concorrência 61; rollback 55.
- Preservados d7378da, 387f704, 1525 Flutter, 1075 pgTAP/46 suítes, 191 apontamentos, 103 contratos offline, dez testes Python de inventário, três inventários e 83 migrations como resultados históricos. R6.12-G no CI; CAPTURE 25013 linhas/251 páginas e 8s, plano controlado intacto e não executado. Sem nova execução solicitada, alterações funcionais, ambientes hospedados ou R7/F5.


## Preparação das duas provas complementares — 15/12/2026

- Base 90eca34: duas novas asserções pgTAP preparadas, ainda não executadas. **135/462** dimensões vinculadas, **199 referências**, **327 pendentes**, 77 funções; nenhuma promoção de status ou dispensa. Suítes existentes mantidas: B25 plan 27→28, H1 no_plan com uma asserção adicional. Esperado 1077 pgTAP/46 suítes após execução; histórico 1075 preservado, não declarar aprovação antecipada.
- R612_B25_ROLLBACK: supabase/tests/fase_b25_passenger_days_and_desist_test.sql:480; compara o snapshot de dias, alocações, check-ins e resumo financeiro imediatamente após a remoção rejeitada, com fixture não vazia. R612_H1_ROLLBACK: supabase/tests/fase_h1_checkin_settings_test.sql:25; compara linha integral do evento e flags esperadas após atualização vazia rejeitada. Reutiliza chamadas existentes; leitura de verificação em fixture descartável e RPC sob papel original. Sem mudanças de implementação, migrations ou workflows. Referências históricas seguem fixadas nos commits de origem.
- Validação estática de preservação das asserções anteriores concluída por comparação reversível das inserções. Execução local indisponível: Docker, Supabase CLI e psql ausentes. Aguardar resultado do CI correspondente ao novo HEAD antes de vincular as duas dimensões. Não reexecutar apenas para obter aprovação.
- Preservados d7378da, 387f704, 1525 Flutter, 1075 pgTAP/46 suítes históricas, 191 apontamentos, 103 contratos offline, dez testes Python de inventário, três inventários e 83 migrations. R6.12-G no CI; CAPTURE 25013 linhas/251 páginas, 8s, plano controlado intacto e não executado. Sem alteração hospedada, R7 ou F5.


## Correção da expectativa da fixture B25 — 15/12/2026

- Database 152867761129 no HEAD 08b7788: 1077 pgTAP em 46 suítes executados; B25 asserção 8 falhou na suíte completa e na regressão direcionada. H1 passou. Flutter 1525 e dez testes Python concluídos; inventários Web e Windows confirmados. Demais jobs não encerrados na consulta inicial.
- A inspeção estática da fixture confirmou duas alocações preexistentes para adult2, em vez de uma. Ajustada somente a cardinalidade esperada para 2 em R612_B25_ROLLBACK; comparação integral do snapshot, fixture e todas as asserções anteriores intactas. Causa estática identificada; correção ainda depende de execução. Mantidos 1077 esperados em 46 suítes, 135/462 dimensões, 199 referências, 327 pendentes e 77 funções. Nenhuma homologação antecipada, nenhuma dispensa.
- Sem alterações de migrations, implementação, workflows, volumes ou timeouts. Checkpoints verdes d7378da e 387f704, R6.12-G e plano CAPTURE preservados. Sem alterações hospedadas, R7 ou F5.


## Homologação integrada B25/H1 — 15/12/2026

- Checkpoint c9f33cb: 6 workflows/11 jobs aprovados, Database 152872607811 com 1077 pgTAP em 46 suítes; B25 integral e direcionada, H1 integral aprovadas. Os logs comprovam aprovação por suíte, não linhas individuais dos marcadores positivos. Mantidos 1525 Flutter, dez testes Python de inventário, 103 contratos offline e três inventários Android/Web/Windows. M83 instalada com 82 arquivos históricos exatos, 83 migrations preservadas.
- Vinculadas duas dimensões de rollback, replace_passenger_days e patch_event_checkin_settings, com referência ao código executado no commit c9f33cb. **137/462** dimensões vinculadas, **201 referências**, **325 pendentes**, 77 funções. Nenhuma dispensa automática nem homologação individual definitiva. Pendências: positivo 31; negativo 36; isolamento 70; revogação 74; concorrência 61; rollback 53.
- Realtime 152872831391 / 49636808715: verificador CAPTURE 12/12, warm 5213 ms, doze operações reais (A 6540/6604/6581; B 4163/4141/4090; C 3646/3642/3636; D 4158/4151/4131 ms), 25013 linhas/251 páginas em todas, máximo 6604 ms, margem 1396 ms, três rodadas e zero falhas. Volume raiz 5001 por relação, read/decode 1323 ms, paridade financeira 8437 linhas, 14 paridades M83 exatas, J01–J11, M84 integrada descartável e rollback exato aprovados. Não demonstra causa corrigida do 57014 histórico; plano de reprodução controlada permanece aberto e intacto.
- Próxima revisão funcional: consolidar asserções positivas de consultas, cadastro, convites e persistência já executadas; registrar novas provas apenas quando evidência insuficiente. Sem alterações funcionais, migrations, workflows, ambientes hospedados, R7 ou F5. Preservados d7378da, 387f704 e R6.12-G no CI.


## Revisão de cadastro e consultas — 15/12/2026

- Base 04dbb55, baseline verde c9f33cb: uma dimensão de concorrência e duas referências vinculadas. Database 152872607811: marcador histórico accept_accept confirmado e blob de origem idêntico. Aceitação repetida no cenário testado resulta em um único vínculo de membro e um único registro de aceitação. Total **138/462** dimensões, **203 referências**, **324 pendentes**, 77 funções. Não generalizar para rollback completo.
- Provas complementares de negócio preparadas como requisitos, sem execução: get_my_congregations (identidade e nome do ambiente criado); list_environment_invitations (identidade, estado e validade do convite criado); get_my_pending_invitations (item pendente esperado do convidado); ensure_profile_exists (identidade persistida e repetição idempotente). Asserções diretas sobre retorno e estado persistido, fixtures sintéticas locais. Hidratação indireta não é suficiente para promoção. Nenhuma dispensa automática ou homologação individual definitiva.
- Preservadas as 201 referências anteriores, 1077 pgTAP/46 suítes, 1525 Flutter, dez testes Python, três inventários, 83 migrations, c9f33cb, d7378da, 387f704, R6.12-G e plano de reprodução controlada do CAPTURE. Sem novas execuções, mudanças funcionais ou ambientes hospedados. R7/F5 não iniciadas.


## Preparação de quatro provas positivas de negócio — 15/12/2026

- Base dfcbf27: quatro asserções adicionais na suíte existente supabase/tests/environment_invitations_etapa_b_test.sql; plan 18→22. Baseline histórica 1077 pgTAP/46 suítes preservada, expectativa 1081/46. Marcadores: R612_GET_MY_CONGREGATIONS (linha 253), R612_LIST_ENVIRONMENT_INVITATIONS (linha 269), R612_ENSURE_PROFILE_EXISTS (linha 308), R612_GET_MY_PENDING_INVITATIONS (linha 323).
- Consultas reais com fixture sintética: ambiente criado e vínculo persistido; metadados do convite pendente; retorno e persistência da identidade do perfil em duas chamadas; convite pendente do destinatário sintético. A prova de perfil não exige ausência prévia de perfil, pois cadastro pode criá-lo automaticamente; idempotência limitada a identidade e unicidade, não timestamp. Asserções anteriores preservadas por comparação reversível. Sem alterações de RPC, migrations, workflows ou controles de acesso.
- **138/462** dimensões vinculadas, **203 referências**, **324 pendentes**, 77 funções, sem promoção das quatro novas dimensões antes do CI. Nenhuma dispensa automática. Validação de estrutura e contagem estática, sem execução local de PostgreSQL/Supabase; aguardar prova de execução. Preservados 1525 Flutter, dez testes Python, três inventários, 83 migrations, c9f33cb, d7378da, 387f704, R6.12-G e plano de reprodução controlada do CAPTURE. Sem alteração hospedada, R7 ou F5.


## Homologação das quatro consultas de negócio — 15/12/2026

- Checkpoint 1485b09: seis workflows e onze jobs aprovados. Database 152897913903 com 1081 pgTAP em 46 suítes; suíte environment_invitations_etapa_b_test.sql aprovada (plan 22). As quatro asserções são confirmadas pela aprovação da suíte, sem linhas individuais positivas nos logs. Mantidos 1525 Flutter, dez testes Python de inventário, 103 contratos offline, três inventários e 83 migrations. M83 com 82 arquivos históricos exatos.
- Vinculadas quatro dimensões positivas de negócio: get_my_congregations, list_environment_invitations, get_my_pending_invitations, ensure_profile_exists. Oito referências de código executado, preservando as 203 anteriores. **142/462** dimensões vinculadas, **211 referências**, **320 pendentes**, 77 funções. Perfil: estabilidade de identidade e unicidade, não imutabilidade de timestamp nem criação inicial independente. Sem dispensa automática ou homologação individual definitiva. Pendências: positivo 27; negativo 36; isolamento 70; revogação 74; concorrência 60; rollback 53.
- Realtime 152897911439 / 49643892985: CAPTURE 12/12 offline e doze operações reais (A 5606/5528/5737; B 3580/3625/3772; C 3110/3223/3375; D 3435/3754/3726 ms), 25013 linhas/251 páginas em todas, máximo 5737 ms, margem 2263 ms, warm 4160 ms, três rodadas e zero falhas. Volume 5001 por relação principal, read/decode 2069 ms; 8437 linhas de paridade financeira, 14 paridades M83, J01–J11, M84 integrada descartável e rollback exato aprovados. Não comprova resolução causal do 57014; plano controlado preservado.
- Próxima revisão: evidências positivas de listagem de membros, ciclo de vida de convites e consultas operacionais, com comparação explícita do retorno e persistência. Sem novas execuções, alterações funcionais, migrations ou ambientes hospedados. Preservados c9f33cb, d7378da, 387f704 e R6.12-G; R7/F5 não iniciadas.


## Listagem de membros e ciclo de vida dos convites — 15/12/2026

- Base a264928, baseline verde 1485b09: vinculada uma dimensão positiva de revoke_environment_invitation, com quatro referências ao código histórico executado (Database 152897913903, marcador histórico revoke_accept e blob idêntico). Sucesso do cancelamento e estado REVOKED persistido no cenário observado. **143/462** dimensões vinculadas, **215 referências**, **319 pendentes**, 77 funções. Pendências positivas: 26. Sem generalizar rollback ou homologação individual.
- Duas novas asserções positivas preparadas na suíte existente supabase/tests/environment_invitations_etapa_b_test.sql, plan 22→24: R612_LIST_ENVIRONMENT_MEMBERS (linha 350), R612_PEEK_ENVIRONMENT_INVITATION (linha 379). Projeção exata dos dois membros sintéticos e metadados do convite válido, com comparação de retorno e persistência. Baseline histórica 1081 pgTAP/46 suítes preservada; expectativa 1083/46. Sem promover as duas dimensões até aprovação da execução. Asserções anteriores preservadas por comparação reversível.
- Sem execução local nova; validação estática e contagem concluídas. Preservados 1525 Flutter, dez testes Python, três inventários, 83 migrations, hashes, 1485b09, c9f33cb, d7378da, 387f704, R6.12-G e plano de reprodução controlada do CAPTURE. Nenhuma mudança de implementação, workflows, ambientes hospedados ou dispensa; R7/F5 não iniciadas.


## Recorrência CAPTURE no checkpoint c8c926d — 15/12/2026

- CI: 10/11 jobs aprovados, Realtime 152912382741 / workflow 49647858594 reprovado. Database 152912312855: 1083 pgTAP em 46 suítes; environment_invitations_etapa_b_test.sql aprovada (24 asserções planejadas), incluindo as duas provas positivas preparadas; marcadores individuais não impressos. Flutter 1525, dez testes Python, três inventários e Keystore/Firebase aprovados. M83 instalada com 82 arquivos históricos exatos. Baseline integrada verde permanece 1485b09. Matriz permanece 143/462, 215 referências, 319 pendências, 77 funções; duas dimensões aguardam aprovação integrada.
- Realtime: verificador offline 12/12. Aquecimento inicial 7586 ms (25013 linhas/251 páginas), volume 5001 por relação e read/decode 1913 ms. Aquecimento diagnóstico posterior cancelado com 57014 em 8025 ms. Série A/B/C/D: A cancelada nas três rodadas em 8022/8005/8005 ms; B concluída em 6617/6582/6594 ms; C em 6025/6050/5894 ms; D em 6767/6550/6654 ms. Nove operações concluídas, três canceladas, todas as operações concluídas com 25013 linhas/251 páginas. Os tempos de cancelamento não são latências de consultas concluídas. Gate integral reprovado. Paridade financeira 8437 linhas, J11, 14 paridades M83, M84 integrada e rollback exato confirmados separadamente.
- Diagnósticos de desempenho: ambos os modos de plano testados cancelaram (8055/8051 ms). Componentes originais roots/days/allocations 471.140/4041.239/2100.332 ms; correspondentes M82 160.222/662.234/1503.266 ms. Observação de custo, sem demonstração causal nem justificativa de mudança funcional. Aquecimento inicial não falhou; distinguir a falha diagnóstica posterior. Ambiente atual sem Docker/socket, Supabase CLI, PostgreSQL, Flutter e Dart; reprodução controlada local não executada. Nenhuma alteração especulativa, rerun para obter verde, mudança de limite, volume, workflow, migration ou ambiente hospedado. Plano controlado intacto; R6.12-G, checkpoints 1485b09/c9f33cb/d7378da/387f704 e R7/F5 preservados.


## Consolidação observacional do CAPTURE e preparação física independente — 15/12/2026

- Ambiente atual reconferido por disponibilidade de executáveis: Docker/socket, Supabase CLI, PostgreSQL, Flutter e Dart ausentes. Reprodução controlada não executada. Plano original intacto. Sem causa comprovada, nenhuma modificação especulativa, rerun ou redução dos critérios.
- Atualizado docs/r612-capture-benchmark-observations-20261215.json: nove séries históricas (cinco preservadas integralmente, quatro extraídas dos logs de Realtime já encerrados), 108 tentativas, 96 concluídas, 12 canceladas; A 15/27, B/C/D 27/27 cada. Todos os resultados concluídos preservam 25013 linhas/251 páginas e limite de 8000 ms; cancelamentos não entram nas médias de conclusão.
- Comparação 1485b09 → c8c926d, médias em ms. CPU é tempo agregado do runner durante a janela, não CPU exclusiva do PostgreSQL:

| Cenário | Latência anterior | Latência atual concluída | CPU anterior | CPU atual (todas as tentativas) |
|---|---:|---:|---:|---:|
| A_original_rls | 5623.7 | n/a | 6545.3 | 9334.7 |
| B_m83_identity | 3659.0 | 6597.7 | 4294.7 | 7751.7 |
| C_m84_applied | 3236.0 | 5989.7 | 3785.3 | 6778.7 |
| D_m84_rollback | 3638.3 | 6657.0 | 4378.0 | 7719.0 |

- A degradação observada também nos cenários concluídos não identifica a causa; ausência de throttling nos contadores coletados não exclui outras condições de execução. Não confundir componentes com latência integral. Baseline verde 1485b09 mantida.
- Trabalho independente: docs/r612-app-physical-rehearsal.md atualizado com os três inventários do SHA verde e ficha de coleta física; 36 verificações H01–H12 × três plataformas continuam pendentes. Nenhum artefato instalado nem teste físico inferido.
- Matriz inalterada: 143/462 dimensões, 215 referências, 319 pendências, 77 funções. As duas provas de negócio aprovadas no Database do c8c926d (1083 pgTAP/46 suítes) aguardam homologação integrada. Preservados 1525 Flutter, dez testes Python, três inventários, 83 migrations, hashes, c9f33cb/d7378da/387f704, R6.12-G e plano CAPTURE. Nenhuma alteração funcional, workflow ou ambiente hospedado; R7/F5 não iniciadas.


## Candidatos de persistência e consulta operacional — 15/12/2026

- Base 743c39a: dois testes Flutter adicionais em test/unit/r612_checkin_query_persistence_test.dart. H13: quatro estados ida/volta independentes em dois dias, duas recuperações de persistência e reversão de apenas um trecho, comparando identidades, registros não alterados, métricas e centavos. H14: desistência em um dia, consulta de ativos/histórico e ocupação após reabertura; pagamento integral preservado. Fixtures sintéticas sem seed operacional; confirmação normal de check-in antecipado. Nenhum código de produção alterado.
- Expectativa 1527 Flutter, mínimo histórico 1525 preservado; 1083 pgTAP/46 suítes aprovados no checkpoint c8c926d, duas provas aguardam homologação integrada. Testes novos não executados localmente (Flutter/Dart/Docker/Supabase/psql indisponíveis); conferência de APIs e contagem estática, sem declarar aprovação. Novo CI somente pelo lote útil, não rerun para obter verde.
- Matriz inalterada 143/462, 215 referências, 319 pendências, 77 funções. Nove séries CAPTURE, 108 tentativas (96 concluídas, 12 canceladas), plano controlado, impedimento e baseline integrada 1485b09 preservados. R6.12-G restrita ao CI; H13/H14 propostos na ficha física, sem execução em dispositivos. 83 migrations, hashes, três inventários, dez testes Python e checkpoints c9f33cb/d7378da/387f704 intactos. Sem alteração hospedada, timeout, volume, permissões, R7/F5.


## Homologação integrada de membros, convites e H13/H14 — 15/12/2026

- Checkpoint verde 3e20532a4f5e7fb7b6384bf83498412545d06984: seis workflows, onze jobs aprovados. Database 152936397774: 1083 pgTAP/46 suítes, suíte environment_invitations_etapa_b_test.sql plan 24 aprovada; marcadores positivos individuais não impressos. Vinculadas duas dimensões positivas de negócio (list_environment_members, peek_environment_invitation), quatro referências novas, preservadas 215 anteriores. **145/462** dimensões vinculadas, **219 referências**, **317 pendentes**, 77 funções. Positivas pendentes 24; negativas 36; isolamento 70; revogação 74; concorrência 60; rollback 53. Sem homologação definitiva individual nem dispensa automática.
- Flutter 152936315828: H13 independent daily attendance and reversal survive two hydrations e H14 daily withdrawal history and active query survive hydration aprovados individualmente, 1527 testes totais, dez testes Python e 191 apontamentos estáticos históricos. Ensaios automatizados com SharedPreferences simulado, não ensaios físicos. Três inventários confirmados, 103 contratos offline, 83 migrations, hashes e Keystore/Firebase preservados.
- Realtime 152936526911 / 49654584338: CAPTURE checker 12/12; A 7654/7681/7503, B 4867/4850/4879, C 4327/4388/4378, D 4956/4959/4922 ms. Todas as doze operações concluídas com 25013 linhas/251 páginas, máximo 7681 ms, margem 319 ms, warm 6005 ms, read/decode 2208 ms, 5001 por relação, três rodadas, zero falhas. J01–J11, 8437 linhas de paridade financeira, 14 paridades M83, M84 integrada descartável e rollback exato. Aprovação não comprova resolução causal do 57014. Nove séries históricas anteriores e plano controlado intactos, impedimento local mantido.
- Próxima prioridade: continuidade de negócio local e preparação de ensaio físico H01–H14, sem reexecuções apenas para obter verde. Preservados 1485b09, c9f33cb, d7378da, 387f704 e R6.12-G. Sem alteração funcional, workflows, migrations, ambiente hospedado ou R7/F5 neste registro.


## Candidatos de recebimentos por data e persistência — 15/12/2026

- Base bb90fc1, baseline verde 3e20532: dois testes Flutter adicionais em test/unit/r612_receipts_query_persistence_test.dart. H15: recebimentos Pix/espécie em duas datas civis, pagadores distintos do comprador, duas destinações por registro, 24690 centavos, duas transações, uma passagem/beneficiário, filtro de data e paridade com resumo financeiro antes/depois de hydrate. H16: destinações excedem o valor recebido por um centavo; rejeição e preservação do registro original, saldo e consultas após hydrate. Sem afirmar validação de bytes de comprovantes. Fixtures sintéticas; nenhum código de produção alterado.
- Expectativa 1529 Flutter, mínimo histórico 1527/H13/H14 preservado. Conferência estática de APIs, cálculos e contagem; novos testes não executados nesta sessão, ambiente local sem Flutter/Dart. H15/H16 propostos na ficha física (48 verificações, zero executadas). CI somente em decorrência do lote útil, não rerun para aprovação.
- Matriz 145/462, 219 referências, 317 pendências, 77 funções inalteradas. Preservados 1083 pgTAP/46 suítes, dez testes Python, três inventários, 83 migrations/hashes, checkpoints 1485b09/c9f33cb/d7378da/387f704, R6.12-G, nove séries CAPTURE e plano controlado. Margem de 319 ms no último CAPTURE não comprova resolução causal de 57014. Nenhuma mudança de timeout, volume, controles, workflow, ambiente hospedado ou R7/F5.


## Resultado funcional H15/H16 e nova interrupção anterior ao CAPTURE — 15/12/2026

- Checkpoint ab87c2436c489979a3fe5008e72d2c8dbe1d2970: 10/11 jobs aprovados. Flutter 152957850379 confirmou individualmente H15 dated mixed receipts match persisted cents and distinct counts e H16 rejected excessive destination leaves receipt and balance intact, 1529 testes aprovados, dez testes Python, 191 apontamentos históricos. Database 152957924715: 1083 pgTAP/46 suítes, suíte de convites aprovada, M83 instalada com 82 arquivos históricos exatos. Três inventários do mesmo SHA, Keystore, Firebase e 103 contratos offline confirmados. Aprovação funcional automatizada, sem promover baseline integrada nem dimensões novas.
- Realtime 152958056967 / 49660603695: verificador offline CAPTURE 12/12. Etapa r54_m82_installed_root concluída (abertura 1476 ms); etapa seguinte r42c2b_root_volume_baseline_warm cancelada com 57014 em 8013 ms. As doze operações comparativas A/B/C/D não foram alcançadas, não são doze falhas nem uma série completa. J11, 14 paridades M83 e paridade financeira integral posterior não confirmados neste job. Prova separada M84 integrada descartável e rollback exato concluída. Baseline verde 3e20532 permanece (margem CAPTURE 319 ms).
- Impedimento local reconferido: Docker/socket, Supabase CLI, PostgreSQL, Flutter e Dart indisponíveis. Não há demonstração causal; nenhuma alteração especulativa ou rerun para obter verde. Preservadas nove séries completas (108 tentativas, 96 concluídas, 12 canceladas), plano de reprodução controlada e registro de interrupção separado. Matriz intacta 145/462, 219 referências, 317 pendências, 77 funções. 83 migrations, hashes, R6.12-G, 1485b09/c9f33cb/d7378da/387f704 preservados; sem mudança de timeout, volume, controles, ambiente hospedado, workflow ou R7/F5.


## Candidatos de consultas de passagens/passageiros — 15/12/2026

- Base dec5489, baseline verde 3e20532. A interrupção ab87c24 (Realtime 152958056967, warm 8013 ms) é anterior à série comparativa, diferentemente do c8c926d (12 tentativas, três canceladas) e do 3e20532 (12 concluídas, margem 319 ms). Não converter fases não alcançadas em medições nem inferir causa. Disponibilidade local reconferida por comandos: Docker/socket, Supabase CLI, psql, Flutter e Dart ausentes; reprodução controlada não executada. Nove séries históricas e plano original intactos, sem mudança especulativa ou rerun isolado.
- Dois testes candidatos em test/unit/r612_passage_passenger_query_persistence_test.dart: H17, homônimos com identidades distintas, contadores e filtro de pendência financeira de passagens e passageiros, quitação entre duas recuperações de persistência, registro original e centavos preservados; H18, duas passagens com cadastro e três transações na mesma data civil sem duplicação de contagem, paridade financeira e data sem ocorrências após hydrate. Dados fictícios, armazenamento simulado. Conferência estática de APIs, contagem e valores, sem execução local. Expectativa 1531 Flutter, 1529 aprovados/H15/H16 preservados. H17/H18 adicionados ao roteiro físico, 54 casos pendentes.
- Matriz 145/462, 219 referências, 317 pendências, 77 funções inalteradas. 1083 pgTAP/46, dez testes Python, três inventários, 83 migrations/hashes, 3e20532/1485b09/c9f33cb/d7378da/387f704, R6.12-G preservados. Nenhum código de produção, workflow, timeout, volume, controle ou ambiente hospedado alterado; R7/F5 não iniciadas. CI em decorrência de novo lote útil, não reexecução para obter verde.


## Homologação integrada H15–H18 e preparação da coleta física — 15/12/2026

- Nova baseline integralmente verde 76f52ec7a9a8ac7b6674f4c2eac0b27b75ff6004: seis workflows, onze jobs aprovados. Flutter 152972586186: 1531 testes, quatro marcadores individuais H15/H16 (recebimentos por data e rejeição financeira) e H17/H18 (consultas de passagens/passageiros e persistência), dez testes Python e 191 apontamentos estáticos históricos. Database 152972706025: 1083 pgTAP/46 suítes, M83 instalada com 82 arquivos históricos exatos, 77 fingerprints sem divergências. Três inventários do mesmo SHA, Keystore, Firebase e 103 contratos offline confirmados nas auditorias anteriores deste HEAD. Os dez jobs aprovados não foram repetidos nesta rodada.
- Realtime 152972795111 / 49664731125: CAPTURE checker 12/12; warm 4090 ms; volume de 5001 por relação, 25013 linhas/251 páginas, read/decode 1662 ms; A 5624/5540/5829, B 3796/3627/3634, C 3355/3490/3254, D 3600/3816/3717 ms; doze operações concluídas com 25013/251, três rodadas, zero falhas, máximo 5829 ms, margem 2171 ms. J01–J11, 8437 linhas de paridade financeira, 14 paridades M83, M84 integrada descartável e rollback exato confirmados. A melhoria perante a margem de 319 ms de 3e20532 não demonstra resolução causal do 57014; interrupção ab87c24 permanece registrada. Nove séries históricas e plano de reprodução controlada intactos, sem nova reprodução local.
- R6.12-H: H15–H18 homologados no escopo automatizado; consolidação operacional dos 54 ensaios físicos H01–H18 × Android/Web/Windows, todos pendentes, com inventários do novo SHA e critérios observáveis na ficha r612-app-physical-rehearsal.md. Nenhum novo teste redundante, nenhum ensaio físico, instalação ou callback comprovado. Prioridade subsequente: executar os ensaios em dispositivos autorizados e continuar pendências de negócio úteis; sem presumir disponibilidade local dos artefatos.
- Matriz preservada: 145/462, 219 referências, 317 pendências, 77 funções; nenhuma dimensão nova promovida. 83 migrations/hashes, 3e20532/1485b09/c9f33cb/d7378da/387f704, R6.12-G preservados. Nenhum código funcional, workflow, timeout, volume, controle ou ambiente hospedado modificado; R7/F5 não iniciadas. Atualização documental sem solicitação de rerun.


## Candidato de pontos, horários e projeções de exportação após persistência — 15/12/2026

- Base documental 38e78966, baseline integralmente verde 76f52ec. Nova prova automatizada complementar em test/unit/r612_boarding_export_persistence_test.dart: dois adultos sintéticos, dois dias, dois pontos, quatro alocações, 49380 centavos integralmente pagos. Compara listas por ponto, ordem e numeração, cabeçalhos das projeções completa/simplificada e ocupação dos consumidores antes/depois de hydrate; muda somente o ponto de uma alocação e remove somente o horário do primeiro dia; segunda reabertura deve conservar o outro dia, as identidades, os registros financeiros e as demais alocações. Verifica os DTOs de exportação, não geração/entrega física de PDF/DOCX.
- Um teste Flutter candidato, expectativa 1532 após CI; 1531 homologados/H01–H18 preservados. Conferência estática das APIs, valores e escopo; Flutter/Dart/Docker/Supabase CLI/psql ausentes nesta sessão, sem execução local ou declaração de aprovação. Não amplia os 54 ensaios físicos, todos pendentes. Nenhum novo teste de segurança ou mudança de produção.
- Preservados 1083 pgTAP/46 suítes, dez testes Python, três inventários, 145/462 dimensões, 219 referências, 317 pendências, 77 funções, 83 migrations/hashes, 3e20532/1485b09/c9f33cb/d7378da/387f704, nove séries históricas CAPTURE, plano controlado e R6.12-G. Nenhuma resolução causal do 57014 inferida. Sem alteração de workflows, timeouts, volumes, controles, ambiente hospedado, R7 ou F5. CI somente decorrente deste novo lote útil; sem rerun dos jobs de 76f52ec.


## Décima série CAPTURE e resultado funcional parcial — 15/12/2026

- HEAD 9b235b8edbb762f0c109a24f33e88465f226de83, Realtime 152984856564 / 49668133259: 10/11 jobs aprovados; Flutter 1532, nova prova de pontos/horários/projeções/persistência (49380 centavos, quatro alocações) aprovada individualmente, não homologada integralmente. Database 1083 pgTAP/46 suítes, 77 fingerprints exatos, dez testes Python e três inventários preservados.
- Warm histórico concluído; falha posterior no teste R6.12 M84 CAPTURE after complete M83 history, erro 57014. A 8020/8005/8004 (canceladas), B 5512/5511/5461, C 4875/4891/4895, D 5512/5482/5543 ms. Nove operações concluídas com 25013 linhas/251 páginas, três canceladas; verificador offline 12/12 não substitui gate real. Décima série acrescentada ao inventário sem modificar as nove anteriores: 120 tentativas, 105 concluídas, 15 canceladas. J11, 14 paridades M83 (identidades, ordem, 12 colunas, zero divergências), 8437 linhas financeiras, M84 integrada e rollback exato confirmados separadamente.
- Plano controlado revisado e mantido; Docker/socket, Supabase CLI, psql, Flutter e Dart indisponíveis nesta sessão. Reprodução não executada, causa fundamental não comprovada. Sem correção especulativa nem solicitação de rerun. Baseline verde 76f52ec, 145/462 dimensões, 219 referências, 317 pendências, 77 funções, 83 migrations/hashes, checkpoints 3e20532/1485b09/c9f33cb/d7378da/387f704, 54 ensaios físicos pendentes e R6.12-G preservados. Sem alteração de produção, workflows, timeout, volume, controles, ambiente hospedado, R7/F5.


## Homologação integrada de pontos/horários e 11ª série CAPTURE — 15/12/2026 BRT

- Baseline verde a0f172b5aa8727b4a0835afbe41b181bd04e9f3d: 6/6 workflows e 11/11 jobs; 76f52ec e checkpoints anteriores preservados. Flutter 152997880044: 1532 testes, incluindo pontos, horários, persistência e projeções de exportação (DTOs, não PDF/DOCX físicos); dez testes Python e 191 apontamentos históricos. Database 152997878463: 1083 pgTAP/46 suítes. Mantidos 103 contratos offline, 83 migrations, 77 funções, 145 dimensões, 219 referências e 317 pendências.
- Realtime 152997879599 / 49671877065: verificador 12/12; warm histórico 5211 ms; A 6589/6595/6537, B 4119/4121/4097, C 3620/3639/3603, D 4138/4123/4123 ms. 12/12 operações assinadas, 25013 linhas/251 páginas em cada uma; máximo 6595 ms, margem 1405 ms. J11, 14 paridades M83, M84 integrada descartável e rollback exato confirmados. 11ª série: 132 tentativas, 117 concluídas, 15 canceladas, 13 amostras de contadores e seis componentes nesta série. As dez séries anteriores foram preservadas.
- Inventários (SHA-256 dos manifestos): Android, 152997879826, 1 arquivo, b0c411ae9917c99126e35effb0641d4e8051d798b1db0d501cc1877a2cad92c2; Web, 152997880098, 42 arquivos, face572a40905d7bf655433db5cfc9119eb30c4b7434e888d8c9ce07141b6820; Windows, 152997879535, 19 arquivos, 8c6215ab2ba4a3d9aca31df4938af0193e7b78e22dcbece74a32ab86cb5fe8b8.
- A passagem em a0f172b não comprova a causa nem uma correção do 57014. Plano controlado, R6.12-G e os 54 ensaios físicos pendentes permanecem. Sem stack equivalente no ambiente disponível (Docker/socket, Supabase CLI e psql indisponíveis), sem reprodução local do CAPTURE e sem alterações hospedadas.

### Candidato funcional: edição atômica de paradas

Detectado no modo local: uma edição com dois pontos ocupados a remover podia remanejar o primeiro antes de rejeitar o segundo por falta de destino. Isolando o método de produção `updateVehicle` em Dart com objetos mínimos, a versão anterior reproduziu a mutação parcial. A candidata valida todos os destinos antes de aplicar qualquer remanejamento; no mesmo ensaio, rejeitou sem mutação, aceitou o mapeamento completo e preservou alocações inativas e de outro veículo. Nenhuma mudança em regras de autorização, migrações ou backend remoto.

Nova prova Flutter `test/unit/r612_boarding_stop_remap_atomicity_test.dart`: rejeição sem mover passageiros, edição válida, reabertura, exportação da lista e 24690 centavos preservados. Candidata, com expectativa de 1533 testes Flutter; homologação condicionada à execução e ao CI. Não incrementa nem aprova os ensaios físicos. CI decorrente de correção funcional, não exclusivo de documentação.

## Auditoria de 5a44c30 e ajuste de integridade dos dias — 15/12/2026 BRT

- **5a44c309b30109dc8c34f4313b5b598868c33dd3**: 5/6 workflows e 10/11 jobs; Flutter 153019045066 aprovou 1533 testes, incluindo atomicidade de remapeamento, e manteve 191 apontamentos históricos. Database 153019044700: 1083 pgTAP em 46 suítes. Android 153019045306, Web 153019044704 e Windows 153019045012 confirmam os três marcadores de inventário; não equivalem a ensaio físico. A baseline integrada verde permanece a0f172b.
- Realtime 153019045809: 9/12 operações reais CAPTURE; A cancelou 3/3 com 57014. J11, 14 paridades M83, M84 descartável e rollback exato aprovados separadamente. 12ª série registrada: 144 tentativas, 126 concluídas e 18 canceladas, sem substituir as 11 primeiras. Verificador offline 12/12. Limite 8000 ms, 25013 linhas/251 páginas por conclusão. Sem correção causal nem reprodução equivalente nesta sessão.
- O armazenamento local agora rejeita dias inexistentes/de outro evento e a remoção de dias com histórico de alocação ao editar um passageiro; dias válidos repetidos são deduplicados, alinhando este recorte com a RPC existente `replace_passenger_days`. O teste novo cobre rejeição sem escrita, alteração válida, reabertura e preservação de alocação e pagamento. Quatro casos do método isolado (Dart com dependências substituídas) falharam antes e passaram depois; a suíte Flutter completa deve ser validada em CI. Nenhuma dimensão ou ensaio físico foi promovido com base nessa verificação local.
- 83 migrations verificadas por nome, tamanho, SHA-256 e blob Git; 145/462 dimensões, 219 referências, 317 pendências, 54 ensaios físicos e R6.12-G preservados. Sem alteração de SQL, workflows, M84 em São Paulo, ambientes hospedados, R7 ou F5.

## Auditoria de 2baeedc e atomicidade familiar na desistência coletiva (16/12/2026 BRT)

- **2baeedc3da893fc4be6117ba68865382f5638ac4**: 5/6 workflows e 10/11 jobs. Flutter 153036379536: 1534 testes, incluindo a edição de dias da viagem, 191 apontamentos históricos e dez testes Python. Database 153036379646: 1083 pgTAP/46 suítes. 103 contratos offline; três inventários (Android 153036379862, Web 153036379203, Windows 153036379533). Nenhum ensaio físico inferido.
- Realtime 153036387668: CAPTURE 9/12 operações reais; três cancelamentos no caminho histórico, nove conclusões com 25013 linhas/251 páginas. J11, 14 paridades M83, M84 integrada descartável e rollback exato aprovados. Série 13: 156 tentativas acumuladas, 135 concluídas, 21 canceladas; doze séries anteriores intactas. Baseline a0f172b, limite de 8000 ms, plano de reprodução e investigação do 57014 preservados.
- Corrigida a desistência coletiva local: incluir o responsável exige incluir todos os Colos ativos vinculados naquele dia. O grupo incompleto é rejeitado antes da confirmação ou escrita, sem impedir desistência só do Colo nem alterar o outro dia. No teste isolado com o método real e dependências substituídas, dois casos falhavam antes, e os quatro passaram depois. Regressão Flutter acrescentada à suíte de alocação de Colo; execução completa pendente no novo CI.
- 83 migrations conferidas por nome, tamanho, SHA-256 e blob; matriz, 54 ensaios físicos e R6.12-G inalterados. Sem mudanças SQL, workflow, ambiente hospedado, autorização, volumes ou timeouts; R7/F5 não iniciadas.

## Baseline 4a78f2b e proteção do ponto de embarque histórico (16/12/2026 BRT)

- **4a78f2b38d9feba9275edf6e779867564f871d0b** é a nova baseline integral: 6/6 workflows e 11/11 jobs. Os checkpoints anteriores, incluindo a0f172b, foram preservados. Flutter 153356705489: 1535 testes, incluindo a desistência familiar incompleta, 191 apontamentos estáticos históricos e dez testes Python. Database 153356707052: 1083 pgTAP/46 suítes. 103 contratos offline. Inventários Android 153356705918, Web 153356705985 e Windows 153356706008, todos no mesmo SHA. Inventários não comprovam ensaio físico.
- Realtime 153356706712 / 49778909663: 12/12 operações CAPTURE reais, 25013 linhas/251 páginas cada, máximo 6622 ms, margem 1378 ms. J11, 14 paridades M83, M84 integrada descartável e rollback exato confirmados. Série 14: 168 tentativas acumuladas, 147 concluídas e 21 canceladas; treze séries anteriores intactas. Novo verde não prova a causa do 57014.
- Protegido o ponto de embarque das alocações históricas no armazenamento local: edição ou limpeza só para alocação ativa, seguindo a regra de estado da RPC `update_allocation_stop`. Teste isolado Dart do método com dependências substituídas: dois casos históricos falharam antes; os quatro casos passaram depois. Nova regressão Flutter cobre transferência de ponto em alocação ativa, desistência, rejeição de edição/limpeza e recarga do histórico. Execução integral pendente no CI do novo commit.
- 83 migrations verificadas por nome, tamanho, SHA-256 e blob. R6.12-G, matriz e 54 ensaios físicos pendentes preservados. Nenhuma alteração em SQL, workflow, autorizações, volumes, timeouts ou ambientes hospedados. Não iniciadas R7/F5.

## Auditoria de ea2b890 e atomicidade do cadastro com pagamento (16/12/2026 BRT)

- **ea2b890b3ca808b3c52cfd1481694fa68fc2d93a**: 5/6 workflows e 10/11 jobs. Flutter 153395665537: 1536 testes, incluindo a proteção do ponto histórico; 191 apontamentos e dez testes Python. Database 153395666392: 1083 pgTAP/46 suítes. 103 contratos offline e três inventários Android 153395665986, Web 153395666016 e Windows 153395666017; não constituem ensaios físicos.
- Realtime 153395666395: verificador offline 12/12; CAPTURE 9/12 operações reais, três cancelamentos 57014 no histórico. As nove concluídas mantiveram 25013 linhas/251 páginas. J11, 14 paridades M83, M84 descartável e rollback exato aprovados. Série 15: 180 tentativas, 156 concluídas, 24 canceladas, 14 séries anteriores intactas. Baseline 4a78f2b; investigação 57014 sem demonstração causal.
- Na venda local de passagem, a validação do pagamento agora termina antes de publicar passageiros, sugestões ou a passagem. Antes, uma destinação superior ao recebido removia os passageiros provisórios, mas deixava sugestões novas ou sobrescritas. Em Dart isolado com o método real, a prova de sugestões falhou antes e passou depois; os casos de venda válida e de rejeição sem criar a passagem/passageiros passaram nas duas versões. Nova regressão Flutter inclui recarga; execução integral pendente no novo CI.
- 83 migrations verificadas por nome, tamanho, SHA-256 e Git blob. Matriz, 54 ensaios físicos pendentes e R6.12-G mantidos. Sem alterações SQL, workflows, autorizações, timeouts, volumes, ambientes hospedados, R7 ou F5.

## Auditoria de 08e4545 (16/12/2026 BRT)

HEAD `08e4545411609bf4d56c0017bca5d9243c724a4b`: 5/6 workflows, 10/11 jobs. Flutter 1537, 191 apontamentos, inventários Android/Web/Windows; Database 1083 pgTAP em 46 suítes, 77 fingerprints exatos; protótipos offline 103/103. Realtime 153412584213 falhou no warm histórico com 57014 (8010 ms observados, M82 1450 ms com volume integral). A/B/C/D, J11 e as paridades M83 integradas não foram alcançados. M84 integrada descartável e rollback exato passaram separadamente. Sem nova série no inventário e sem promoção de baseline. Ver [detalhes do CAPTURE](r6-capture-57014-investigation.md). R6.12 aberta; causa não comprovada e ensaios físicos não realizados nesta auditoria.

### Venda local: escopo e contagem de diárias

Na criação local de passagem, um dia de outro evento é recusado antes da gravação, e dias repetidos contam uma vez por passageiro, mantendo a destinação explícita. No ensaio Dart isolado com o método real e cálculo financeiro extraído da aplicação, os dois casos falharam no código anterior (aceite do dia externo e duas tarifas para um dia) e passaram após a correção. O novo teste Flutter cobre agenda, resumo financeiro, destinação e recarga do estado; execução completa pendente no CI. Sem alteração de SQL, APIs remotas, regras de autorização ou gates.

## Auditoria de 26e1855 e preservação de histórico na edição local

- HEAD auditado: 26e1855efe6f79001d37421b05e25bfc8937eb3c, 5/6 workflows e 10/11 jobs. Flutter 1538, incluindo a regressão da venda local, 191 apontamentos históricos, 1083 pgTAP em 46 suítes, 103 contratos offline e inventários Android/Web/Windows. Realtime 153471447209 falhou com 57014 antes das 12 operações; verificador offline 12/12 e M84 descartável/rollback aprovados separadamente. Mantida a baseline 4a78f2b e o inventário de 15 séries; detalhes em [CAPTURE](r6-capture-57014-investigation.md).
- A edição local da passagem e a edição direta de dias agora compartilham a proteção de histórico: um dia vinculado a alocação (ativa ou histórica) ou destinação financeira não pode ser removido. A edição integral rejeita dias externos e evita duplicação de diária. A edição permitida de dia sem histórico não muda o pagamento existente.
- Cinco cenários do ensaio Dart isolado falharam antes e passaram depois com os métodos reais e dependências de persistência e permissão substituídas. A nova regressão Flutter acrescenta recarga e reconciliação financeira; ainda pendente no novo CI. Migrations e inventário CAPTURE inalterados, sem mudança de SQL, autorização, timeout ou ambiente hospedado. R6.12 aberta; sem ensaio físico demonstrado.
