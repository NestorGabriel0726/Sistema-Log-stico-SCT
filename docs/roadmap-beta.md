# SCT — Roadmap oficial até o Beta Test

Status: aprovado pelo responsável pelo SCT em conversa, após revisão do planejamento original. Este registro não autoriza implantação, mudanças em ambientes hospedados, promoção de branches ou início da F5.

## Objetivo

Entregar um Beta Test funcional, seguro e multiusuário (R7), seguido de simulação com dados fictícios (R8), piloto real na congregação inicial (R9) e estabilização (R10). Referência do piloto: até cinco usuários incluindo o administrador, aproximadamente 100 passageiros; não é limite de capacidade do produto. Android e Web são prioridades propostas para distribuição inicial; Windows, macOS e iOS mantêm os gates de compilação e a distribuição depende dos dispositivos efetivamente usados.

## Missões

| Missão | Escopo | Situação no marco c7ad063 | Condição de encerramento |
|---|---|---|---|
| R0 | Consolidação da integração final | Encerrada | Homologação anterior preservada |
| R1 | Permissões e segurança | Encerrada | Homologação anterior preservada |
| R2 | Homologação Realtime | Encerrada | Homologação anterior preservada |
| R3 | Sistema de Notificações | F4 temporariamente suspensa, aberta; F5 não iniciada | Notificações internas e Push integradas e homologadas no escopo do beta; regressões aprovadas |
| R4 | Paginação, desempenho e escalabilidade | Em execução independente: R4.1 | Consultas e históricos auditados, volume de piloto e margem testados, consumo e gargalos documentados |
| R5 | Homologação integrada do sistema | Pendente | Fluxos operacionais, financeiros, permissões, notificações, sincronização e recuperação aprovados de ponta a ponta |
| R6 | Preparação do Supabase São Paulo | Pendente | Autorização expressa, revisão de migrations, backup/recuperação, configuração segura e testes remotos aprovados |
| R7 | Publicação da versão Beta Test | Pendente | Revisão homologada, distribuição controlada, instalação/atualização e instruções verificadas |
| R8 | Simulação completa do evento | Pendente | Simulação fictícia multiusuário de toda a operação, inclusive falhas de conexão, encerramento e conciliação |
| R9 | Evento piloto real | Pendente | Aceite operacional, registro de problemas e avaliação do piloto |
| R10 | Estabilização pós-piloto | Pendente | Correções prioritárias, segurança, desempenho, experiência e custos reavaliados |

A antiga R3 (paginação e desempenho) passa a ser R4. As antigas R4–R9 passam a ser R5–R10. A numeração interna R3.1–R3.7 e R3.6-A–F não muda. R3.1–R3.5, R3.6-A–E e F1–F3 preservam homologações anteriores; F4 permanece aberta; F5 não iniciada. Os marcos posteriores de provisionamento, dispositivo físico e homologação final ficam sujeitos aos gates e autorizações previamente definidos. Não confundir R5 do roadmap com R3.6-F5.

## Escopo e segurança

- Preservar regras de negócio, matriz de permissões, isolamento entre ambientes e contas, integridade financeira, operação local e reconciliação.
- Não ampliar funcionalidades além das necessidades do beta ou de deficiências comprovadas. Registrar motivo, requisito e critério de encerramento de cada mudança.
- Toda mudança de código exige testes de regressão e todos os gates obrigatórios verdes no mesmo SHA. Não contar teste simulado como evidência de operação real.
- Não promover branches, aplicar migrations hospedadas, configurar credenciais reais, contactar fontes oficiais para diagnóstico real ou enviar notificações reais durante a F4 sob as restrições vigentes.
- Não iniciar F5 sem homologação e autorização conforme as restrições anteriores.
- Comercialização, assinaturas e expansão ficam para depois do piloto e estabilização.

## Marco auditado da F4

Commit c7ad06308156b69b4f6c4e73ae0d4bb60162408b, branch sct/r36f4-preflight: seis workflows e treze jobs aprovados; 68 migrations; 1158 pgTAP da suíte principal; 1423 testes Flutter; 103 contratos offline; 25 casos integrados; cinco builds; 185 apontamentos estáticos não bloqueantes. Zero destinos reais observados nos testes. Nenhuma dessas evidências representa autorização de produção.

## Critérios de encerramento da F4 (controle de escopo)

| Frente | Evidência atual | Pendência objetiva |
|---|---|---|
| Identidade e chave Android | Instrumentação de emulador, interoperabilidade F3 e contratos criptográficos | Hardware físico e RootOfTrust real não demonstrados |
| Reserva, sessão e isolamento | PostgreSQL descartável, 69 migrations versionadas, ACL, sessão real local, fencing e quota/retencao homologadas em 2fc858d | Identidade definitiva de serviço ainda não provisionada; parâmetros de retenção e volume ainda devem ser revistos antes de produção |
| Transporte PostgreSQL e custódia | TLS verify-full e descritor descartável, 25 casos integrados | Revisão do contrato definitivo e três casos de ciclo de vida descartáveis em validação; driver/endpoint e custódia reais não provisionados |
| CRL/JWKS | 103 contratos offline e 18 casos Deno v2.5.6 aprovados em 74eb283 | Compatibilidade com respostas oficiais reais permanece bloqueada pela restrição |
| Operação e segurança | Kill switch, worker real desabilitado, auditoria SQL e secret scan | Revisão final independente e matriz de evidências; nenhuma ativação ou envio |
| Encerramento | Baseline c7ad063 aprovada | Todos os requisitos F4 comprovados ou impedimentos registrados; não declarar F4 integralmente homologada enquanto houver requisito obrigatório sem evidência. Qualquer transferência de requisito para F5/F6 exige decisão expressa, não é uma flexibilização automática. |

A próxima validação reutiliza os 18 testes existentes de fontes oficiais no Deno fixado pelo CI, sem rede ou permissões adicionais. Não é novo conjunto funcional, não altera os 103 contratos Node nem os 25 testes de integração. Não equivale a testar o Edge Runtime hospedado.

## Critério de aceite do beta

Operação completa de transporte, finanças e listas; multiusuário e permissões; sincronização resiliente; notificações homologadas no escopo acordado; privacidade e segurança; desempenho medido; distribuição acessível à equipe. Dados reais somente em ambiente autorizado, depois da simulação. Não há estimativa percentual de esforço baseada na contagem de missões.

### Atualização do marco F4 — 74eb283

Os seis workflows e 13 jobs foram aprovados no mesmo SHA, inclusive os 18 casos Deno. Baseline local: 68 migrations, 1158 pgTAP principais, 1423 Flutter, 103 protótipos, 25 integrados, cinco builds e 7/7 critérios SQL. A revisão dos limites e retenção está registrada em [r36f4-reservation-retention.md](r36f4-reservation-retention.md). Quatro regressões adicionais da persistência aguardam CI; não representam implementação de quota histórica ou política de descarte. Nenhuma missão posterior iniciada.

### Atualização do marco F4 — 592ed00

Seis workflows e 13 jobs homologados; 68 migrations, 103 protótipos, 18 Deno, 25 integrados e 11 persistência. Candidato descartável de quota histórica e compactação segura com oito casos adicionais aguardando aprovação; parâmetros experimentais e limitações em docs/r36f4-reservation-retention.md. Roadmap e restrições inalterados.

### Atualização F4 — 7c52f63

Reexecução Database Validation 176: todos os oito casos de quota/retencao aprovados, 68 migrations, 1158 pgTAP principais, 18 Deno, 25 integrados, 11 persistência, 7/7 auditoria. 12/13 jobs aprovados, 103 protótipos, 1423 Flutter; macOS em fila. O responsável autorizou prosseguir com a próxima intervenção local apesar dessa pendência de plataforma, sem declarar aprovação integral nem retirar qualquer build do CI. Geração e reset descartável da futura 69ª migration em validação; arquivo ainda não versionado. R0–R10, gates de segurança e restrições preservados; F5 não iniciada.

### Consolidação versionada — 1441691

Database Validation 177 e demais cinco workflows, 13/13 jobs aprovados, incluindo macOS/iOS. Reset descartável com 69 migrations, 1158 pgTAP, 11 persistência e 8 retenção; 103 protótipos, 18 Deno, 25 integrados e 1423 Flutter preservados. Arquivo gerado pelo CLI: supabase/migrations/20261208171713_r36f4_enrollment_retention.sql; SHA-256 f55717b5f894feba34b759b75ccc999958f326f6062baf8f9c87d4667caf3ece. Conteúdo reconstruído pelo algoritmo exato do CI e hash conferido antes do commit. Gate verifica hash, registro da migration e oito testes sem reaplicação manual. Suíte integral do novo SHA pendente; sem alteração hospedada, credenciais, envios, F5 ou ampliação do escopo.

### Homologação local — 2fc858d

Commit 2fc858de7a75308de85943fa1657ccdb3bdb766c homologado: Database Validation 178 (48136164655), Flutter CI 248 (48136164630), Realtime 136 (48136164618), Firebase SDK Probe 59 (48136164723), Session Gate 59 (48136164930) e Secret Scan 35 (48136164647); 6/6 workflows, 13/13 jobs, 69/69 migrations, 1158 pgTAP principais, 1423 Flutter, 103 protótipos, 18 Deno, 25 integrados, 11 persistência, 8 retenção, 5 builds, 7/7 critérios SQL, 698 arquivos e zero detecções de credenciais de alta confiança. 185 apontamentos estáticos informativos não bloqueantes. Homologação local, não autorização de produção.

Quota e retenção versionadas aprovadas. Revisão de conexão e custódia em [r36f4-connection-custody-review.md](r36f4-connection-custody-review.md), com três regressões de ciclo de vida ainda pendentes. R0–R10 inalterado, F4 aberta e F5 não iniciada.

### Homologação local — 99f8858

Commit 99f88583ebaac53a5e813964520668e04a70f969 homologado localmente: Database 179 (48167688942), Flutter 249 (48167688870), Realtime 137 (48167688858), Firebase 60 (48167689023), Session Gate 60 (48167688774), Secret Scan 36 (48167688804); 6/6 workflows, 13/13 jobs, 69 migrations, 1158 pgTAP principais, 1423 Flutter, 103 protótipos, 18 Deno, 28 integrados (25 preservados + 3 ciclo de vida), 11 persistência, 8 retenção, 5 builds, 7/7 critérios SQL e 699 arquivos/0 detecções de alta confiança. Logs TAP: casos 24–26 de rotação, expiração, revogação e NOLOGIN aprovados; nenhuma falha, skip ou cancelamento. Firebase debug/release, contratos FID, manifesto sem permissão de rede/inicialização automática e checkout intacto aprovados. Nenhuma autorização de produção.

Revisão documentada do transporte definitivo: Postgres.js 3.4.10 como candidato descartável, sem instalação nesta etapa; resolução do lockfile fixado no CI em validação. Todas as 69 migrations e testes acumulados preservados. Driver/runtime, endpoint e custódia reais não homologados; F4 aberta, F5 não iniciada.

### Revisão de driver — 30712ac

Commit 30712acb3d5ccede4a20b998782e623a76ba00d9: Database 181, Realtime 139, Session Gate 62, Firebase 62 e Secret Scan 38 aprovados; sete jobs confirmados no SHA, 69 migrations, 1158 pgTAP principais, 103 protótipos, 18 Deno, 28 integrados, 11 persistência, 8 retenção, 7/7 auditoria SQL, 700 arquivos e zero detecções de alta confiança. Flutter CI não localizado no SHA apesar do trigger push da branch; seis jobs não confirmados, causa não demonstrada. Baseline integral permanece 99f8858. Critérios de segurança disponíveis aprovados; avanço exclusivamente da prova descartável independente do Flutter, sem homologação fictícia.

Lockfile verificado e consolidado; nove casos adicionais do driver candidato no Deno 2.5.6 pendentes de CI, separados dos 28 integrados existentes. Nenhuma alteração Flutter ou migration, nenhuma promoção, F4 aberta, F5 não iniciada.

### Correção do gate descartável de driver — 0a4395c

Database Validation 182 (147864344063) em 0a4395c: 69 migrations aplicadas, 1158 pgTAP principais, 18 Deno, 28 integrados, 11 persistência, 8 retenção, 7/7 auditoria SQL aprovados; lockfile/arquivo e gitHead conferidos, npm ci instalou exatamente um pacote, Deno 2.5.6 confirmado. Falha FIXTURE_COMMAND_FAILED antes de qualquer marcador dos nove casos; mensagem genérica não identifica comando nem SQLSTATE. Session Gate 63, Realtime 140, Firebase 63, Secret Scan 39 aprovados; 103 protótipos, 703 arquivos/0 detecções de alta confiança; Flutter CI 252: 1423 testes, 185 apontamentos informativos e Android/Web/Windows/iOS aprovados; macOS cancelado sem logs (BlobNotFound), causa não comprovada. 11/13 jobs aprovados; baseline integral permanece 99f8858.

Corrigido contexto de execução do Supabase CLI no harness (checkout verificado em vez de diretório temporário npm), com diagnósticos sanitizados e marcadores de preparação. Prova de nove casos ainda não executada com sucesso; nenhum critério flexibilizado, nenhuma alteração de runtime/SQL/Flutter, F4 aberta, F5 não iniciada.

### Prova descartável do driver — 9bdddc7

Commit 9bdddc7112d8faba0ac4740f5594fdfffab041db: Database 183 (147875679332), Realtime 141, Firebase 64, Session Gate 64, Secret Scan 40 aprovados. 69 migrations, 1158 pgTAP principais, 103 protótipos, 18 Deno anteriores, 28 integrados, 11 persistência, 8 retenção, 7/7 auditoria, nove casos Postgres.js 3.4.10/Deno 2.5.6 e dois marcadores de preparação aprovados. 1423 Flutter, 185 apontamentos informativos, Web/Windows/macOS/iOS aprovados, 703 arquivos/zero detecções de alta confiança. Flutter CI 253 Android falhou por HTTP 429 Maven Central; reexecução exclusiva 147875679590 aceita após run encerrado, sem duplicidade, pendente na consulta. Baseline integral 99f8858 até confirmação dos 13 jobs. Prova de transporte local 9/9 homologada; não homologação de produção.

Integração candidata à composição privada de diagnóstico: quatro casos adicionais e verificação persistida em CI pendente; prova positiva de atestação completa e critérios definitivos ainda pendentes. Nenhuma migration ou código Flutter alterado. R0–R10 preservado, F4 aberta, F5 não iniciada.

### Correção da composição candidata — 8435b40

Database Validation 184 (147885733126) no commit 8435b40: 69 migrations, 1158 pgTAP, 18 Deno, 28 integrados, 11 persistência, 8 retenção, 7/7 auditoria, hashes e instalação do driver aprovados. Driver casos 1–6 emitidos; casos 7–9 não alcançados, integração interrompida no caso 2 OTHER, caso 1 executado internamente sem emissão pelo harness devido à falha do conjunto; nenhuma aprovação dos quatro casos ou verificação persistida. 103 protótipos, session-gate, 1423 Flutter, builds Web/macOS/Windows e Secret Scan 705/0 aprovados. Android Keystore e Firebase em reexecução por HTTP 429, Android do 9bdddc7 em reexecução; demais jobs pendentes na consulta.

Incompatibilidade X.509 documentada no Deno 2.5.6. Corrigida apenas a fixture de integração com composição Node intacta e transporte Deno isolado por processo com IPC limitado; CI ainda pendente. Sem flexibilizar verificador, sem alterar versão, migrations, Flutter ou ambientes hospedados. F4 aberta, F5 não iniciada.

### Homologação da integração Node.js/Deno — 46ea730

Baseline integral 46ea7301b1e35b745f6a3ef9a492753eb12ffa0b: Database 185, Flutter 255, Realtime 143, Firebase 66, Session Gate 66 e Secret Scan 42, seis workflows/13 jobs aprovados. 69 migrations, 1158 pgTAP principais, 18 Deno, 28 integrados, 11 persistência, 8 retenção, 7/7 auditoria SQL, 103 protótipos, 1423 Flutter (185 apontamentos não bloqueantes), 5 builds, 707 arquivos/zero detecções de alta confiança. 9/9 casos Postgres.js 3.4.10/Deno 2.5.6, 4/4 integração Node/Deno, persistência da rejeição, invalidação da fonte e ausência de backends residuais aprovadas. Firebase 147890032591: dois testes, debug/release 39.7MB, manifesto inerte, checkout intacto. Keystore 147889857725: instrumentação -1, chave não exportável, F3 interop; não hardware físico. Hashes e ausência de atestação npm preservados.

Nova prova exclusivamente descartável: CA X.509 sintética independente da CA TLS, chave de folha gerada após reserva, extensão ASN.1 Android e assinatura ES256 do transcript, composição Node original e driver Deno fixado; DIAGNOSTIC_VERIFIED sem autorização operacional, anti-replay, owner confere escopo, revisões e hashes de fontes persistidos (publicador confere hash dos bytes simulados). Três verificações de cancelamento: pre-abort, lock timeout real 55P03, cancelamento explícito após observar backend bloqueado por lock real antes de liberar lock; ausência de alteração e de conexões residuais, recuperação e anti-replay. AbortSignal opcional apenas na ponte privada de CI; SIGKILL do subprocesso e espera pelo close, sem retry automático. Cancelamento testado antes da escrita, não garante reversão de commit ambíguo. Sem endpoint/listener, rede Deno apenas loopback, Node confiável fixture não sandbox de rede, credenciais temporárias por stdin e owner somente harness. Cinco novos marcadores obrigatórios; 28/9/4 casos anteriores preservados. Execução pendente do CI; não homologar nova prova antecipadamente. F4 aberta, F5 não iniciada.

### Correção do cancelamento Node/Deno — 6592985

Database Validation 186 (147897956529), commit 6592985: 69/69 migrations, 47 arquivos/1158 pgTAP, 18 Deno, suites 5/26/11/8/28/8 integralmente aprovadas, auditoria 7/7, casos driver 1–6, integração 4/4, persistência rejeição/invalidação, prova positiva assinada/anti-replay, persistência de escopo e fences, pre-abort e timeout real com encerramento aprovados. Último caso interrompido em transport-bridge.mjs:32 por TypeError signal?.removeEventListener is not a function após SIGKILL: callback close(code,signal) ocultava o AbortSignal de query. Casos driver 7–9 e assertiva final zero destinos não alcançados nessa execução; não homologar ausência de gravação/conexão residual no último caso. Flutter 1423, 185 apontamentos, Web/Windows/macOS/iOS, Realtime, session-gate, 103 protótipos e Secret Scan 708/0 aprovados; Android, Keystore e Firebase em andamento na consulta.

Correção limitada à ponte privada CI: nomes distintos abortSignal e exitSignal, remoção do ouvinte do objeto correto, preservação da primeira causa em evento error. Adicionadas assertivas de zero listeners de abort após pre-abort, conclusão normal com sinal ativo (abort posterior não afeta processo) e cancelamento real. Mantidos SIGKILL, espera por close, prazo, isolamento, lock real, ausência de mutação, verificação de backends e recuperação, cinco marcadores obrigatórios, 69 migrations/28/9/4 casos, verificador e dependências intactos. CI pendente; baseline integral 46ea730. Endpoint/custódia definitivos ainda não iniciados, F4 aberta, F5 não iniciada.

### Baseline 12f8c90 e fronteira de endpoint/custódia

Baseline integral 12f8c90dbb302b030a54f05e8324fbb16234b02b: Database 187 (48186065115/147901303758), Flutter 257, Realtime 145, Firebase 68, Session Gate 68, Secret Scan 44, 6 workflows/13 jobs aprovados. 69 migrations, 1158 pgTAP/47 arquivos, 18 Deno, suites 5/26/11/8/28/8 sem falhas, auditoria 7/7, 103 protótipos, 1423 Flutter/185 apontamentos informativos, cinco builds, 708 arquivos/0 detecções de alta confiança. 9/9 driver, 4/4 integração, 5/5 marcadores positivos e de cancelamento, listeners removidos, ausência de mutação indevida e backends residuais, zero destinos reais. Android 147901303798, Keystore 147901303461 instrumentação -1, F3 e mesma chave; Firebase 147901448413 dois testes, debug/release 39.7MB, manifesto inerte e checkout intacto. Homologação local, não produção.

Candidato: conexão direta TLS em backend persistente isolado, sem fallback automático; direct depende de IPv6/add-on IPv4, pooler sessão requer prova própria, transacional não adotado sem comprovar invariantes. Exigir equivalente verify-full, não apenas require. Documentação consultada: https://supabase.com/changelog.md, https://supabase.com/docs/guides/database/connecting-to-postgres, https://supabase.com/docs/guides/platform/ssl-enforcement, https://supabase.com/docs/guides/functions/secrets. Não assumir Edge Runtime devido à incompatibilidade X.509 no Deno fixado. Novo perfil imutável direct-tls-ci-v1 (127.0.0.1:54322, sct-db.test, postgres); IPC fechado e credencial exclusiva por papel; subprocesso único executor, três marcadores adicionais obrigatórios: envelope exclusivo, rejeição de esquema/endpoint/SQL cruzado, credencial trocada negada pelo PostgreSQL e recuperação. Node orquestrador ainda mantém ambos segredos temporários; sem prova contra mesmo UID/privilegiado ou eliminação de memória. Provedor, endpoint autorizado, CA, rede, limites, identidades e secret manager definitivo (ACL por workload, expiração/rotação/revogação auditáveis) exigem autorização/evidências futuras. 69 migrations, 28/9/4/5 casos, verificador, TLS, prazos e cancelamento preservados. CI pendente, F4 aberta; sem configuração real, acesso externo CRL/JWKS, envios, ambientes hospedados ou F5.

### Baseline 52f5b68 e ciclo de vida integrado das credenciais

Baseline integral 52f5b6866def8b67bc81ca9d91e6e409a78ab3bd: Database 188 (48187961179/147907918575), Flutter 258, Realtime 146, Firebase 69, Session Gate 69, Secret Scan 45; seis workflows/13 jobs aprovados pelos jobs e logs. 69 migrations, 1158 pgTAP/47 arquivos, 18 Deno, suites 5/26/11/8/28/8 sem falha, 7/7 auditoria, 103 protótipos, 1423 Flutter/185 apontamentos, cinco builds, 709 arquivos/0 detecções de alta confiança. 9/9 driver, 4/4 integração, 5/5 atestação/cancelamento, 3/3 custódia por papel (envelope exclusivo, endpoint/esquema imutáveis, credenciais cruzadas negadas pelo PostgreSQL). Android 147907917838, Keystore 147907918013 instrumentação -1/F3/mesma chave, Firebase 147907917961 2 testes, debug/release 39.7MB, manifestos inertes, macOS 147907918264 e iOS 147907918312 ambos compilados. Homologação local, não produção.

Próxima prova objetiva: ciclo de vida no adaptador integrado Node/Deno, não apenas probe separado. Quatro novos marcadores obrigatórios: snapshot de credencial antiga não muda por mutação do objeto de configuração, rotação recusa reserva antiga e exige nova composição explícita; expiração real da senha do publicador recusa nova conexão sem alterar revisão e sem afetar verificador; revogação de membership e NOLOGIN do verificador impedem reservas e preservam independência do publicador. Owner descartável verifica zero registros das reservas recusadas, avanço de revisão exatamente unitário na operação permitida, zero backends residuais e assertiva final zero destinos reais. Sem retry/renovação automática, sem mudar bridge, driver, TLS, versões, contratos ou 69 migrations; os 28/9/4/5/3 critérios anteriores permanecem obrigatórios. Execução pendente de CI. Provedor real, perfil de endpoint autorizado/rota IPv6 ou IPv4/CA, ACL de workloads, rotação real, compatibilidade de fontes externas, hardware físico e revisão final continuam não demonstrados sob as restrições; não afirmar custódia definitiva. F4 aberta; sem credenciais reais, ambientes hospedados, requisições externas CRL/JWKS, envios ou F5.

### Baseline b23f6d5 e fechamento da lacuna TLS integrada

Baseline integral b23f6d5ce1686a0c8fb2d599f7a4152f1a1966af: Database 189 (48189575919/147913566059), Flutter 259, Realtime 147, Firebase 70 (48189575883/147913566023), Session Gate 70, Secret Scan 46; seis workflows/13 jobs aprovados. 69 migrations, 1158 pgTAP/47 arquivos, 18 Deno, suites 5/26/11/8/28/8 sem falha, auditoria 7/7, 103 protótipos, 1423 Flutter/185 apontamentos, cinco builds, 709 arquivos/0 detecções de alta confiança. 9/9 driver, 4/4 integração, 5/5 atestação/cancelamento, 3/3 custódia por papel, 4/4 ciclo de vida integrado. Android 147913566218, Keystore 147913565352 instrumentação -1/F3/mesma chave, Firebase dois testes, análise limpa, debug/release 39.7MB, manifestos inertes, checkout intacto. Ausência de mutação indevida, backends residuais e destinos reais. Homologação local, não produção.

Última lacuna concreta de TLS na ponte integrada: probe independente já cobre CA e hostname incorretos; agora a composição real recebe CA descartável incorreta, recusa ambos os papéis, verifica zero reserva e revisão de fonte inalterada, zero backends residuais e recuperação explícita com CA correta e incremento unitário da revisão. Erro sanitizado DATABASE/TLS não permite identificar o alerta TLS exato; atribuição causal apoiada pelo controle positivo e pela troca exclusiva da CA. Nenhuma alteração em adapter, bridge, certificados, verificador, migrations ou dependências. Dois marcadores adicionais obrigatórios; 28/9/4/5/3/4 preservados. CI pendente.

Decisão de endpoint/custódia e condições de aceite externo detalhadas em docs/r36f4-connection-custody-review.md. R0–R10 intacto, F4 aberta, F5 não iniciada. Sem autorização para credenciais reais ou ambientes hospedados; não declarar prova definitiva.

### Homologação integral local de 7d8719d — 08/12/2026 (BRT)

Baseline homologada exclusivamente em CI descartável: `7d8719db6d4c7366fc38f82edcd73361441c21aa`. Seis workflows e 13 jobs concluídos com success, sem reprovações ou jobs pendentes. Evidências do SHA testado:

| Workflow | Run | Jobs aprovados |
|---|---:|---|
| Database Validation 190 | [48191403511](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48191403511) | 147919868828 |
| Flutter CI 260 | [48191403471](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48191403471) | 147919867899, 147919868406, 147919868414, 147919868479, 147919868480, 147919868496 |
| Realtime Transport 148 | [48191403353](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48191403353) | 147919868368 |
| Firebase SDK Probe 71 | [48191403437](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48191403437) | 147919868316 |
| Session Gate Preflight 71 | [48191403328](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48191403328) | 147919867754, 147919868157, 147919868300 |
| Secret Scan 47 | [48191403280](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48191403280) | 147919867690 |

Quantitativos preservados nos logs: 69/69 migrations; 1158 pgTAP em 47 arquivos; 18 casos Deno de fontes; suites TAP 5/26/11/8/28/8 com zero falhas, cancelamentos e skips; 7/7 auditoria SQL; 103 protótipos; 1423 testes Flutter, 185 apontamentos estáticos não bloqueantes; cinco builds; 709 arquivos e zero detecções de credenciais de alta confiança, inclusive gate de histórico aprovado. Os conjuntos de testes sobrepostos não são somados como casos exclusivos. Driver 9/9, integração 4/4, atestação/cancelamento 5/5, custódia 3/3, ciclo de vida 4/4 e TLS integrado 2/2. Regressões Realtime R2/R3, isolamento, revogação, proteção financeira, anti-replay e zero destinos reais preservadas.

Marcadores TLS do Database 190 confirmados nos logs:
- `PASS: R3.6-F4 integrated bridge wrong CA denied for both roles without mutation`
- `PASS: R3.6-F4 integrated bridge explicit verified TLS recovery`
- `PASS: R3.6-F4 integrated TLS negative and recovery gates (2 markers; disposable only)`

CA incorreta recusada por ambos os papéis sem reserva, mudança de revisão ou backend residual; recuperação somente por composição explícita com CA correta e revisão +1. Não inferir alerta TLS exato do erro sanitizado. Não equivale a endpoint real.

Firebase 147919868316: lock preservado e delta fixado, export isolado, entrypoint inerte, análise sem apontamentos, dois testes aprovados, contratos compile-only register/onRegistered/unregister, builds debug/release (release 39.7 MB), manifestos com ID isolado, flags esperadas, sem permissão de rede ou initializer, checkout original inalterado (etapa success). Marcador final `PASS: R3.6-F2 mandatory offline SDK probe gates verified`.

Keystore 147919868157: Bash, APKs, boot do emulador e correspondência das assinaturas aprovados; `INSTRUMENTATION_CODE: -1`; `PASS: R3.6-F4 AndroidKeyStore non-exportable key, loss, revoke, no silent regeneration`; `PASS: R3.6-F4 Android signatures accepted by unchanged F3 verifier; replacement and retired scope denied`; `PASS: R3.6-F4 I14 native pending alias signed challenge and same-key possession (diagnostic only)`; `PASS: R3.6-F4 mandatory Android Keystore and F3 interop gates verified`. Não equivale a atestação em hardware físico.

#### Matriz consolidada de encerramento F4

| Frente | Evidência local homologada | Pendência objetiva e classificação |
|---|---|---|
| Reserva, sessão, isolamento | Migrations, ACL, Auth local, quotas, fencing, anti-replay, retenção | Revisão documental/dimensionamento experimental local possível; política definitiva de volume, privacidade e retenção depende do ambiente e aceite. Quota experimental 32 emissões/24h, oito ativas, TTL 5 min, compactação após 24h, até 100 linhas; tombstones preservados. |
| Endpoint e transporte | PostgreSQL descartável, Bind, TLS estrito, CA/hostname incorretos, recuperação, cancelamento | Externo: autorização do ambiente, hostname, porta, CA, rota IPv6/IPv4, orçamento de conexões e prova de conexão real. Pooler não aprovado por inferência. |
| Runtime e criptografia | Node para X.509, Deno 2.5.6/Postgres.js 3.4.10 candidato de transporte isolado | Externo: escolha de runtime suportado e prova de paridade X.509, isolamento, disponibilidade e recursos. Sem prova de proveniência criptográfica da publicação npm. |
| Identidades e custódia | Papéis separados, IPC fechado, rotação, expiração, revogação, NOLOGIN descartáveis | Externo: provedor autorizado, ACL por workload, entrega e ciclo de vida reais, auditoria; orquestrador CI mantém ambos segredos, não há prova de eliminação da memória ou isolamento de mesmo UID/privilegiado. Não inferir revogação instantânea de sessões já abertas. |
| Atestação Android | Emulador, contratos, verificador F3, posse da mesma chave | Externo: dispositivo físico, RootOfTrust real, cadeia e condições de aceite autorizadas. |
| CRL/JWKS | Contratos offline e fontes simuladas | Externo: compatibilidade com fontes oficiais reais sob autorização expressa; sem consultas externas nesta etapa. |
| Operação, segurança e revisão | Kill switch, worker real desabilitado, auditoria e secret scan | Revisão documental local consolidada neste registro; revisão independente e aceite final, limites reais, indisponibilidade e riscos residuais dependem de recursos/decisões externas. |

Referências complementares: [revisão de conexão e custódia](r36f4-connection-custody-review.md) e [reservas e retenção](r36f4-reservation-retention.md). Nenhuma nova lacuna local concreta de implementação demonstrada pelos critérios auditados que justifique repetir provas equivalentes. Revisões locais adicionais somente se houver requisito objetivo ainda não comprovado, sem ampliar escopo. O commit documental registra evidências do SHA acima, não constitui nova homologação de código nem autorização de produção. Não executar manualmente novos testes redundantes; qualquer CI automático subsequente permanece sujeito aos gates vigentes.

**Decisão:** homologação integral do SHA no escopo local; R3.6-F4 permanece aberta por requisitos externos obrigatórios. R0–R10 e as homologações anteriores preservados. Não iniciar F5, não transferir requisitos automaticamente, não promover branches, não configurar credenciais reais, não alterar ambientes hospedados, não consultar CRL/JWKS reais e não realizar envios reais.

### Arquitetura candidata F4 aprovada — preparação local

Responsável aprovou Supabase + Node.js 24 LTS + Cloud Run + Secret Manager, condicionados à homologação. Região preferencial São Paulo, conexão direta TLS estrita, identidades e segredos por workload, dimensionamento inicial experimental; detalhes e critérios em [revisão de conexão e custódia](r36f4-connection-custody-review.md). Separação local das fábricas da ponte descartável por papel, reutilizando o gate de custódia e as suítes anteriores; nenhum listener ou serviço hospedado. Prova de transporte nativo Node ainda pendente: anúncio de atualização de segurança em 09/12/2026 impede selecionar 24.23.0 como definitivo; ambiente de edição Node 22.16.0 sem PostgreSQL/Deno/Docker. CI e paridade não homologados antecipadamente. Baseline homologada permanece 7d8719d; R0–R10 intacto, F4 aberta, F5 não iniciada. Sem credenciais reais, provisionamento, consultas reais CRL/JWKS, envio ou mudança hospedada.

### Homologação integral local de 339d7c7 — 08/12/2026 (BRT)

Baseline homologada exclusivamente no ambiente descartável: `339d7c77388fada967a21de7c41ab2da567f9319`. Seis workflows e 13 jobs lógicos concluídos com success, sem falhas ou pendências na tentativa final. IDs finais (incluindo jobs reapresentados na tentativa 2 do Flutter):

| Workflow | Run | Jobs aprovados |
|---|---:|---|
| Database Validation 191 | [48194794727](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48194794727) | 147931629092 |
| Flutter CI 262 | [48194794782](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48194794782) | 147933865758, 147933867572, 147933868372, 147933868845, 147933933465, 147933948070 |
| Realtime Transport 149 | [48194794745](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48194794745) | 147931629018 |
| Firebase SDK Probe 72 | [48194794711](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48194794711) | 147933878895 |
| Session Gate 73 | [48194794714](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48194794714) | 147931628707, 147931629078, 147931629133 |
| Secret Scan 49 | [48194794783](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48194794783) | 147931628668 |

Quantitativos verificados nos logs do SHA: 69 migrations, 1158 pgTAP/47 arquivos, 18 Deno, suites TAP 5/26/11/8/28/8 sem falhas, cancelamentos e skips, auditoria SQL 7/7, 103 protótipos, 1423 testes Flutter e 185 apontamentos estáticos não bloqueantes (logs da primeira tentativa de análise, job 147931628758), cinco builds aprovados na tentativa final, 709 arquivos/zero detecções de alta confiança e histórico limpo. Driver 9/9, integração 4/4, atestação/cancelamento 5/5, custódia 3/3, ciclo de vida 4/4 e TLS integrado 2/2. Regressoes financeiras, operacionais, anti-replay, isolamento e zero destinos reais preservadas. Suites sobrepostas não representam soma de casos exclusivos.

Separação lógica: as assertivas de API exclusiva e imutável e recusa de propriedade adicional de credencial das duas fábricas executam antes de `PASS: R3.6-F4 single-role credential envelope`. Confirmados ainda `PASS: R3.6-F4 immutable endpoint and closed IPC schema` e `PASS: R3.6-F4 swapped credential denied by PostgreSQL and recovery`, além dos gates TLS, ciclo de vida e cancelamento. Não equivale a isolamento físico de workloads ou custódia definitiva.

Realtime: 10 tabelas, 51 bindings CDC autorizados e zero registros anônimos; private-only em catálogo/cache; R2.1–R2.7 e R3.2–R3.6-E preservadas. Keystore: assinaturas dos APKs correspondentes, instrumentação -1, chave não exportável, perda/revogação sem regeneração silenciosa, F3 inalterado e posse da mesma chave I14; marcador final obrigatório aprovado. Emulador não equivale a hardware físico.

Flutter Android 147931629029 e Firebase 147931629041 falharam inicialmente por HTTP 429 do Maven Central na resolução de kotlin-gradle-plugins-bom 2.2.20. Reexecução exclusiva dos jobs falhos (147933865758 e 147933878895) aprovada, sem alteração de dependências/cache/segurança; não apagar a ocorrência histórica. Firebase final: lock preservado, delta CI 187, exportação isolada, entrypoint inerte, análise sem apontamentos, dois testes, contratos FID compile-only, APKs debug/release (39.7 MB), ID/flags e ausência de permissão de rede e initializer, checkout normal intacto. Marcador `PASS: R3.6-F2 mandatory offline SDK probe gates verified` às 00:33:39Z de 09/12/2026 (21:33:39 BRT de 08/12).

Node.js 24 LTS: anúncio oficial https://nodejs.org/en/blog/vulnerability/december-2026-security-releases atualizado em 02/12, prevê correção de severidade alta em 09/12 ou pouco depois; catálogo https://nodejs.org/en/about/previous-releases ainda indica 30/11 como última atualização da linha 24 e https://nodejs.org/en/blog/release/v24.23.0 identifica a versão 24.23.0. Sem confirmação da versão corrigida na consulta; não fixar versão anterior como definitiva nem iniciar prova nativa até disponibilidade, verificação de integridade e isolamento efetivo de rede. Arquitetura candidata aprovada, não produção. Endpoint autorizado, identidades/custódia reais, fontes oficiais, hardware físico e revisão independente continuam bloqueados.

**Decisão:** homologação integral local do SHA acima, substituindo a baseline 7d8719d neste escopo. O registro exclusivamente documental não constitui homologação do novo SHA. Sem reexecuções manuais redundantes; CI automático sujeito aos gates vigentes. F4 aberta, R0–R10 preservado, F5 não iniciada. Sem promoção de branch, provisionamento, credenciais reais, mudança hospedada, consulta real CRL/JWKS ou envio real.

### Reordenação autorizada — R3.6-F4 suspensa e R4 iniciada

Responsável autorizou suspensão temporária da F4, sem encerramento ou transferência de requisitos. Baseline de segurança 339d7c7 (6 workflows/13 jobs) preservada; commit documental a66bd66 com 3 workflows/10 jobs aprovados. Não iniciar F5. A R4 pode avançar paralelamente nas leituras, listas, histórico e desempenho que não dependem do serviço Push. R5 exige conclusão da R3 e R4, e R6–R10 mantêm todas as condições de aceite originais. Retomar F4 em intervenção específica após disponibilidade do Node.js corrigido e demais condições, mantendo paridade nativa, isolamento de rede, custódia/endpoint definitivos, hardware físico, fontes oficiais e revisão independente como requisitos obrigatórios. Sem comercialização, assinaturas, credenciais reais, provisionamento, mudanças hospedadas ou consultas CRL/JWKS reais.

#### R4.1 — auditoria inicial e correção da leitura de passageiros

Dependências auditadas no SHA a66bd66: notificações já possuem paginação por ID, lease de autoridade, reconciliação e projeção próprias (supabase_notifications_repository.dart / notifications_repository.dart); não modificar. O hub Realtime usa canais privados, reads autenticados e reconciliação periódica; manter publicação, RLS, RPCs, revogação e periodicidade. Repositories_provider aplica leases por ambiente/evento e financeiros; preservar. A API local tem max_rows=1000, enquanto passageiros, passagens, catálogo de eventos, veículos, histórico de alocações/check-ins e resumo financeiro consultam listas sem paginação explícita. Comprovantes e histórico de atividade requerem auditoria adicional (histórico possui limit(count)). Passagens com relações financeiras aninhadas não devem receber paginação isolada sem comprovar completude dos filhos e totais; UI já usa ListView.separated em listas principais. R4.1: implementar apenas paginação raiz de passageiros, com o mesmo filtro de evento/status, cursor UUID crescente, limite por requisição 200, fim exclusivamente por página vazia, sem devolver listas parciais em erro, validação de sessão/lease em cada página e validação de evento antes/depois para composição real. Orçamento de 20s do scan, sem teto comercial de passageiros; reconciliação existente preservada, não snapshot transacional entre requisições. Relações aninhadas preservadas mas completude sob limite próprio ainda requer medição; outros consumidores devem ser auditados antes de declarar o fluxo completo escalável. Nenhuma alteração de SQL, RLS, publicação, RPC, dependências, notificações ou F4. Manter branch de trabalho atual para acionar todos os gates, sem merge/promoção; paths Realtime explicitam arquivos R4 e alteração do workflow aciona regressões acumuladas.

Cinco testes focados adicionados à suíte de passageiros: 1205 registros com teto simulado 137, vazio/limite exato, resposta inválida/escopo/cursor, falha sem publicação parcial e aposentadoria de contexto. Não são prova de desempenho de rede ou de volume real do PostgreSQL; CI e teste integrado descartável ainda necessários, ambiente de edição sem Flutter/Dart. Consultado changelog e documentação oficial Supabase (https://supabase.com/changelog.md, https://supabase.com/docs/reference/dart/select, https://supabase.com/docs/reference/dart/gt); nenhuma atualização de SDK necessária. Próximas atividades R4: R4.2 cobertura de passagens e relações financeiras com paridade de totais, R4.3 catálogo/veículos/alocações/check-in/históricos e escopo, R4.4 medidas de volume piloto (100 passageiros/5 usuários) e margem sintética maior, tráfego/latência/memória/consultas, otimização baseada em medidas e regressão integral. Subdivisões operacionais propostas, não encerradas; R0–R10 mantidos. Nenhuma migração ou índice sem evidência e autorização compatível. F4 aberta e suspensa; F5 não iniciada.

#### R4.1 — correção de fixture e prova integrada descartável

SHA 9de715f: Database Validation 192 aprovado (1158 pgTAP/47 arquivos, auditoria 7/7, três marcadores de custódia e gates TLS/ciclo de vida emitidos), Secret Scan 51 e Realtime 150 aprovados. Flutter CI 264 job 147951581358: 1424 testes aprovados e 4 reprovados; dos cinco novos, aposentadoria de contexto aprovada, demais interrompidos pelo mapeador estrito por falta de category na fixture sintética. Corrigir fixture com ADULT, não o mapeador; remover interpolação desnecessária (186 apontamentos vs 185 anteriores). Prova integrada adicionada ao final do harness Realtime existente: nova conta sintética, novo evento separado na stack local, 1206 passageiros (1205 ativos/1 cancelado), vínculos dia e passagem, controle positivo de teto 1000 e lista ordenada exata 1205 IDs por repositório SDK autenticado, escopo estrangeiro e aposentado negados. Owner SQL exclusivamente preparação de dados descartáveis; leituras por cliente autenticado com lease e RLS existentes; sem alteração de políticas, migrations, RPC, finanças, runtime ou notificações. Gate exige marcador efetivamente emitido. CI do novo SHA pendente; não homologar antecipadamente. Prova de relações usa um dia e uma passagem por passageiro, não comprova filhos arbitrariamente numerosos nem desempenho sob carga. R4.2 bloqueada até aprovação integral da R4.1. F4 suspensa e aberta; F5 não iniciada; R0–R10 e restrições comerciais/hospedadas preservados.

Correção imediata da montagem do harness no SHA d59bba8: a substituição textual interpretou o final de uma expressão regular como referência ao sufixo do arquivo, duplicando parte do teste anterior. Restaurado o harness de 9de715f byte a byte fora da importação, função R4.1 e chamada explícita ao final; confirmado por reconstrução inversa. Nenhum gate removido; prova e CI ainda pendentes.

#### R4.1 — regressão de vínculo real no SHA aa10e1e

Flutter CI 266 job 147955301696: 1428 testes aprovados, incluindo os cinco R4.1, 185 apontamentos informativos. Database Validation 194 aprovado; Realtime 152 job 147955356183 falhou na linha 1414 após confirmar 1205 IDs ordenados exatos e teto real de 1000; não atingiu verificações de escopo final nem marcador obrigatório. Hipótese fundamentada: FK única passage_passengers.event_passenger_id (unique_event_passenger_passage na migration inicial) é embutida como objeto to-one pelo PostgREST, enquanto passengerFromRow lia apenas array. Documentação oficial: https://docs.postgrest.org/en/stable/references/api/resource_embedding.html. Correção mínima aceita objeto com passage_id string, preserva array legado e ausência de vínculo RLS; nenhum grant ou filtro alterado. Reutilizado teste dos 1205 registros com formatos mistos e controle de vínculo oculto; prova integrada mantém todos os critérios e acrescenta diagnóstico sanitizado de formato e contagens individuais, sem imprimir dados/IDs. Causa exata depende da confirmação no próximo CI. Keystore job 147955303183 falhou na resolução Kotlin por HTTP 429 Maven Central antes da instrumentação; novo SHA dispara os gates, sem reexecução redundante do SHA anterior, sem alterar segurança. R4.1 não homologada; R4.2 não iniciada; F4 suspensa, F5 não iniciada, nenhuma cobrança, assinatura ou alteração hospedada.

#### Homologação R4.1 — 6998593 (08/12/2026 BRT)

Baseline local 69985930b40075f8f6784b195e5b5b76e55e5194: seis workflows/13 jobs success. Database 195/run 48202567040/job 147958339120; Flutter 267/run 48202567100/jobs 147958338495,147958338844,147958338871,147958338977,147958339044,147958339087; Realtime 153/run 48202567118/job 147958339202; Firebase 76/run 48202567074/job 147958476059; Session Gate 78/run 48202567075/jobs 147958338202,147958338683,147958338703; Secret Scan 54/run 48202567016/job 147958338880. Logs: 1428 Flutter, cinco R4.1, 185 infos, cinco builds; 69 migrations, 1158 pgTAP/47 arquivos, 18 Deno, TAP 5/26/11/8/28/8, auditoria 7/7, driver 9/9, integração 4/4, positivo/cancelamento 5/5, custódia 3/3, lifecycle 4/4, TLS 2/2; 103 protótipos, I6/I8/I9/I11/I12/I16; 709 arquivos, zero detecções de alta confiança, histórico limpo. Keystore assinaturas coincidentes, chave não exportável, perda/revogação, F3 inalterado e I14, marcador obrigatório às 01:19:28Z; Firebase lock, FID, debug/release 39.7 MB, manifestos inertes e marcador final às 01:21:49Z. Sem reincidência 429 nesses jobs. Realtime preservou R2.1–R2.7 e R3.3–R3.6-E. R41 root_ids=1205 api_cap=1000; passage_embedding_shape=object; event_matches=1205 passage_matches=1205 day_matches=1205 category_matches=1205; PASS: R4.1 live passenger pagination 1205 of 1205, API cap 1000, links and scope preserved às 01:15:00Z e gate obrigatório emitido. R4.1 homologada exclusivamente para leitura raiz e relações do cenário provado; não prova filhos arbitrariamente numerosos, snapshot transacional ou desempenho sob carga. F4 continua suspensa e aberta; homologações F4 anteriores preservadas, sem fechamento definitivo.

#### R4.2A — primeira entrega: paginação do resumo financeiro autorizado

Auditoria: listPassages e getPassage ainda usam relações aninhadas (passage_passengers, payments, payment_allocations, passenger_days); truncamento de filhos pode alterar contadores e centavos. Não paginar apenas a raiz de passagens como solução definitiva. O Dashboard já compara os totais da view security_invoker passage_financial_summary com as projeções detalhadas e rejeita inconsistências; preservar esse contrato, sem fallback para somas incompletas. Primeiro paginar a própria view com cursor passage_id, 200 registros por requisição, fim vazio, 20s de orçamento, verificar lease a cada página e requireFinance antes/depois; manter RLS, filtro de evento/status, centavos inteiros, reconciliação privada. Documentação Supabase changelog e Dart gt/limit consultadas. Três testes novos (1205 totais e centavos, cursor/escopo/valor inválido, revogação durante página); prova real reutiliza fixture R41 após marcador original, redistribui links em 1205 passagens, registra Pix sintético de 6000 centavos via RPC existente e compara quantidade e somas com SQL descartável, bloqueia outro evento. Nenhuma alteração de schema, política, finanças, configuração hospedada ou F4. R4.2A pendente de CI, R4.2B: leitura de passagens e paginação de filhos, validar paridade por passageiro/dia, pagamentos/estornos e contadores; depois R4.3/R4.4. Não declarar R4.2 concluída antes das provas. R0–R10 preservado; sem F5, comercialização ou credenciais reais.
