# R3.6-A — Auditoria e arquitetura de notificações Push

Data: 2026-12-04. Branch: sct/supabase-integracao-final.
Baseline homologada: b2cef96dd3e2bbb8967bbd74bb2be30fff732469.
Evidência histórica: Database 106 (59 migrations, 942 pgTAP), Flutter 171
(1396 testes), Realtime 63 (marcadores R3.3/R3.4/R3.5).
Status: arquitetura proposta, sem implementação, sem homologação de entrega.
Nenhum recurso hospedado ou provedor externo consultado ou modificado.

## 1. Auditoria do repositório

- R3.1: contratos observáveis em docs/notifications.md e migrations R3.2.
  Não foi encontrado documento R3.1 autônomo no inventário de Markdown;
  a matriz efetiva é a implementação homologada, não uma matriz nova.
- R3.2: migrations 20261205000000 e 20261205010000; emit() transacional,
  chave (recipient_user_id, occurrence_key), textos genéricos, audience
  EVENT/VEHICLE/FINANCE/ACCESS, scope_vehicle_ids; eligible(p_user,p_cong,
  p_event,p_audience,p_vehicles) aplica vínculo ativo, atribuições canônicas,
  escopo de veículo e fallback histórico por destinatário. can_read() usa
  auth.uid() e não deve ser utilizado pelo worker como substituto de eligible.
  Legado sem occurrence_key permanece inelegível. ACCESS é eventless.
- R3.3: repositório/provedores autenticados, histórico persistente,
  reconciliação eventual, contador e leitura no servidor; não usar Push
  para alterar contador ou afirmar que foi lida.
- R3.4: central e navegação autorizada por nova consulta. Clique de Push
  deve abrir a central, sem URL arbitrária ou troca silenciosa de ambiente.
- R3.5: sct_device_private.bindings, um registro lógico por auth.sessions.id,
  device_id opaco, congregation_id, generation, revision, platform, token,
  token_hash SHA-256, expires_at (7 dias), closed. active_bindings revalida
  sessão/not_after, vínculo ativo e expiração, mas não comprova posse do
  token nem inclui geração/revisão em sua projeção. A tabela pública legada
  perdeu grants; não migrar seus tokens. RPCs de abertura/registro/remoção/
  limpeza/encerramento e CAS são homologadas apenas para registro lógico.
- supabase/config.toml: schemas public/graphql_public, JWT expiry 3600s;
  não expor schemas privados. Não presumir configuração hospedada igual.
- pubspec.yaml: supabase_flutter ^2.18.3; nenhum firebase_messaging.
  Não atualizar SDK Supabase v3 nem outras dependências fora do escopo.
- Edge Function push-notification/index.ts: POST + req.json, log do payload
  integral, resposta ok:true/delivered:false/reason:stub. Não implementa
  autenticação de origem do trabalho, validação de schema, revalidação,
  fila, idempotência, classificação de erros ou envio. A autenticação do
  gateway hospedado não foi auditada. docs/notifications.md sugere webhook,
  mas isso não demonstra que exista webhook ativo. Não ativar o stub.

## 2. Riscos bloqueadores para ativação (não invalidam testes R3.5)

P1 crítico: RPC register_notification_device aceita token opaco de cliente
autenticado. Posse/atestado não verificados; atacante pode reservar token
conhecido, inclusive causar negação de serviço. Não enviar a bindings atuais.
P2 crítico: logout offline ou troca de ambiente offline podem deixar sessão
e binding ativos no servidor; TTL de sete dias não é garantia de revogação
instantânea. Chamada de limpeza com timeout não garante cancelamento da
requisição no servidor. Logout pode competir com refresh/troca de conta.
P3 alto: open_notification_device_context não tem CAS de seleção; requisição
atrasada para ambiente antigo ainda autorizado pode reabrir geração antiga
(em termos de ambiente, ainda que incremente número). clear por ambiente sem
geração também pode limpar reentrada recente. Testar A-B-A, logout em voo,
refresh e reentrada. Não reutilizar RPCs atuais como autorização de entrega.
P4 alto: token em texto recuperável no schema privado; hash é unicidade,
não criptografia. Evitar exposição em logs SQL, observabilidade e erros;
criptografia de envelope no servidor e chave rotacionável antes de ativar.
P5 alto: autorização pode mudar entre última leitura e chamada externa,
e provedor pode entregar depois de logout. Nenhum sistema pode cancelar
de forma absoluta uma mensagem já aceita por terceiro. Minimizar payload,
TTL e revalidar no cliente; documentar janela residual.
P6 alto: envio externo não é atomicamente confirmável com PostgreSQL.
Crash após aceitação mas antes de persistir resultado é ambíguo; exatamente
uma entrega física não pode ser prometida. Não usar webhook único como fila.
P7 médio: um Auth session pode ser compartilhado por abas/browser; evitar
rotacionar continuamente entre elas; usar líder/coordenação, testar storage
partition e reinstalação. Bloquear notificações se contexto não demonstrável.
P8 médio: lock global R3.5 serializa escritas; medir contenção antes de
escalar, sem substituir CAS nem enfraquecer unicidade.

## 3. Provedores, plataformas e custos

FCM HTTP v1 para Android/Web/Apple (Apple via APNs), com adaptador Flutter
oficial compatível com versão efetivamente instalada, fixado no lockfile.
Android primeiro; iOS/macOS precisam capability/entitlements, APNs e
assinatura; Web exige HTTPS, service worker, VAPID e permissão do navegador.
Windows não é suportado pelo plugin firebase_messaging oficial; WNS via
adaptador nativo Windows App SDK, Entra app e validação de pacote/ativação.
WNS channel URI é segredo e deve ter validação estrita de origem para
impedir SSRF (somente HTTPS e hosts oficiais definidos em documentação;
sem redirects arbitrários). Windows/PWA: enquanto adaptador não homologado,
somente central Realtime. Não declarar compatibilidade de Push por enum.
Suporte a FID/registro FCM recente deverá ser avaliado contra versão SDK
real; não confundir FID, token FCM, APNs token e credencial WNS. Identidade
de provedor/projeto/aplicativo/ambiente (sandbox/prod) faz parte da chave.

FCM: sem tarifa por mensagem segundo Firebase. Apple Developer Program:
US$99/ano, preço local/tributos e eventual waiver a confirmar. WNS:
não assumir custo total zero; confirmar condições Entra, empacotamento,
assinatura/distribuição e eventuais serviços Azure antes de implantação.
Supabase Free: 500.000 invocações Edge/mês; Pro: 2 milhões incluídas,
US$2 por milhão adicional (pacotes; consultar cobrança atual e plano).
Banco, egress, compute, logs, backups e armazenamento são custos separados.
Sem contratação/credenciais. Piloto: 5 contas, 100 passageiros não são
100 destinatários Push. Exemplo hipotético: 100 notificações/conta/mês,
2 dispositivos/conta = 1.000 entregas potenciais/mês por congregação.
100 congregações = 100.000 tentativas iniciais, antes de supressão/retries.
Worker a cada 1 minuto = 43.200 invocações/30 dias, independentemente de
mensagens; a cada 5 minutos = 8.640. Lotes de até 50 trabalhos, limite de
tempo, backpressure e gatilho opcional de despertar sem dependência para
durabilidade. Cadência inicial 1 min proposta; medir latência/custo, sem SLA
de entrega imediata. Não cobrar por número de passageiros. Calcular custos
reais com métricas do piloto e orçamento aprovado.

## 4. Ciclo de vida e prova de posse

Consentimento específico por instalação/ambiente, separado do acesso
operacional; não pedir permissão antes de login; negar permissão mantém
In-App. Solicitar token pelo SDK oficial após consentimento; verificar
projeto/aplicativo/plataforma/ambiente e sessão vigente. Callback de refresh
carrega lease imutável e epoch local; descartar se identidade mudou.
Renovar no login, retorno ao primeiro plano e callback do SDK; janela
máxima proposta: prova/heartbeat online recente de 24h para elegibilidade
Push (não alterar a lease R3.5 de 7 dias sem migration/teste explícitos).
Não depender de background heartbeat, especialmente Apple.

Registro pendente separado do ativo. Servidor cria challenge aleatório
>=128 bits, uso único, expiração 5 min, limitado por sessão, conta, IP e
hash de token, vinculado a projeto, token, user, auth session, env,
generation/revision e chave de instalação não exportável quando disponível.
Resposta do início não contém nonce de prova; envia apenas ao endpoint
candidato via canal de provedor, enquanto app em primeiro plano, sem dados
de negócio. App comprova recepção por endpoint autenticado com mesma
sessão/ambiente/chave e nonce; assinatura da instalação quando disponível.
Servidor verifica e consome atomicamente; replay/expirado/foreign context
negados. Atestado App Check quando suportado e validado no backend é defesa
adicional, não prova de propriedade do token. Não prometer atestado idêntico
em todas plataformas. Sem prova, não ativar; challenge sem sucesso expira,
não reservar permanentemente token alheio. Rate limit também evita abuso
de envio de challenges. Revalidar no refresh/rotação, troca de conta,
ambiente e reinstalação. Token novo pendente não substitui ativo até prova
e CAS; invalidar antigo ao detectar troca/logout. Separar credenciais FCM
do token de entrega. Remover grant direto de ativação sem prova por migration
futura; testes devem provar que RPC legado não contorna a barreira.
Nunca usar Firebase Auth como segunda fonte de identidade.
Armazenar token recuperável cifrado no servidor, hash por provedor/projeto
para unicidade e logs sem token/nonce/segredo. Chave do lado servidor,
fora do repo/cliente; rotação, acesso mínimo, purge de segredos expirados.
Exigir confirmação do provedor com token sintético no CI e teste real só
após autorização separada de credenciais. Challenge não é envio comercial;
mesmo ele permanece proibido na R3.6-A.

## 5. Logout, troca de conta e revogação

Ao iniciar logout/troca, fechar epoch local sincronicamente; cancelar
listeners, descartar callbacks atrasados, ocultar/cancelar notificações
locais e badges, impedir abertura de payload antigo. Revogar autorização
de entrega online antes de auth.signOut e invalidar binding/nonce/job.
Se offline, não prometer revogação remota imediata. Guardar apenas marcador
local de revogação não sensível (sem JWT/token) em armazenamento adequado;
reconciliar na próxima conexão sem reutilizar credencial de outra conta;
eventual revogação autenticada por prova de instalação ou expiração.
Exigir nova prova antes de novo login receber; takeover de token somente
mediante prova de controle e aposentadoria atômica da associação anterior.
Corrigir corrida de seleção com epoch/CAS de ambiente e encerramento
irreversível do contexto anterior; não usar seleção atrasada como grant.
Validar membro ativo e auth.sessions em toda entrega; revogação de papel
de evento usa eligible R3.2, não regra duplicada. Não reativar jobs
suprimidos quando acesso volta; novos fatos geram novas notificações.

Payload inicial: wake-up opaco, sem nome, documento, valor, evento,
congregação, tipo, papel, usuário ou URL, sem texto de negócio.
Preferir data-only com TTL zero ou curto (proposta 60s para wake-up);
não usar mensagens OS autoexibidas com conteúdo sensível. Para exibir
alerta local, app deve comprovar contexto atual e consultar servidor online,
usar R3.3; caso contrário não exibir, apenas reconciliar ao abrir.
Web worker sem autoridade atual não pode revelar detalhes nem abrir destino.
Apple/background/force-stop não garante execução; esta política pode reduzir
entrega com app fechado. Eventual alerta genérico autoexibido ('Abra o SCT')
é uma opção futura separada, exige consentimento e aceitação explícita da
possibilidade de alerta residual após logout. Não ativar essa opção agora.
In-App mantém histórico e confiabilidade; Push não é canal de emergência.

## 6. Fila transacional e worker

Escolha: outbox PostgreSQL privada própria, sem dependência pgmq inicial,
pois permite constraints e auditoria do ciclo de vida por notificação.
Alternativa futura Supabase Queues após benchmark. Trigger AFTER INSERT
somente para notificações canônicas novas, sem backfill de histórico,
sem chamadas HTTP; registra outbox na mesma transação. Rollback do negócio
remove também notificação/outbox; falha de enqueue aborta operação em vez
de perder silenciosamente o trabalho; provedor indisponível nunca aborta
negócio. Não publicar tabela outbox/dispositivos em Realtime.
Job raiz único por notification_id; expansão uma vez para bindings já
verificados e vigentes quando ocorrer expansão (não enviar a registro
feito após created_at; validação de timestamps e consentimento).
Chave única por (notification_id, device_id), vinculada a session/env/
generation/revision/proof_id/provedor. Não criar novo job para token
rotacionado após expansão; histórico In-App continua disponível.
Estados: pending, leased, retry_wait, accepted_by_provider, suppressed,
permanent_failure, expired, ambiguous; accepted não significa entregue/lido.
Campos: attempt_count, available_at, expires_at, lease_id, lease_until,
classificação allowlisted, timestamps; nenhum token bruto, JWT, payload
de negócio, URL ou chave em fila/logs. Retenção proposta: metadados 30 dias,
purge de concluídos em lotes; histórico R3.2 não alterado.
Claim atômico com FOR UPDATE SKIP LOCKED e lease fencing (UUID). Worker
só recebe trabalhos por interface restrita, sem RPC pública de envio,
sem grants a clientes. Lote 50, lease inicial 90s, orçamento execução 45s,
timeout HTTP 10s, concorrência limitada e circuit breaker. Antes da chamada,
revalidar em transação curta; não segurar locks durante HTTP. Revalidar
n.id, recipient, occurrence_key, read_at IS NULL, TTL do job, ambiente,
sct_notification_private.eligible(n.recipient_user_id,n.congregation_id,
n.event_id,n.audience,n.scope_vehicle_ids), binding e prova exatos,
consentimento, sessão live/not_after, membership, geração/revisão e token
vigente. Se evento arquivado, suprimir entrega contextual (não remover
histórico); ACCESS eventless conserva contrato. Não confiar no payload
de webhook, app_metadata editável, evento indicado pelo cliente ou JWT
do ator; sem fallback para outro destinatário, dispositivo ou ambiente.
Fechar resultados apenas com lease_id e revisão corretos; não escrever
resultado de tentativa antiga sobre nova. Recheck antes de retries.
Idempotência transacional evita duplicação lógica; FCM não garante
ordem nem exatamente uma entrega. Preferir coalescer wake-ups por
instalação, client dedup e reconciliação. Se resultado externo ambíguo
(timeout após envio, crash após aceitação) marcar ambiguous e não reenviar
automaticamente na primeira versão; sacrifica disponibilidade para reduzir
duplicação. Recuperação de lease sem evidência de início de HTTP pode
reagendar, após início incerto vira ambiguous. Testar crash em ambos pontos.

Retries: apenas erros explicitamente transitórios; 429/503 e Retry-After
respeitado (mínimo 60s para quota), backoff exponencial com jitter
60s/120s/240s/480s, até 5 tentativas incluindo inicial, job TTL 15 min
e TTL do payload separado. Se próximo retry excede prazo, expirar.
UNREGISTERED e token permanentemente inválido confirmado: desativar
somente revisão/hash exatos, não apagar token recém-rotacionado.
INVALID_ARGUMENT pode ser payload inválido: não eliminar token sem
classificação inequívoca. 401/403/credencial/projeto: circuit breaker,
alerta administrativo e suspensão; não tentar indefinidamente.
Não registrar corpo do erro, headers de autorização ou destino.
Provider accepted: apenas identificador seguro se necessário e redigido,
nunca marcar notificação lida. Métricas agregadas: fila, idade, tentativas,
supressões, expirações, ambiguidades, falhas, latência e custo.

Edge Function existente será substituída apenas em etapa autorizada.
Worker chamado por agendador interno autenticado, identidade de serviço
restrita, segredo/credencial somente servidor, autenticação fail-closed
mesmo se gateway estiver configurado sem JWT; não aceitar destinos/
mensagens do request. Secrets separados sandbox/prod, sem service key no
Flutter; acesso privado via funções/role mínima específicas, nenhuma
consulta pública a tokens. Webhook opcional só despertar e autenticado;
fila continua se webhook falhar. Nenhum deploy nesta etapa.

## 7. Subetapas e gates

A — auditoria e arquitetura: documento versionado, fontes primárias,
riscos e decisões explícitos; sem implementação.
B — endurecimento de registro e identidade: migration versionada, prova
de posse por adaptador simulado, pending/active, criptografia, consentimento,
CAS de ambiente, revogação e logout offline; pgTAP e concorrência (A-B-A,
refresh, expiração, token roubado, replay, revogação em voo). Nenhuma
entrega real. Gate: R3.5 preservada como registro lógico, sem bypass de prova.
C — outbox transacional: criação/rollback/dedup, claim/lease/fencing,
fan-out e revalidação de eligible, expiração, revogação e limpeza; testes
SQL e multissessão; sem HTTP externo. Gate: zero trabalho de legado,
zero envio de contexto não autorizado, nenhuma expansão Realtime.
D — worker e adaptadores simulados: contrato de provedor, classificação de
resposta, retry/backoff/circuit breaker, timeout/crash/ambiguidade, logs
redigidos, segredo ausente falha fechado; Deno tests e servidor fake local;
sem credenciais externas. Gate: nenhuma duplicação lógica; nenhuma
notificação de negócio vazada; marcador obrigatório executado de fato.
E — cliente Flutter multiplataforma: opt-in, callback de refresh com epoch,
prova, revogação, data-only, lifecycle foreground/background, service
worker e adaptador Windows condicionado; unit/widget/integration com fake,
builds por plataforma, nenhum fallback remoto/local indevido. Gate:
permissão negada, sessão antiga, offline, relogin, multiaba, troca de
conta/ambiente, navegação pela central e sem payload sensível.
F — piloto externo somente após autorização expressa de credenciais,
ambiente isolado, aparelho próprio de teste, limites e orçamento; Android
primeiro, depois Apple/Web/Windows individualmente. Não tocar hosted
Supabase sem autorização específica. Teste positivo e negativo por
plataforma, app fechado/foreground, deny, revogação, rotação, token inválido,
reenvio e métricas. Não prometer recebimento quando SO impede execução.
Se plataforma sem suporte homologado, manter desativada e não declarar
entrega completa. G — fechamento R3.6: revisão de segurança, custos,
documentação, critérios e logs reais; todos os gates obrigatórios aprovados
no HEAD, regressões R1/R2/R3.1-R3.5, migrations em DB descartável, Flutter
CI, Realtime Transport, novos marcadores SQL/worker/client. R3.7 separada.

## 8. Fontes oficiais consultadas (2026-12-04)

- https://firebase.google.com/products/cloud-messaging (FCM sem tarifa)
- https://firebase.google.com/docs/cloud-messaging/flutter/get-started
- https://pub.dev/packages/firebase_messaging (plataformas)
- https://firebase.google.com/docs/cloud-messaging/manage-tokens
- https://firebase.google.com/docs/cloud-messaging/error-codes
- https://firebase.google.com/docs/cloud-messaging/customize-messages/setting-message-lifespan
- https://firebase.google.com/docs/cloud-messaging/customize-messages/collapsible-message-types
- https://firebase.google.com/docs/app-check/custom-resource-backend
- https://developer.apple.com/help/account/membership/program-enrollment
- https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app
- https://learn.microsoft.com/en-us/windows/apps/develop/notifications/push-notifications/
- https://learn.microsoft.com/pt-br/windows/apps/develop/notifications/push-notifications/push-quickstart
- https://supabase.com/docs/guides/functions/pricing
- https://supabase.com/docs/guides/platform/billing-on-supabase
- https://supabase.com/docs/guides/cron
- https://supabase.com/docs/guides/functions/limits
- https://supabase.com/changelog.md

Valores/capacidades sujeitos a confirmação antes de contratar. Decisões
de arquitetura não equivalem a testes executados. Não há migration,
mudança de SDK, configuração de credencial, webhook, envio ou ativação
na R3.6-A.
