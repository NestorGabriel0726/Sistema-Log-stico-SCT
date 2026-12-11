# R5.2 — homologação e R5.3 — candidato

## Homologação R5.2

SHA funcional homologado: `1a1209f4227eb61fe503adeb909ff6b36a5940df` (sct/r5-integrated). 11/11 jobs e 6/6 workflows aprovados no mesmo SHA. Reutilização dos quatro jobs anteriormente conferidos; consulta exclusiva dos sete restantes. Evidências:

| Workflow | Job / execução | Resultado |
|---|---|---|
| Database #343 | [150316390057](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327694/job/150316390057) | 46 arquivos, 1075 pgTAP, P5 80/80, M78 rollback exato, allowlist 4 refs, paridade R5/Beta |
| Realtime #302 | [150316389880](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327807/job/150316389880) | 2 testes live, cinco marcadores J01/J02, R4/P6 e gates históricos |
| Flutter #417 | [150316389604](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327803/job/150316389604) | 1500 Flutter, Web 3+2, 191 infos |
| Flutter #417 | [150316389931](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327803/job/150316389931) | Web build |
| Flutter #417 | [150316389940](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327803/job/150316389940) | Android Debug |
| Flutter #417 | [150316390152](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327803/job/150316390152) | Windows Debug |
| Session #228 | [150316389272](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327760/job/150316389272) | Keystore -1, exit 0, F3 interop |
| Session #228 | [150316389864](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327760/job/150316389864) | contratos offline/kill switch/worker desabilitado |
| Session #228 | [150316389759](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327760/job/150316389759) | 103/103 |
| Firebase #224 | [150316390222](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327704/job/150316390222) | Debug/Release offline e manifesto |
| Secret #204 | [150316390246](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48879327774/job/150316390246) | 801 arquivos, 0 findings |

Marcadores reais: allowlist aceita quatro refs e rejeita as demais; R5 exact CI ref parity; J01 cadastro/convite/MEMBER/negação; J02 delegação/revogação JWT original/linha exata/recuperação; A-B-A/logout/relogin; falha injetada/zero delta Push; cleanup final. R4: 8437 linhas exatas; abertura 7295 ms (limite 8000), total 7943 ms, 86 páginas. Preservados os gates P1–P6, M78, 78 migrations, freeze 92123da, Beta 9a165e0, documento 1e3c185. Sem R6/F5, sem credenciais reais ou mudanças hospedadas. Aviso CI sobre actions legadas Node 20 e 191 infos não bloqueou o gate. Homologação refere-se ao CI descartável, não piloto.

## R5.3 — implementação candidata J03/J04

A nova parte Dart `tool/ci/r5_registration_journey.dart` é chamada na mesma jornada de usuários reais J01/J02, após a recuperação de sessão e antes do cleanup. Cria evento canônico real de dois dias, outro evento independente, delega equipe, cria dois veículos e paradas via repositório, grava quatro horários civis, comprova leituras por segunda sessão e nega dia/ambiente indevido. Cria passagem real sem recebimento com seis passageiros (adulto, menor, estudante, Colo abaixo, igual e acima do limite). A criança abaixo completa seis anos no segundo dia, mas referência de cobrança é o primeiro dia. Oracle aritmético independente: 6 diárias pagantes × 12345 = 74070 centavos, zero recebido; três vínculos de Colo, seis vínculos de passagem e dias exatos. Verifica rollback de cadastro inválido e remoção proibida do responsável, designação de pessoas no veículo sem criar grants, e atribuições reais separadas.

### Bloqueio objetivo do aceite J04: ocupação por idade

O contrato autorizado da R5.1 (`docs/r5-integrated-audit.md`, J04) exige abaixo do limite isento/não ocupa, igual/acima paga/ocupa. A baseline homologada implementa regra financeira por idade, mas a ocupação NÃO recebe idade ou evento:
- `lib/domain/models.dart`: `PassengerDomain.occupiesSeat(category) => category != PassengerCategory.colo`.
- `supabase/migrations/20261201120100_fase1_security_rls_views_rpcs.sql`: `public.passenger_occupies_seat(p_category)` retorna `p_category IS DISTINCT FROM 'COLO'`.
- `20261204020000_allocation_financial_gate.sql` e `20261204050000_operational_allocation_context_integrity.sql` consomem essa função para capacidade. Não é mero texto de UI.

Logo, um Colo que paga por idade continua não ocupando vaga nos dois lados. Não alterar a regra silenciosamente, nem reescrever migrations homologadas. O teste mede a regra efetiva com marcador R5_J04_SEAT_CONTRACT (status=blocked ou met), sem rotular a observação como PASS do J04 integral. O workflow exige que a observação tenha sido executada e emite aviso se bloqueada; os gates restantes continuam estritos. CI verde deste candidato não libera R5.3/R5.4 enquanto status=blocked. A correção para a regra aprovada exige autorização explícita para ampliar a cadeia de 78 migrations com migration versionada e revisar todos consumidores de capacidade/UI/testes; alternativamente, somente decisão expressa de alteração do contrato de negócio pode preservar a regra histórica. Nenhuma dessas decisões foi tomada pelo assistente.

R5.3 candidata, não homologada. Nenhuma alteração em lib/, migrations ou suítes históricas. Sem novo timeout, sem avanço R5.4, R6 ou F5. Nenhuma execução local do Flutter/Supabase; CI deve verificar compilação e comportamento do novo cenário.
