# R6.12-F — plano de reprodução controlada (proposto; não executado)

Objetivo: distinguir a instabilidade recorrente do caminho histórico CAPTURE de uma regressão do aplicativo, sem mudar o contrato de aceitação. Referências: [auditoria 72e23ae](r612-auditoria-sergio-20261215.md) e [histórico](r6-capture-57014-investigation.md). A ausência de infraestrutura descartável equivalente permanece impedimento. Este plano não é autorização para acessar ambientes externos nem alterar controles de segurança.

## Entrada obrigatória

- Operador autorizado, ambiente descartável e isolado com dados inteiramente fictícios; confirmar disponibilidade dos recursos e versões exigidos pelo fluxo de teste existente antes de iniciar.
- Fixar o SHA de referência, versões do stack e do cliente, configuração original, inventário das 83 migrations e critérios históricos. Registrar CPU, memória, armazenamento e concorrência de outras tarefas; não assumir equivalência física entre runners.
- Usar somente o fluxo de testes versionado e autorizado, sem credenciais reais, sem conexões hospedadas e sem mudanças de autenticação, permissões, volumes ou limites. Se não houver condições equivalentes, classificar como impedimento e encerrar a tentativa.

## Sequência de observação

1. Conferir o inventário, preparar as fixtures sintéticas e registrar a configuração inicial e as condições de execução. Nenhum ajuste de consulta ou de parâmetros do benchmark nesta etapa.
2. Observar a abertura M82 e o aquecimento histórico pelo fluxo já existente, registrando a fase, duração, resultado, volume real e sinais de recursos disponíveis. Preservar o limite de oito segundos. Não substituir uma operação não alcançada por medição de componente.
3. Se o fluxo prosseguir, registrar as doze operações A/B/C/D, com seus identificadores, volume e tempos. Os diagnósticos existentes são complementares e não substituem a prova integral.
4. Se houver cancelamento, registrar a fase e o tempo, distinguir tentativas canceladas de operações não alcançadas, conservar os logs sanitizados e confirmar a limpeza prevista pelo fluxo original.
5. Comparar apenas observações de escopo equivalente, incluindo condição de execução e custo observado. Uma diferença de desempenho ou associação com recursos não demonstra causalidade. Não modificar o caminho de aceitação em razão de uma única observação.
6. Somente propor mudança após identificar evidência suficiente da causa e documentar a hipótese, o escopo e os critérios de validação. Qualquer proposta exige revisão independente e preservação dos controles e da baseline. Na ausência de causa, manter o código intacto.

## Registro de execução (preencher somente após execução)

| Campo | Registro |
|---|---|
| SHA, data, ambiente e versões | Pendente |
| Disponibilidade de recursos e atividade concorrente | Pendente |
| Inventário e configuração original conferidos | Pendente |
| M82 instalada: resultado, tempo, linhas e páginas | Pendente |
| Aquecimento histórico: resultado e tempo | Pendente |
| A/B/C/D: operações concluídas, canceladas, não alcançadas | Pendente |
| Evidências diagnósticas e limitações | Pendente |
| Limpeza e integridade final | Pendente |
| Conclusão causal e revisão | Pendente |

## Critérios de encerramento

A investigação só pode ser declarada resolvida com evidência da causa e validação da correção, não apenas um rerun verde. Homologação integral continua condicionada às 12 operações reais em até oito segundos, 25013 linhas/251 páginas, verificador offline 12/12 e todos os gates anteriores, incluindo J11, 14 paridades M83, M84 integrada/rollback, 1523 Flutter, 1075 pgTAP, 83 migrations e demais contratos. M84 não aplicada em São Paulo. Não disparar CI exclusivamente por documentação. Não iniciar R7/F5. A coleta deve respeitar as proteções e permissões existentes; impedimentos não autorizam caminhos alternativos.
