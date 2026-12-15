# R6.12-H — ficha de ensaio dos aplicativos (pendente)

Este roteiro complementa a prova Flutter aprovada em 697df8b e 72e23ae, não a substitui nem representa execução física. A R6.12-G está homologada exclusivamente para os builds e marcadores do CI em 72e23ae. Ver [auditoria](r612-auditoria-sergio-20261215.md).

## Pré-condições

Operador e dispositivo autorizados, build identificado, versão/plataforma registradas, ambiente local e dados fictícios. Registrar a origem do artefato sem atribuir SHA desconhecido. Se o manifesto original não estiver disponível, não presumir identidade com o CI. Não usar dados reais, credenciais reais, ambiente hospedado ou publicação. A confirmação interativa de callback permanece separada e pendente de ambiente autorizado.

## Critérios funcionais observáveis

O cenário já aprovado com armazenamento simulado usa evento 10–11/07/2027, tarifa 12345 centavos, idade mínima 6 e veículo de 3 assentos. Adulto em dois dias; menor no primeiro; estudante no segundo; Colo isento e Colo pagante nos dois dias, nascimento 11/07/2021 e 10/07/2021 respectivamente, ambos vinculados ao adulto. Menor e estudante com responsável informado. Registro e pagamento em 01/07/2027. Seis destinações de 12345 centavos.

| ID | Ação | Resultado esperado | Android | Web | Windows |
|---|---|---|---|---|---|
| H01 | Abrir build autorizado | Inicialização sem falha | Pendente | Pendente | Pendente |
| H02 | Confirmar modo local e criar evento/veículo | Dois dias, três assentos por dia | Pendente | Pendente | Pendente |
| H03 | Cadastrar grupo | Cinco passageiros únicos, dois vínculos Colo | Pendente | Pendente | Pendente |
| H04 | Registrar pagamento fictício | 74070 centavos, seis destinações, saldo zero | Pendente | Pendente | Pendente |
| H05 | Alocar passageiros | Oito alocações, três assentos e quatro pessoas por dia | Pendente | Pendente | Pendente |
| H06 | Conferir consumidores | Financeiro, ocupação, métricas de check-in e lista coerentes | Pendente | Pendente | Pendente |
| H07 | Fechar e reabrir | Mesmos dados, vínculos, valores e alocações | Pendente | Pendente | Pendente |
| H08 | Conferir modo de operação após reabertura | Modo local preservado, sem escrita hospedada | Pendente | Pendente | Pendente |

Para cada plataforma registrar data, versão do sistema, SHA conhecido do código, identificação do artefato local, resultado de cada ação, evidência sanitizada e impedimento. Não marcar aprovação por inferência de build ou teste automatizado. Não incluir informações pessoais nos registros. Encerrar apenas o escopo efetivamente comprovado. Nenhum caso físico foi executado nesta sessão.


## Ensaio complementar H09/H10 — proposto, ainda não executado

Evento fictício de dois dias com tarifa 12345 centavos, um passageiro adulto nos dois dias e veículo de um assento. Registrar pagamento inicial de 24689 centavos com destinações de 12345 para o primeiro dia e 12344 para o segundo. H09: primeiro dia permite alocação; segundo dia permanece sem alocação, com um centavo pendente, inclusive após reabrir. H10: registrar um centavo destinado ao segundo dia, alocar uma única vez, conferir que a tentativa duplicada não cria nova alocação e reabrir; total 24690, saldo zero, dois registros de pagamento, primeiro registro preservado, uma alocação por dia. Android/Web/Windows: todos pendentes. Novo teste automatizado candidato `test/unit/r612_daily_settlement_persistence_test.dart` usa armazenamento simulado; não confundir com ensaio físico nem com aprovação CI. Manter H01–H08 intactos.


## Ensaio complementar H11/H12 — proposto, ainda não executado

Cenário separado: um adulto, uma diária de 12345 centavos, pagamento integral, dois veículos de um assento. H11: alocar na origem, solicitar transferência sem confirmar e conferir que não houve mudança; confirmar, verificar origem com histórico de realocação e destino com uma alocação ativa. H12: registrar desistência no destino, conferir dois registros históricos, nenhum assento ocupado, pagamento e valor contratual de 12345 centavos preservados, saldo zero; fechar e reabrir e repetir as conferências. Android/Web/Windows: todos pendentes. Teste candidato `test/unit/r612_operational_history_persistence_test.dart` usa armazenamento simulado. H01–H10 preservados.


## Preparação da coleta física — baseline verde 1485b09 (15/12/2026)

Os 1525 testes Flutter e dez testes Python foram aprovados no CI; os cenários H01–H12 continuam sem execução física. Os seguintes marcadores de inventário do mesmo SHA verde foram conferidos na auditoria anterior. Não são hashes dos binários nem prova de procedência ou de disponibilidade local.

| Plataforma | Job CI | Arquivos | Bytes | SHA-256 do manifesto |
|---|---:|---:|---:|---|
| Android | 152897911231 | 1 | 175451857 | c0857fb2f326f4d7142cada938c1de46d1a968e15416de473f886f2efb0a0fcd |
| Web | 152897911181 | 42 | 45520667 | ec1823726f3842bc754910e21273326e73ceb506d51d7d1b1c4441489609acc4 |
| Windows | 152897910535 | 19 | 193103516 | de21636d1f31d8742bcbe8dc8f7cf130a6c37715ccc1d645519860d291f31b73 |

Ficha de coleta por plataforma (preencher somente no dispositivo autorizado): versão do SO; origem comprovada do build; SHA do código; hash do APK ou manifesto dos arquivos locais; data; H01–H12, resultado observado, evidência sanitizada e impedimento por caso. Confirmar os valores de referência das três famílias de ensaios acima antes e depois da reabertura. Se o artefato local não estiver disponível ou a origem for desconhecida, registrar impedimento, sem atribuir identidade com o CI. 0/36 casos físicos comprovados nesta revisão; não altera R6.12-G nem autoriza publicação, dados reais, ambiente hospedado ou callback remoto.


## Ensaios H13/H14 — candidatos, não executados

Novo cenário sintético: um adulto pagante nos dois dias, tarifa 12345 centavos, veículo com um assento, pagamento 24690 e duas destinações. H13: registrar ida presente/volta ausente no dia 1 e ida ausente/volta presente no dia 2 (confirmar antecipação pelo fluxo normal, quando aplicável), reabrir e conferir os quatro estados; reverter somente a volta do dia 1, reabrir e verificar as métricas e a preservação dos demais registros. H14 em fixture separada: desistir da alocação do dia 2, reabrir, verificar lista ativa dia 1, histórico dia 2, zero assentos ocupados dia 2 e valores financeiros preservados. Android/Web/Windows: todos pendentes. Testes candidatos em test/unit/r612_checkin_query_persistence_test.dart usam SharedPreferences simulado, não dispositivos físicos. H01–H12 preservados; total proposto 42 verificações físicas, zero comprovadas. Não confundir preparação com homologação.


## Aprovação automatizada H13/H14 — 3e20532 (15/12/2026)

Flutter job 152936315828 confirmou individualmente os dois novos testes R612 de persistência de presença/ausência e reversão em dois dias e de histórico de desistência/consulta ativa após hydrate. Total 1527 Flutter, dez testes Python e três inventários no CI. Checkpoint integrado 11/11 aprovado. Os 42 casos físicos H01–H14 × Android/Web/Windows continuam pendentes; nenhuma instalação, callback ou persistência física foi comprovada por estes testes simulados.


## Ensaios H15/H16 — candidatos, não executados

Cenário independente: adulto em dois dias, tarifa 12345 centavos, primeiro recebimento Pix de 12345 em 01/07/2027 (6000/6345 por dia), pagador A diferente do comprador. H15: segundo recebimento em espécie de 12345 em 02/07/2027 (6345/6000), pagador B; reabrir, conferir resumo de 24690 centavos, duas transações, um beneficiário, uma passagem, datas de pagamento distintas das datas de viagem, filtro de 02/07 com 12345 em espécie e zero Pix, registros e duas destinações de cada transação intactos. H16 em fixture separada: tentar segundo recebimento de 12345 com destinações somando 12346; rejeição, reabertura e conferência de saldo 12345, primeiro registro exato e inexistência de nova transação na consulta. Testes candidatos em test/unit/r612_receipts_query_persistence_test.dart, SharedPreferences simulado. Nenhum dispositivo executado; H01–H14 preservados, total proposto 48 verificações físicas, zero comprovadas. Não confundir metadados financeiros com validação de bytes de comprovantes.


## Resultado automatizado H15/H16 — ab87c24 (15/12/2026)

Flutter 152957850379 confirmou os dois marcadores individuais e 1529 testes totais. Os cenários de recebimentos por data e rejeição de destinação excessiva passaram em armazenamento simulado. O checkpoint integrado não foi homologado (Realtime reprovado antes da série CAPTURE); não há execução física ou validação dos bytes de comprovantes. H01–H16 em três plataformas: 48 verificações físicas pendentes. Baseline verde 3e20532 e R6.12-G preservadas.


## Ensaios H17/H18 — candidatos, não executados

Dois passageiros fictícios homônimos com documentos distintos, duas passagens de um dia a 12345 centavos cada. H17: uma passagem quitada e outra sem pagamento; reabrir, conferir duas identidades, uma passagem e um passageiro com pendência financeira, saldo 12345; quitar a segunda, reabrir e conferir zero pendências, duas identidades e registro original intacto. H18 em fixture separada: registrar as duas passagens na mesma data civil, primeira quitada e segunda com dois recebimentos de 6000 e 6345 na mesma data; reabrir, conferir duas passagens, dois cadastros, três transações e 24690 centavos, nenhuma ocorrência na data seguinte. Testes candidatos em test/unit/r612_passage_passenger_query_persistence_test.dart, armazenamento simulado; H01–H16 preservados, total proposto 54 verificações físicas, zero comprovadas. Nenhuma prova física ou nova homologação integrada.


## Homologação automatizada H15–H18 e ficha consolidada — 76f52ec (15/12/2026)

Baseline 76f52ec7a9a8ac7b6674f4c2eac0b27b75ff6004: onze jobs aprovados; Flutter 152972586186, 1531 testes e marcadores individuais H15–H18. Aprovação automatizada com SharedPreferences simulado, não execução física. Inventários conferidos no CI deste SHA (hashes de manifesto, não hashes de binários):

| Plataforma | Job | Arquivos | Bytes | SHA-256 do manifesto |
|---|---:|---:|---:|---|
| Android | 152972586898 | 1 | 175451857 | 654f5be0ee43970300c4878c66c3d4b411329e702d55d3991c37aaf563ecc863 |
| Web | 152972586708 | 42 | 45520667 | d761a08c257a30a4f7f8fe3f17e3a395270678d3d2253f0e686cc798204f9222 |
| Windows | 152972586884 | 19 | 193103516 | 4a017f759919e3acd847fb3ffe27d2e6f2c8cc6b56b21d7f7d3bcee05d92193e |

### Registro único de execução física (54 casos, 0 comprovados)

Usar os cenários detalhados nas seções anteriores. Cada célula deve permanecer Pendente até coleta real. Executar H01–H08 como cenário familiar; H09–H10 e H11–H12 em fixtures independentes; H13–H18 conforme as fixtures separadas indicadas. Não misturar totais de cenários diferentes. Registrar resultado observado antes/depois de cada reabertura solicitada e uma evidência sanitizada por caso.

| Caso | Ação | Resultado esperado resumido | Android | Web | Windows |
|---|---|---|---|---|---|
| H01 | Abrir aplicativo identificado | Inicialização sem falha | Pendente | Pendente | Pendente |
| H02 | Criar evento/veículo local do cenário familiar | 2 dias; 3 assentos por dia | Pendente | Pendente | Pendente |
| H03 | Cadastrar grupo familiar | 5 pessoas únicas; 2 vínculos Colo | Pendente | Pendente | Pendente |
| H04 | Registrar recebimento do grupo | 74070 centavos; 6 destinações; saldo 0 | Pendente | Pendente | Pendente |
| H05 | Alocar grupo | 8 alocações; 3 assentos e 4 pessoas/dia | Pendente | Pendente | Pendente |
| H06 | Conferir consumidores | Financeiro, ocupação, check-in e lista coerentes | Pendente | Pendente | Pendente |
| H07 | Fechar/reabrir cenário familiar | Mesmas identidades, vínculos, valores e alocações | Pendente | Pendente | Pendente |
| H08 | Conferir operação local após reabertura | Modo local preservado | Pendente | Pendente | Pendente |
| H09 | Cenário independente, pagamento um centavo a menor | Dia 1 alocado; dia 2 sem alocação; saldo 1 após reabrir | Pendente | Pendente | Pendente |
| H10 | Completar um centavo e alocar | 24690; saldo 0; 2 registros; uma alocação por dia | Pendente | Pendente | Pendente |
| H11 | Realocar em cenário de dois veículos | Cancelamento sem mudança; origem histórica e destino ativo após confirmação | Pendente | Pendente | Pendente |
| H12 | Desistir no destino e reabrir | 2 históricos; 0 assentos; 12345 preservados; saldo 0 | Pendente | Pendente | Pendente |
| H13 | Presença/ausência em dois dias e reversão | 4 estados iniciais; só volta do dia 1 revertida; demais intactos após reabrir | Pendente | Pendente | Pendente |
| H14 | Desistir da alocação do segundo dia | Dia 1 ativo; dia 2 histórico; 0 assentos dia 2; finanças intactas | Pendente | Pendente | Pendente |
| H15 | Receber Pix e espécie em datas distintas | 24690; 2 transações; 1 passagem/beneficiário; filtro espécie 12345; registros intactos | Pendente | Pendente | Pendente |
| H16 | Rejeitar destinação de 12346 para recebimento 12345 | Original 12345, saldo pendente 12345, nenhuma transação nova após reabrir | Pendente | Pendente | Pendente |
| H17 | Consultar homônimos e quitar segunda passagem | 2 identidades; 1 pendência passa a 0; total 24690; original intacto após reabrir | Pendente | Pendente | Pendente |
| H18 | Consultar cadastros e recebimentos na mesma data | 2 passagens, 2 cadastros, 3 transações, 24690; data seguinte vazia após reabrir | Pendente | Pendente | Pendente |

### Registro da sessão por plataforma

Preencher uma ficha independente por dispositivo/execução: plataforma e versão do SO/navegador; data/hora; identificador fictício do operador/dispositivo; SHA comprovado do código; origem do artefato; hash calculado do APK ou manifesto dos arquivos locais; identificação da fixture; caso Hxx; resultado observado com valores/identidades sintéticas; referência de evidência sanitizada; estado (Pendente, Aprovado, Reprovado, Impedido); impedimento e ação subsequente, quando aplicável. Sem origem comprovada, marcar Impedido e não atribuir identidade com o CI. A ausência de falha sem evidência não constitui aprovação. Encerrar somente o caso efetivamente comprovado; callback e publicação permanecem fora deste ensaio local.
