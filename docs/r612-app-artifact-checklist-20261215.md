# R6.11/R6.12 — roteiro de conferência de artefatos (15/12/2026)

Baseline CI: `387f704c1a39bc6b40fe72370ce2b4790365989f`. Android, Web e Windows compilados. Não publicar Beta; nenhum dado real, nenhuma alteração hospedada.

| Evidência | Android | Web | Windows |
|---|---|---|---|
| Compilação CI no baseline | Aprovada | Aprovada | Aprovada |
| SHA do artefato local e origem do build | Pendente | Pendente | Pendente |
| Inicialização local com dados fictícios | Pendente | Pendente | Pendente |
| Retorno interativo ao aplicativo | Pendente | Pendente | Pendente |
| Validação do modo de operação e persistência | Pendente | Pendente | Pendente |

A aprovação de build não demonstra instalação, retorno interativo, conectividade ou persistência. Registrar plataforma, versão, SHA do código, hash do artefato e resultado real de cada prova. Não registrar chaves, credenciais ou dados pessoais. Não confundir autenticação remota com persistência remota; padrão local preservado. Provas hospedadas dependem de autorização específica, fora deste lote. Windows local depende da instalação autorizada do workload C++ do Visual Studio. macOS/iOS fora da distribuição prioritária.

## Testes de negócio adicionais (candidatos)

`test/unit/r612_financial_boundaries_test.dart`: quatro casos adicionais, sem modificar os 1518 testes históricos. Família com dias distintos e categorias adulto/menor/estudante/Colo, total de 98760 centavos; limites de um centavo na quitação; tarifa zero sem eliminar assento ou ocultar recebimento; destinação histórica não altera o total contratual. São testes locais de domínio/resumo, não integração remota nem auditoria de permissões. Expectativas conferidas por leitura do contrato; execução Flutter pendente, pois o ambiente atual não dispõe de Flutter/Dart. O workflow existente executa a suíte completa; expectativa 1522 testes, sujeita à confirmação do CI. Não alterar gates históricos para acomodar falhas.
