# R6.12 — auditoria independente do relatório de Sérgio (15/12/2026)

Decisão: relatório aceito quanto à correspondência com o CI e à delimitação da investigação. R6.12-G homologada no escopo de compilação/inventário CI. R6.12 integral continua aberta. Não é homologação de dispositivo, publicação, procedência criptográfica do build ou correção causal do CAPTURE.

Branch: sct/r5-integrated. SHA auditado: 72e23ae02c3b9a2a0876a4f25a03250d6e3b2011. Baseline verde integral: 387f704c1a39bc6b40fe72370ce2b4790365989f. Comparação: oito commits à frente, zero atrás; nenhuma mudança de produção, migrations ou teste integrado Realtime. Repositório não promovido nesta rodada.

## CI confirmado por consulta independente

| Workflow | Run | Jobs | Resultado |
|---|---:|---|---|
| Flutter | 49618542868 | 152807128082, 152807128415, 152807128457, 152807128631 | 4/4 |
| Session Gate | 49618542920 | 152807128126, 152807128636, 152807128796 | 3/3 |
| Firebase | 49618542962 | 152807129251 | 1/1 |
| Database | 49618543089 | 152807129173 | 1/1 |
| Secret Scan | 49618543091 | 152807129712 | 1/1 |
| Realtime | 49618543066 | 152807129078 | 0/1 |

Total 5/6 workflows e 10/11 jobs. 1523 Flutter, 191 apontamentos, dez testes Python, 1075 pgTAP em 46 suítes, 103 contratos offline, fingerprint 77/77 sem divergência, R612_PRIORITY_BEHAVIOR, R612_CREATE_ENV_RACE commit/rollback. Inventário 83/83 por nomes, tamanhos e blobs Git. Matriz 77 funções, 46 suítes, 49 referências, 41/462 dimensões vinculadas, 421 pendentes de aplicabilidade ou evidência, zero homologações individuais definitivas.

## R6.12-G — três manifestos no CI

| Plataforma | Job | Arquivos | Bytes | SHA-256 do manifesto |
|---|---:|---:|---:|---|
| Android | 152807128415 | 1 | 175451857 | `7d31f391b26c2430b02207a35fab42bfc8d51d16c7393bbf52b7f4d0ca9b7f97` |
| Web | 152807128457 | 42 | 45520667 | `ec81f361bc62660e2be8d79abe51e4627f4d4bbda232331ec57fd5b038ebe8e5` |
| Windows | 152807128631 | 19 | 193103516 | `75565ca5f772a45b0b3d56567d7506a739ad2bee430df01397ba85b9e3d11ae8` |

Os marcadores R612_ARTIFACT_INVENTORY declaram o SHA auditado. Os três builds e suas etapas de inventário passaram, inclusive Windows. O SHA-256 é do JSON canônico, não assinatura de procedência nem hash direto do pacote. O manifesto completo e os binários não foram recuperados nesta auditoria. Ensaios físicos e callback seguem pendentes.

## CAPTURE

Realtime 152807129078: M82 instalada 1487 ms, 25013 linhas/251 páginas. Aquecimento histórico inicial cancelado com 57014 em 8006 ms, etapa r42c2b_root_volume_baseline_warm. R612_CAPTURE_CHECKER 12/12 offline; R612_EARLY_COMPONENT read_only_no_snapshot_leak=true; M84 integrada e rollback exato aprovados separadamente. Doze operações A/B/C/D, J11 e 14 paridades M83 não alcançadas. Não registrar zero medições como doze operações reprovadas. Evidências anteriores permanecem associadas aos respectivos SHAs. Nenhuma prova causal. Plano: [reprodução controlada](r612-capture-controlled-reproduction-plan.md).

## Limites da auditoria

Os testes locais e comandos de Sérgio são evidências por ele relatadas; não foram reexecutados nesta sessão. A verificação independente de Git comparou nomes, tamanhos e blobs, não recalculou SHA-256 de cada migration. Não houve execução local de banco, Flutter, instalação de aplicativo ou acesso a ambiente hospedado. Não houve alteração de código, execução de CI, mudança de permissões ou avanço R7/F5. Baseline verde preservada.
