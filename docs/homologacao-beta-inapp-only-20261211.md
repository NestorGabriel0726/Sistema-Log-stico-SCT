# SCT — Registro de homologação técnica Beta in-app-only

**Data:** 11/12/2026. **Decisão:** homologação técnica concluída para o escopo local/CI descartável do primeiro Beta in-app-only. Este registro formaliza o parecer emitido na conversa de auditoria, não constitui aceite de produção nem autorização de piloto real.

- Código homologado: [9a165e0462cfbb03a59dc161e0d9e366684b3abc](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/commit/9a165e0462cfbb03a59dc161e0d9e366684b3abc), branch `sct/beta-inapp-only`.
- Freeze histórico: `sct/android-web-windows@92123da84d9c416977f49c3ab58da4bbc3688475`; comparação confirmou estado idêntico.
- Baseline anterior: `e0c3426`, R4 e F4 local descartável; 75 migrations. Beta acrescentou 76–78.
- Registro em branch documental `docs/sct-beta-homologacao-20261211` derivada do SHA aprovado; nenhuma promoção, merge, tag ou mudança de código funcional. O HEAD funcional permanece no SHA acima. Os seis workflows têm filtros de push por branch que não incluem esta branch documental; não reexecutar testes por este registro.

## 1. Evidências CI — 6 workflows / 11 jobs

Resultados e links abaixo referem-se ao SHA homologado, não ao commit documental. Reutilizam consultas de status e logs realizadas na auditoria anterior, inclusive a conclusão do Realtime #301. Não foram solicitadas novas execuções.

| Workflow | Job / evidência | Conclusão | Prova principal |
|---|---|---|---|
| Flutter CI #416 | [analyze-and-test (150285169990)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446456/job/150285169990) | Sucesso | 1.500 Flutter; P2 real, R44 origem fixa, 3+2 Web; 190 infos |
| Flutter CI #416 | [build windows (150285170261)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446456/job/150285170261) | Sucesso | Build Windows Debug |
| Flutter CI #416 | [build web (150285170312)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446456/job/150285170312) | Sucesso | Build Web |
| Flutter CI #416 | [build android (150285170350)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446456/job/150285170350) | Sucesso | Build Android Debug; cache Gradle exato |
| Database Validation #342 | [PostgreSQL 17 Migrations & pgTAP (150285170542)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446495/job/150285170542) | Sucesso | 46 arquivos / 1.075 pgTAP; P1; P5 80/80; M78 |
| Realtime Transport #301 | [realtime-transport (150285356472)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446679/job/150285356472) | Sucesso | P6; R4; reset 78; 3 rodadas; 8437 linhas |
| Session Gate Preflight #227 | [android-keystore (150285170308)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446536/job/150285170308) | Sucesso | Instrumentação -1, exit 0, F3 interop |
| Session Gate Preflight #227 | [session-gate (150285170720)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446536/job/150285170720) | Sucesso | Contratos sessão/atestação/kill switch/worker desabilitado |
| Session Gate Preflight #227 | [prototype-contracts (150285170743)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446536/job/150285170743) | Sucesso | 103/103 contratos offline |
| Firebase SDK Probe #223 | [android-offline-probe (150285376460)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446524/job/150285376460) | Sucesso | 2/2; debug/release; manifesto inerte, cache exato |
| Secret Scan #203 | [secret-scan (150285170491)](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48870446554/job/150285170491) | Sucesso | 798 arquivos / zero findings de alta confiança |

Quantitativos: 1.500 testes Flutter, 1.075 pgTAP da suíte principal (46 arquivos; inclui matriz P5 de 80 testes, também executada separadamente), backfill 17/17, Web histórico 3/3 + Beta 2/2, contratos offline 103/103, 78 migrations, builds Android/Web/Windows 3/3, Firebase 2/2, Secret Scan 798/0. Análise estática 190 apontamentos informativos não bloqueantes; não equivale a ausência de dívida técnica. Não afirmar builds iOS/macOS neste SHA. Baselines históricas de outros SHAs permanecem preservadas, sem somar contagens de suítes sobrepostas.

## 2. Fechamento das provas residuais

| Critério | Evidência aceita no escopo Beta |
|---|---|
| P1 | Concorrência de ocorrências distintas/iguais, rollback sob contenção, destinatários exatos, mesma chave entre congregações, alteração estrangeira negada, leitura própria, outbox/jobs zero. |
| P2 | Provider real de notificações e fábrica real; árvore montada preservada; revogação, troca de conta/ambiente/sessão/geração e retorno A→B→A; ausência de acesso Push e controle positivo; criação/encerramento SDK via tester.runAsync, timeout de descarte não ignorado. Seleção de identidade é fixture, não autenticação remota real. |
| P3 | Contratos históricos de autenticação, logout e retirada de autoridade preservados; acesso real apenas na stack local descartável. |
| P4 | Cinco provas Web: 3 históricas + 2 Beta; simulador histórico como fonte única. Não equivale a piloto Web em dispositivo físico. |
| P5 | 80/80 pgTAP; ACL e chamadas diretas, SQLSTATE 42501 e bloqueios P0001, ausência de mudanças indevidas em FID/enrollment/outbox/jobs. |
| P6 | Abertura parcial pela função compartilhada, falha após abertura e durante lease descartável; sensibilidade ao restore ausente; EXIT trap e verificação independente fail-closed. |
| R4 | Predicado com escopo de origem fixo, unitários e barreiras integradas piloto/CDC/margem; isolamento e revogação; volumes e paridade. |
| M78 | P0001 intencional em baseline 77 não trivial; comparação integral de catálogo, controles e linhas; instalação legítima e reset limpo 78. |

Marcadores: `PASS: Beta M78 full catalog and nontrivial data rollback exact`; `PASS: Beta Dart finally restore-skip sensitivity verified`; `PASS: Beta P6 EXIT trap and Realtime injected-fault proofs verified`; `PASS: R4.4B2b/c clean reset applied all 78 migrations without manual installation`.

## 3. R4 — medições do Realtime #301

| Rodada | Aberturas autorizadas (ms) | Negadas |
|---|---|---|
| 1 | 4444 / 5390 / 4827 | 2/2 |
| 2 | 4758 / 4110 / 5417 | 2/2 |
| 3 | 3787 / 5048 / 5117 | 2/2 |

Margem financeira: 1205 raízes, 1206 pagamentos, 1205 destinações, 12050000 centavos esperados, 1205000 recebidos, 300 estornados. Abertura 7512 ms (<8000); folga 488 ms; paginação 471 ms / 86 chamadas; fechamento 9 ms; operação total 8195 ms. `R44B2_MARGIN_DIGEST rows=8437 parity=exact`. O teto de 8 s é de abertura, não do total. As três amostras de atividade são pós-rodada (`sample=post`), não prova de atividade simultânea; a concorrência é comprovada pelo teste. Comparações controladas e aquecimento de piloto não representam benchmark causal ou SLA.

Operacional: 1205 alocações ativas em 7181 ms (cap 1000, orçamento 20 s); 1206 registros veículo/dia em 4107 ms; cinco usuários e 100 passageiros, maior carga inicial 2480 ms; CDC 453 ms; margem 1207 passageiros, 1208 históricos, 2407 check-ins em 5476 ms; 5001 raízes de volume financeiro; canais restantes zero. Variação observada na abertura de margem (4762 ms em ba6cccf vs 7512 ms neste SHA) e timeouts 57014 históricos exigem acompanhamento, não flexibilização. Provas de comprovantes históricos incluem metadados, não volume equivalente de objetos reais. Leituras operacionais independentes não são snapshot MVCC global.

## 4. F4 — pendências externas e condições

A referência de custódia [r36f4-connection-custody-review.md](r36f4-connection-custody-review.md) registra a homologação descartável de Node 24.24.0 + Deno, Postgres.js, TLS, isolamento e paridade. F4 permanece aberta; a sequência abaixo organiza as dependências E2–E8 citadas no histórico, não transfere critérios para F5 nem altera a decisão anterior.

| Pendência | Entrega futura condicionada a autorização | Status |
|---|---|---|
| E2 endpoint/CA/rota | Endpoint PostgreSQL autorizado, TLS verify-full, rota/egress, ACL e ensaio de conexão/revogação reais. | Bloqueada |
| E3 Cloud Run/identidades | Provisionamento isolado por papel, identidade de serviço, invocação autenticada, limites e egress efetivo. | Bloqueada |
| E4 Secret Manager | Custódia por identidade, acesso mínimo, rotação/revogação e ausência de exposição; nenhuma credencial real no Git. | Bloqueada |
| E5 CRL/status oficial | Compatibilidade/freshness/revogação com fonte oficial real e falha fechada. | Bloqueada |
| E6 JWKS/issuer | Fonte e emissor autorizados, validade/rotação/revogação, verificação real. | Bloqueada |
| E7 hardware físico | Android TEE/StrongBox, RootOfTrust e cadeia real; emulador não substitui. | Bloqueada |
| E8 revisão independente | Aceite externo dos controles, evidências, limites, custos e operação. | Bloqueada |

E9 Push/F5 bloqueado; E10 iOS/macOS suspenso conforme escopo anterior. A arquitetura Supabase + Node LTS + Cloud Run + Secret Manager é candidata condicionada, não infraestrutura contratada. Nenhum envio, fonte oficial live, chave, endpoint, deploy ou recurso será configurado nesta formalização. F4 local homologada, F4 integral NÃO homologada. Push fora do primeiro Beta; somente notificações internas, com controles server-side default-off, worker real desabilitado e zero destinos reais nas provas.

## 5. Roadmap R0–R10

Ver [roadmap-beta.md](roadmap-beta.md), cuja tabela foi atualizada apenas neste ramo documental. R0–R2 encerradas; R3 homologada no recorte do primeiro Beta in-app-only, aberta no escopo integral F4/E2–E8; R4 encerrada localmente e revalidada. R5–R10 permanecem pendentes. A homologação técnica do recorte não é o marco de publicação R7. R5 depende de decisão expressa sobre o aceite do recorte de R3 e autorização de início, sem declarar F4 integral encerrada. F5 não iniciada.

## 6. Checklist de preparação para o primeiro piloto real (proposta, não execução)

Base do roadmap: própria congregação, até cinco usuários incluindo administrador, cerca de 100 passageiros; referência de ensaio e não limite comercial ou de capacidade. Android/Web prioridades; Windows conforme dispositivo; não pressupor iOS/macOS. Sem cobrança/assinaturas.

| Marco | Requisito para liberar a etapa |
|---|---|
| Antes de R5 | Responsável aceita formalmente recorte in-app-only para sequência R5–R9, sem dispensar E2–E8 para Push. Define equipe, evento e critérios de aceite. |
| R5 integrada | Exercitar cadastro, convites, permissões, eventos/dias, veículos/pontos, passagens/passageiros, menor/estudante/Colo, realocação, check-in/out, pagamentos/destinações/estorno, comprovantes, relatórios M7, notificações in-app, reconciliação e recuperação. Dados fictícios; testar negações e perda de rede. |
| R6 preparação remota | Autorização explícita; confirmar projeto/region São Paulo e estado real (docs históricos de 17 migrations não são plano atual). Revisar cadeia 78; plano de backup/restore incluindo Storage privado, migração/rollback, Auth, convites, RLS, observabilidade/custos/quotas, segregação de ambientes. Testar remoto apenas autorizado; manter Push OFF. |
| R7 distribuição | Build de release de revisão autorizada, identificação e assinatura, checksum e origem, instalação/atualização/retirada em dispositivos da equipe, HTTPS e instruções de acesso; não confundir builds CI com APK distribuível homologado. |
| R8 simulação | Ensaio completo com dados fictícios e cinco contas reais de teste autorizadas, aproximadamente 100 passageiros, operações concorrentes e falhas de rede, auditoria de centavos, listas M7, restauração e contingência manual. |
| R9 evento piloto | Aceite do coordenador e equipe, instrução de privacidade e acesso mínimo, dados pessoais estritamente necessários, informação aos participantes e tratamento de documentos/menores, suporte e fallback de lista/manual. Somente após gates R5–R8. |
| R10 estabilização | Registro de defeitos, tempos de abertura/CDC, falhas, reconciliação, feedback, consumo de infraestrutura e correções priorizadas; avaliar expansão somente após aceite. |

Critérios propostos para go/no-go: nenhum incidente crítico de isolamento/financeiro; nenhuma divergência de centavos; listas e ocupação coerentes; acesso e revogação testados; Push suspenso; recuperação e contingência ensaiadas; acompanhar orçamento original de abertura 8 s e paginação 20 s, registrar anomalias sem maquiar métricas. Suspender distribuição/piloto em caso de vazamento, corrupção, perda de dados ou falha de integridade, retornar ao procedimento manual e investigar. Aceite operacional, autorização de uso de dados e decisão de implantação são responsabilidades humanas, não concedidas por este documento.

## 7. Decisão e rastreabilidade

Homologação técnica Beta in-app-only: **APROVADA** em 9a165e0462cfbb03a59dc161e0d9e366684b3abc. Não é release público, promoção, implantação ou homologação de hardware/Push. A próxima decisão humana é autorizar ou não a fase R5 no recorte aprovado. Nenhuma atividade R5/F5, alteração hospedada, credencial real, merge ou cobrança foi iniciada por esta formalização. O commit documental não substitui o SHA testado e não reivindica CI próprio. Os riscos de desempenho e as pendências externas permanecem explícitos.
