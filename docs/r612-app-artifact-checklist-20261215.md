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


## Evidências do lote de2d3ec e inventário offline

Flutter job 152776259909: quatro novos casos financeiros e 1522 testes totais aprovados; 191 apontamentos preservados. Builds Android 152776260237, Web 152776260569 e Windows 152776260464 aprovados. Isso não fecha o CI integral (Realtime reprovado). Nenhum artefato real foi inventariado nesta sessão.

Candidato `tool/r6/r612_artifact_inventory.py`: lê um APK ou diretório de build Web/Windows e emite JSON com caminhos relativos, tamanhos e SHA-256 de arquivos em ordem determinística. O SHA de origem é declarado pelo operador e não prova procedência ou assinatura do build. Executar somente sobre artefatos locais concluídos, sem alterações concorrentes, e salvar a saída fora do diretório inventariado. Não inclui conteúdo de arquivos; não publicar o inventário se os nomes revelarem dados sensíveis. Sem rede ou alteração de artefatos.

Uso: `python tool/r6/r612_artifact_inventory.py <android|web|windows> <artefato-local> <SHA-completo>`; testes: `python tool/r6/r612_artifact_inventory_test.py`. Seis testes em arquivos fictícios executados localmente: hash APK, ordem Web, mudança de bytes Windows, diretório vazio, tipo inválido, SHA curto. Não valida formato interno do APK, executável, inicialização ou callback. A confirmação de identidade dos blobs testados será registrada na revisão do candidato.
