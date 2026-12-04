# R3.6-F1 — Auditoria preparatória do piloto real (proposta)
Data: 2026-12-04. Branch: sct/supabase-integracao-final.
Baseline homologada: 18df06c8d7f2c7bae42ba7939c32843f98ceeb28.
Database 121 (62 migrations, 1124 pgTAP, 56 R3.6-D, auditoria 7/7,
Deno 7/7 + integração 1/1); Flutter 186 (1413 testes, 185 infos, Web 3/3,
cinco builds); Realtime 78 (todos os marcadores, 10 tabelas INSERT/UPDATE).
Status: auditoria documental concluída; decisões e limites propostos,
nenhum provedor, dispositivo físico ou ambiente hospedado homologado.
Sem credencial, alteração funcional, migration, instalação SDK ou envio.

## 1. Inventário e bloqueadores

| Área | Evidência no HEAD | Gate antes de entrega real |
| --- | --- | --- |
| A/R3.2 | push-architecture-r36a.md; eligible/emit transacionais | usar destinatário canônico, occurrence_key, unread, escopo e sessão; nenhum webhook como autoridade |
| B | 20261205030000_r36b_device_proof.sql: proof_keys, proven_simulated, active_bindings vazia, simulate_proof_delivery privada | nova prova real, custódia externa de KEK, namespace de provedor, rate limits e CAS; não promover simulação |
| C | 20261205040000_r36c_transactional_outbox.sql: CHECK transport='SIMULATED', fanout por simulated_verified_bindings, TTL 15min | canal real isolado, snapshot exato, estados reais separados, sem backfill |
| D | 20261205050000_r36d_simulated_worker.sql: NOLOGIN, 7 wrappers, singleton; worker.mjs, repository.mjs | identidade runtime mínima real, breaker por provedor/projeto, tempo de I/O limitado, autenticação do agendador |
| E | lib/data/push_client_providers.dart: DisabledPushAdapter; push_client_controller.dart: await/epoch/clear; journal offline; Web somente loopback | adaptador Android condicionado, inscrição/recebimento reais, armazenamento de instalação protegido, lifecycle/boot/revocation; não confundir compilação com execução |
| Entrada HTTP | supabase/functions/push-notification/index.ts: 503 PUSH_DISABLED | manter até autorização; não abrir endpoint genérico |
| SDK | pubspec.yaml: Dart ^3.12.2, Supabase ^2.18.3; lock Supabase 2.18.3, Dart >=3.13; Flutter 3.50.1 | lockfile reproduzível, não migrar Supabase v3 ou CLI major |
| Android | namespace/applicationId com.projeto_nestor.transport_logistics; Gradle 9.5.0, AGP 9.3.1, Kotlin 2.4.20; manifest sem Push | flavor/test app separado; verificar minSdk/target, merged manifest, BoM, Google Services plugin, JDK, release/R8 |
| Apple | iOS mínimo 15; AppDelegate UIScene; 39 inputs restaurados | APNs, assinatura, entitlement e early delegate, SDK mínimo real; não ativar agora |

Bloqueadores críticos: FID/token não prova posse; prova e chave simuladas
são deliberadamente incapazes de autorizar envio; KEK local no DB não atende
custódia externa; nenhuma identidade runtime real existe; timeout depois
do envio é ambíguo; revogação offline não é instantânea. Registro pendente
não deve expulsar registro comprovado; takeover por outro contexto só após
prova e ordenação atômica da geração mais recente. Medir lock global.
Revisar corrida de select/clear/consent após perda de resposta, revisão
entre abas, logout/relogin e persistência do journal após process death.
Não enfraquecer ou editar migrations homologadas.

## 2. Provedores e compatibilidade (consultado 2026-12-04)

Android primeiro: FCM HTTP v1, aparelhos Android 7/API 24+ com Google
Play services (versão efetiva do SDK pode exigir mais); Android 13+
POST_NOTIFICATIONS runtime, verificar estado real do canal/permissão.
FlutterFire candidato firebase_messaging 17.1.0 / firebase_core 5.2.0
(publicações atuais, não versões instaladas). Messaging exige Dart 3.12,
changelog 17.x indica Firebase Android BoM 35/minSdk 24, Apple SDK 13,
FID APIs, alterações de Kotlin nativo e fixes Flutter 3.50.
Resolução completa/pubspec.lock, compatibilidade AGP/Kotlin/JDK/SwiftPM,
macOS/iOS/Windows/Web e assinatura ainda não testadas. Provar em spike
isolado; não atualizar o resto do SDK, não usar dependency_overrides como
bypass. Se incompatível, reportar e voltar ao baseline; escolher versão
suportada por evidência, não downgrade silencioso. Avaliar distribuição
Android-only condicionada sem quebrar os cinco builds normais.

Mudança relevante: FCM REST v1 admite message.fid; message.token está
depreciado. Adotar FID explícito como candidato Android, com registro via
register()/onRegistered (listener ANTES da chamada), onUnregistered e
re-registro condicionado; não misturar getToken/onTokenRefresh com fluxo
FID. Manifest pilot-only com installation_id_enabled=true e auto_init/
analytics=false; verificar auto-init persistente e merged manifest. Firebase
initializeApp/registro somente após contexto/opt-in válidos, não coletar
identificadores na inicialização comum. Sem fallback para token legado.
FID não é identidade do usuário, nem segredo de autenticação. Tratar como
identificador pseudônimo sensível e validar formato real do SDK.
Config pública Firebase/app ID não é chave de serviço, ainda assim separar
projeto, pacote, restrições e não publicar config real nesta etapa.

iOS/macOS: FCM via APNs, App ID/Bundle ID correto, Apple Developer,
capability Push Notifications, entitlements e APNs key/cert, assinatura,
sandbox/produção, Background Modes quando autorizado, swizzling/UIScene
e token APNs disponível conforme SDK. Apple background é best-effort e
pode ser suspenso; custo Apple US$99/ano (tributos/moeda local). Só após
gate Android e autorização separada.
Web: HTTPS/secure context, navegador Push API, VAPID, permissão por gesto,
service worker FCM em escopo explícito compatível com Flutter; multiaba,
leader, storage partition, reinstalação, atualização/offline real. Web
simulado atual não é o worker FCM. Não substituir worker raiz. Safari/PWA
e browsers suportados exigem matriz própria. Não expor VAPID privada.
Windows: firebase_core suporta Windows, firebase_messaging não lista
Windows. WNS via Windows App SDK/Entra app registration, IsSupported,
COM/background activation, identidade de pacote e distribuição conforme
quickstart. Self-contained/elevated podem ser incompatíveis. URI WNS
tratada como segredo; validação HTTPS/origem oficial, DNS/SSRF, sem redirect;
manter somente central se não suportado. Custos de Entra, distribuição e
infra a confirmar; não assumir zero.
Nenhuma plataforma além de Android será ativada no piloto inicial.

## 3. Proposta de arquitetura real (aprovação e implementação posteriores)

Projeto Firebase piloto separado + app Android de teste (sufixo próprio)
+ stack Supabase descartável/local acessível de forma segura por aparelho,
ou ambiente hospedado isolado apenas com autorização específica. Dados
sintéticos, nunca copiar dados de passageiros/congregações reais. Supabase
continua fonte única de autenticação, RLS, negócio e histórico. Não adicionar
Firebase Auth, Firestore, Analytics ou Crashlytics. Verificar requisitos
LGPD, transparência, consentimento opcional, retenção, subprocessadores e
transferência internacional antes de público real.

Flag servidor default OFF + flag de build exclusivo piloto + allowlist
de projeto/app, ambiente, conta e instalação. Cliente não pode habilitar
servidor. Kill switch verificado também em claim, begin, dispatch, proof e
retry. Sem broadcast/topic/condition, console manual ou destinos de request.
Separar real e simulado por schema/tabelas/roles/projeções ou discriminador
com constraints incontornáveis; preferir tabelas/contratos separados para
não reclassificar jobs existentes. Não backfill de histórico; snapshot
prova/consent anteriores à ocorrência; root criado transacionalmente.
Job real identifica notificação, dispositivo, sessão, conta, ambiente,
provider, project/app, kind FID, gen/rev/proof/hash; unique lógica, state
accepted_by_provider distinto de simulated_completed e de recebido/lido.

Prova real: (1) consentimento após login, permissão válida, instalação com
chave privada não exportável Android Keystore (testar disponibilidade e
backup/reinstalação), chave pública registrada em contexto CAS; (2) servidor
verifica JWT real, auth.sessions ativa, membership e allowlist, App Check
Play Integrity se viável, não confundir atestado com posse nem autorização;
(3) challenge aleatório >=128 bits, TTL 5min, uso único, nonce cifrado/hash,
fila de prova separada e limitada, destino criptografado, binding imutável
session/env/gen/rev/provider/project/app/kind/hash/chave; (4) worker prova
envia data-only challenge opaco + nonce somente ao destino pendente, sem
negócio; API inicial retorna só challenge ID, nenhum endpoint de polling
do nonce. Registrar início durável antes de HTTP; resposta autenticada
assinando transcript canonical (challenge, nonce, app/projeto e binding)
só com chave da instalação e epoch ainda ativo; (5) verificar nonce,
assinatura, prazo, consentimento, contexto e consumo em transação; CAS
promove prova real, não aceita prova simulada, nem declara posse só por
resposta 200 do FCM. Se aceitação ambígua, não reenviar automaticamente;
resposta válida pode comprovar recebimento de uma tentativa iniciada
conforme contrato a testar; sem resposta, expira. Captura concorrente
não invalida dispositivo comprovado até promoção correta. Nenhum segredo
ou nonce em logs, push history, local storage, analytics, crash reports.
Rate limit proposto 5 provas/h por conta, sessão e hash (histórico persiste
após logout); limite IP por gateway confiável, não aceitar X-Forwarded-For
de cliente; orçamento global e por dispositivo/ambiente. Se IP/atestado
não demonstráveis, gate fechado até decisão explícita de mitigação.
Chave KEK externa ao banco (KMS ou secret manager do runtime separado),
DEK por registro com AEAD e AAD contexto, key_id, rotação rewrap, backup
e revogação ensaiados; hash/HMAC indexável separado; nunca armazenar KEK
no banco ou devolver plaintext via API. Secret ausente/inválido => zero
dispatch. KMS/rede/execução têm custo a medir. Não reusar proof_keys simuladas.

Identidade serviço: preferir worker isolado no Google Cloud com identidade
anexada/ADC e acesso OAuth curto, ou WIF se IdP verificável; não presumir
que Supabase Edge emita identidade federável. Alternativa secret de conta
de serviço apenas se aprovada, rotacionável, secret manager, nenhum JSON
no Git/Flutter/chat/CI logs; IAM mínimo cloudmessaging.messages.create
(custom role se suportado), escopo firebase.messaging, projeto piloto;
sem Owner/Editor, nem service_role/SUPABASE_DB_URL privilegiada. Identidade
DB runtime dedicada, sem acesso direto a dados/tabelas, sem BYPASSRLS,
sem herança indevida, wrappers privados limitados e auditoria. Para
pooler transaction mode desabilitar prepared statements do driver
(consultas continuam parametrizadas), validar role efetiva, timeouts,
conexões e TLS; não usar postgres owner em runtime. Se runtime externo,
limitar e autenticar invocação (identidade curta, replay/freshness,
sem alvos no request). Agendador interno/global, não por congregação.
Comparar custo de Edge/worker externo antes de escolher/provisionar.
Chaves, projeto, orçamento e ambiente requerem autorizações específicas.

Wake-up data-only fixo, sem nome, valor, passageiro, evento, ID de conta,
URL, JWT, payload financeiro ou texto de negócio; proof data distinta
com nonce efêmero. Prioridade NORMAL, TTL curto proposto 60s (zero para
testes específicos de descarte), collapse por instalação para wake-up,
nunca colapsar desafios distintos. FCM high priority não é canal confiável
de atualização silenciosa. Não usar notification payload/console que
exibe texto antes de revalidar sessão. Foreground/background recebem
somente hint; reconciliação autenticada atual, não mark-read, sem
navegação arbitrária. Se background isolate não comprova sessão atual,
descartar ou manter somente hint não sensível para próximo foreground;
não restaurar JWT obsoleto. Não prometer banner com app morto: piloto
wake-up real, não alertas visíveis. Se alertas genéricos forem desejados,
decisão separada com teste de privacidade, permissão e revogação.
Revalidar R3.2 e prova 24h/heartbeat, sessão/membership/env/gen/rev/hash,
read_at, archive e kill switch antes de cada tentativa. Opt-out/logout:
fence local imediato, desativar registro, revogar server CAS, unregister
SDK best effort, journal exato offline e reconciliar antes de reinscrever;
não fechar novo contexto de outra aba. Sem garantia de revogação remota
instantânea offline; dados nunca no payload, nenhum resultado externo
pode alterar contador. Não manter job/HTTP lock aberto; fencing 90s,
run 60s, budget 45s, timeout 10s (incluindo I/O bounded), max50.
429/503 explícitos com Retry-After, jitter e cinco starts/15min; 401/403
e sender/project mismatch suspendem projeto, 404 UNREGISTERED inequívoco
invalida somente prova/rev/hash exatos; INVALID_ARGUMENT genérico não;
500 desconhecido/timeout/crash após início ambíguo no piloto (não retry
automático), distinguir resposta explícita e ausência de resposta.
HTTP accepted não é device receipt. Agregados sem raw body, destinos,
IDs sensíveis, headers ou nonce. Retenção: challenge 5min, prova 24h,
jobs terminais 30d; purga limitada e sem apagar histórico in-app.

## 4. Custos e limites propostos (não contratados)

FCM não cobra por mensagem. Apple US$99/ano, futura etapa. Supabase
Free: 500 mil invocações Edge/mês; Pro: 2 milhões incluídas e US$2/milhão
excedente, plano Pro a partir de US$25/mês; banco, compute, egress, logs,
backup e outros projetos não são gratuitos por definição. Edge: 256MB,
2s CPU, wall 150s Free/400s paid, idle 150s. Cron recomenda até 8 jobs
simultâneos e cada <10min; agendador único, budget 45s e breaker.
Não assumir limites do plano atual nem preço WNS/KMS/worker externo.
FCM quota/retentativas são independentes de custo; não habilitar export
BigQuery/Analytics. Sem contratação nesta etapa.

Piloto sintético: inicialmente 1 conta/1 aparelho, ampliar para 2 contas
e 2 aparelhos próprios/autorizados; teto proposto 5 contas, 10 instalações,
200 tentativas externas/dia e 1000 no piloto (inclui desafios/retries),
7 dias, janelas observadas de 4h/dia. Um run/min nas janelas = 1680 runs;
24h por 30d = 43200 runs; 5min = 8640. Comparar cadência com latência.
Exemplo de escala: 5 usuários x 100 notificações/usuário/mês x 2
dispositivos = 1000 tentativas iniciais por congregação/mês; 100
congregações = 100 mil. Cinco tentativas são teto, não média. Cobrar
ou limitar passageiros não faz sentido; 100 passageiros não equivalem
a 100 destinatários Push. Orçamento incremental alvo US$0 até aprovação
de qualquer despesa; se identidade/segredo/infra exigirem cobrança,
bloquear e apresentar orçamento. Medir invocações vazias, latência,
supressão/ambiguidade/erros e uso real.

## 5. Subetapas propostas e gates (uma autorização por etapa)

| Etapa | Escopo | Gate objetivo |
| --- | --- | --- |
| F1 | Auditoria e plano (este documento) | baseline, fontes atuais, riscos, decisões explícitas; zero alteração funcional |
| F2 | Spike offline SDK/toolchain e Android flavor; sem Firebase real | lockfile resolvido, manifest sem auto-init, cinco builds + debug/release Android de teste, teste de imports/unsupported; SDK FID APIs comprovadas por compilação; regressões completas |
| F3 | Contratos reais privados, custódia/instalação/prova, fake KMS e fake HTTP | migrations novas; pgTAP concorrência, replay/roubo/takeover, CAS, crypto rotation, rate limits, ausência de chaves, ACL e zero destinos externos; sem credenciais |
| F4 | Worker real DESABILITADO e adaptador Android condicionado; simulação end-to-end | fake provider/KMS, autenticação agendador, roles/runtime, FID payload allowlist, budget, retry/fencing/ambiguidade, kill switch, secret scan, 5 builds e release/R8; sem envio real |
| F5 | Provisionamento autorizado de sandbox e canário, identidade e orçamento | autorização explícita de projeto/credenciais/custo e aparelho; smoke auth, configuração, rede, isolamento/rollback, dry-run sem entrega se autorizado, nenhuma produção |
| F6 | Piloto físico Android, execução assistida | primeiro challenge real/ACK, wake-up real, matriz abaixo, zero destinos cruzados/segredos/duplicidades lógicas; métricas e rollback ensaiado |
| F7 | Relatório e decisão de ampliar ou manter Android-only | evidências auditáveis, custos observados, riscos residuais aceitos, documentação e gate completo no HEAD; iOS/Web/Windows/macOS somente com missão própria |

Não iniciar F2+ sem autorização. F5/F6 jamais implícitas. G separada.
Se plataforma não validada, mantém in-app, sem alegar entrega nativa.

## 6. Matriz física e evidências (proposta, não executada)

Dois aparelhos Android com GMS, um API 24+ abaixo de 33 se disponível e
um >=33 (preferir OEM com gestão agressiva de bateria), build release
piloto e debug; emulador Google APIs é complemento, não substituto.
Testes positivos: primeiro opt-in, prova challenge/ACK, evento sintético
canônico, FCM accepted distinto de recebido, reconciliação foreground,
background com tela bloqueada, app removido da lista recente, reinício,
troca rede, rotação/reinstalação, recusa seguida de consentimento,
recuperação após Doze. Testes negativos: negar OS/SCT, sem GMS, sem
allowlist, token/FID de outro projeto, prova expirada/replay/assinatura
inválida, dois ambientes/duas contas, A-B-A, logout offline, revogação
antes e durante envio, processo morto, relógio divergente, API 401/403,
429/503, UNREGISTERED e erro ambíguo (simular erros, não provocar abuso
do provedor); force-stop e Doze podem impedir recebimento, validar
reconciliação no retorno e zero conteúdo privado, não exigir entrega
instantânea. Verificar SDK unregister e persistência de auto-init.
Kill switch e expiração devem bloquear novos starts; tentativa iniciada
pode chegar, não prometer recall.

Critérios propostos: 20/20 provas válidas em condições online controladas
ao longo do piloto (respeitar rate limits); 20 wake-ups foreground e 20
background não force-stop distribuídos entre os aparelhos, medir aceite,
receipt e reconciliação separadamente; alvo >=95% reconciliação em 120s
nas condições controladas, sem SLA para SO restritivo; qualquer perda
investigada antes de homologar. 100% dos cenários negativos bloqueiam
destinos indevidos, zero payload privado, zero duplicidade lógica, zero
leitura automática, zero logs sensíveis, limites respeitados; reabertura
recupera 100% das notificações autorizadas ainda existentes no histórico.
Caso ambiente/OS impeça teste, registrar não executado, não homologar.
Evidência por cenário: SHA, versões, modelo/API sem identificador pessoal,
estado app/permissão/rede, relógio e resultado agregado, timestamps de
accept/receipt/reconcile; não anexar token, FID, nonce, JWT, payload ou
logs brutos. Nenhum teste em passageiro real.

## 7. Revisão preventiva, regressão e rollback

Antes de publicar: revisar diff em worktree descartável, código e fixtures
com paridade PostgreSQL17/Flutter3.50.1/Gradle9.5/AGP9.3.1/Kotlin2.4.20/
Deno2.5.6 e versões CI, sem depender apenas de revisão textual. Rodar
pub get/lock check, analyze (warnings/errors fatais), unit/widget,
release/R8, 5 builds, SQL local/multiconexão, Deno fake, Web/SDK;
preflight roles/membership PG16+, semicolons psql, SET LOCAL JWT reset,
catalog iOS 39 inputs, ausência de credenciais e egress real. Se ambiente
local não tiver ferramentas, usar CI descartável prévio em ref isolada
quando autorizado; não declarar teste não executado como aprovado.
Gate acumulado mínimo 62 migrations/1124 pgTAP/1413 Flutter/7 Deno/
3 Web/5 builds, 7/7 audit, todos os marcadores históricos e novos
marcadores de F. Números novos explicitados por etapa; sem remover testes
ou reduzir cobertura. Não prometer aprovação de primeira.

Rollback: server kill switch OFF antes de qualquer outra ação; bloquear
novos claims/challenges/starts/retries por projeto/env; parar scheduler,
retirar allowlist, invalidar bindings reais e suprimir jobs ainda não
iniciados; iniciados/ambíguos ficam terminais sem replay. Client flag off,
cancel subscriptions, unregister best effort, reter journal; manter
central Realtime e histórico íntegros. Rotacionar/revogar identidade IAM/
DB/KEK se incidente, preservar evidência redigida, backup e política de
retenção. Sem apagar migrations ou reverter schema destrutivamente; fix
forward versionado, regressão completa, só reativar após nova autorização.
Meta operacional proposta: kill switch aplicado em <60s em ensaio online,
zero novo start após confirmação; entrega já aceita não pode ser desfeita.
Se não houver prova de isolamento/retirada, não ativar.

## 8. Fontes primárias verificadas

- FlutterFire: https://pub.dev/packages/firebase_messaging/versions ;
  https://pub.dev/packages/firebase_messaging/changelog ;
  https://pub.dev/packages/firebase_core ; https://firebase.google.com/docs/flutter/setup
- FID/consentimento: https://firebase.google.com/docs/cloud-messaging/flutter/get-started ;
  https://firebase.google.com/docs/reference/fcm/rest/v1/projects.messages ;
  https://firebase.google.com/docs/cloud-messaging/flutter/receive-messages
- FCM: https://firebase.google.com/docs/cloud-messaging/send/v1-api ;
  https://firebase.google.com/docs/cloud-messaging/error-codes ;
  https://firebase.google.com/docs/cloud-messaging/android-message-priority ;
  https://firebase.google.com/docs/cloud-messaging/customize-messages/setting-message-lifespan ;
  https://firebase.google.com/docs/cloud-messaging/throttling-and-quotas ;
  https://firebase.google.com/products/cloud-messaging
- App Check: https://firebase.google.com/docs/app-check/custom-resource-backend ;
  https://firebase.google.com/docs/projects/api-keys
- IAM: https://docs.cloud.google.com/iam/docs/workload-identity-federation ;
  https://docs.cloud.google.com/iam/docs/roles-permissions/firebasecloudmessaging
- Apple: https://developer.apple.com/help/account/membership/program-enrollment/ ;
  https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app
- Web: https://firebase.google.com/docs/cloud-messaging/web/get-started ;
  https://firebase.google.com/docs/cloud-messaging/web/receive-messages
- WNS: https://learn.microsoft.com/en-us/windows/apps/develop/notifications/push-notifications/ ;
  https://learn.microsoft.com/pt-br/windows/apps/develop/notifications/push-notifications/push-quickstart
- Supabase: https://supabase.com/changelog.md (v3 Flutter/CLI breaking
  changes: não atualizar nesta missão); https://supabase.com/pricing ;
  https://supabase.com/docs/guides/functions/pricing ;
  https://supabase.com/docs/guides/functions/limits ;
  https://supabase.com/docs/guides/cron ;
  https://supabase.com/docs/guides/database/connecting-to-postgres ;
  https://supabase.com/docs/guides/functions/secrets

Preços, APIs e versões devem ser rechecados antes de contratação e spike.
Não foi resolvido lockfile candidato, não foi criado projeto Firebase,
não foi consultado ou alterado projeto Supabase hospedado, não foram
testados aparelhos físicos. Conclusão F1 exclusivamente documental;
aprovação dos limites e arquitetura real é condição para prosseguir.
