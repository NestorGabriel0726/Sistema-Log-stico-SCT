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


## Revisão independente e preparação do ensaio local — 15/12/2026

Candidato 4188e7b: seis testes reexecutados em cópias temporárias com blobs Git idênticos (script e1caa521a49e6b9e0c14c160c3ab54352af59b95; suíte original 22b5b42bfa09e87c4c5f2c34a8f4f2a290060122). Resultado 6/6. Quatro casos adicionais executados: binário de 1048832 bytes com arquivo vazio, mesmo build em duas pastas, JSON válido via CLI e erro CLI sem inventário. Resultado total 10/10; blob da suíte executada 5e4257f6cd70d0d8661690394671c671f16bea8a. Script de inventário inalterado.

O workflow Flutter atual compila, mas não contém etapa de upload dos artefatos desses builds. Não pressupor que os binários do CI estejam disponíveis para download. Inventariar builds locais já existentes apenas se a origem puder ser documentada; caso contrário, registrar origem desconhecida e não atribuir SHA por suposição. Não publicar aplicativos nem iniciar build redundante nesta sessão.

| Plataforma | Caminho local padrão a conferir | Prova posterior |
|---|---|---|
| Android | build/app/outputs/flutter-apk/app-debug.apk | Instalação e abertura no dispositivo autorizado |
| Web | build/web | Servir localmente e testar navegação |
| Windows | build/windows/x64/runner/Debug | Executar o aplicativo completo, com DLLs e dados |

Com o artefato já compilado e SHA de origem conhecido, executar a ferramenta de inventário; guardar o JSON fora do diretório de build. No ensaio local usar somente dados fictícios: criar evento de dois dias, veículo, passageiros adulto/menor/estudante/Colo, registrar valores em centavos, consultar ocupação e reiniciar o app para confirmar persistência. Registrar resultado real de cada ação, distinguindo simulação local de integração remota. O callback interativo exige ensaio separado no ambiente autorizado; não alterar configurações hospedadas. Nenhum artefato real, dispositivo ou execução Flutter validado nesta sessão.


## Ensaio funcional local com valores de referência

Revisão 3595f1a: suíte Python executada novamente em cópia temporária com os dois blobs Git exatos; 10/10, 3.379 s. Nenhum build real inventariado.

Novo candidato Flutter `test/unit/r612_local_rehearsal_roundtrip_test.dart`: exercício conjunto com LocalAppStore e SharedPreferences em memória, sem editar o JSON persistido manualmente, antes e depois de flushPersist/hydrate. Não executado nesta sessão por ausência de Flutter/Dart. Expectativa de 1523 testes no próximo CI, preservando os 1522 históricos. Os resultados esperados também servem de roteiro manual, não de prova executada em dispositivo.

Evento fictício: 10–11/07/2027, mínimo pagante 6 anos, tarifa 12345 centavos, veículo com três assentos. Data de registro/pagamento 01/07/2027. Adulto responsável viaja nos dois dias; menor só no primeiro e estudante só no segundo; os dois Colos viajam ambos os dias (nascimento 11/07/2021 e 10/07/2021 respectivamente). Seis destinações de 12345 centavos totalizam 74070, com zero pendente/excedente. Por dia: quatro pessoas, três assentos ocupados, dois Colos, um Colo com assento. Cinco passageiros únicos no evento; oito participações passageiro-dia, seis pagantes. Conferir lista de passageiros e resumo de check-in antes/depois da recuperação da persistência. Teste automatizado usa armazenamento simulado; ensaio Android/Web/Windows real e callback continuam pendentes.


## Resultado do ensaio automatizado 697df8b — 15/12/2026

Flutter job 152790403799 aprovou o caso R612 local two-day family preserves finance and occupancy after hydrate e 1523 testes totais. Confirmados 74070 centavos, seis destinações, cinco passageiros, oito alocações, três assentos/quatro pessoas por dia, vínculos e paridade dos consumidores antes/depois de persistência simulada. Builds Web 152790404311, Android 152790404494 e Windows 152790404672 aprovados. Os dez testes Python preservados por hashes Git exatos, não reexecutados. Isso não comprova instalação, persistência física, callback ou origem dos artefatos locais. R6.11 e R6.12 não encerradas. Nenhuma publicação, alteração hospedada ou CI adicional.


## Candidato de coleta automática no CI — 15/12/2026

Revisão a84e00a: 20/20 resumos estatísticos conferidos, 60 tentativas, 51 concluídas e nove canceladas. Inventário histórico 83/83 nomes, tamanhos e blobs Git; arquivos Python originais permanecem com blobs exatos. Novo candidato adiciona duas etapas à execução existente do Flutter CI, somente em sct/r5-integrated: (1) executar os dez testes offline de inventário após a suíte Flutter; (2) após cada build bem-sucedido Android/Web/Windows, gerar inventário no diretório temporário do runner e emitir R612_ARTIFACT_INVENTORY com plataforma, SHA declarado, número de arquivos, bytes e SHA-256 do JSON canônico (inclui SHA de origem e metadados; não é hash do binário nem assinatura de procedência). Não há upload, publicação, alteração de ambiente hospedado ou mudança de configuração do aplicativo. Não assumir disponibilidade do manifesto completo após encerramento do runner. Não exibir nomes ou conteúdos dos arquivos no log.

Prova offline do corpo Bash da segunda etapa executada em Linux com script de inventário blob e1caa521a49e6b9e0c14c160c3ab54352af59b95 conferido: três caminhos de build fictícios produziram marcador e hash; diretório Web vazio rejeitado sem marcador. 4/4. Windows/Android runners reais e YAML completo ainda não executados neste candidato; Python nos runners deve ser confirmado no próximo CI. A suíte Python de dez casos não foi alterada nem repetida nesta rodada. O candidato permanece não integrado. Nenhum rerun de CAPTURE; nenhuma nova medição do banco.


## R6.12-G homologada no escopo CI (72e23ae)

Todos os três builds e inventários passaram. Flutter 1523, suíte Python 10/10 no CI. Manifestos:

| Plataforma | Job | Arquivos | Bytes | SHA-256 do manifesto |
|---|---:|---:|---:|---|
| Android | 152807128415 | 1 | 175451857 | `7d31f391b26c2430b02207a35fab42bfc8d51d16c7393bbf52b7f4d0ca9b7f97` |
| Web | 152807128457 | 42 | 45520667 | `ec81f361bc62660e2be8d79abe51e4627f4d4bbda232331ec57fd5b038ebe8e5` |
| Windows | 152807128631 | 19 | 193103516 | `75565ca5f772a45b0b3d56567d7506a739ad2bee430df01397ba85b9e3d11ae8` |

Ver [auditoria](r612-auditoria-sergio-20261215.md) e [ficha de ensaio físico](r612-app-physical-rehearsal.md). Não houve recuperação dos binários/manifestos completos nem instalação física nesta sessão. R6.12-H e callback permanecem pendentes.
