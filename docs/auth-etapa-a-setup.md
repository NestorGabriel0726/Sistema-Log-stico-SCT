# SCT — Etapa A: configuração externa de autenticação

Este documento lista o que o código já implementa e o que ainda depende de
configuração manual no Supabase / Google Cloud. **Nenhuma credencial deve ser
colocada no repositório.**

## Dart defines

Projeto oficial em São Paulo (`sa-east-1`):
- **Project Ref:** `<PROJECT_REF>`
- **URL:** `https://<PROJECT_REF>.supabase.co`

```text
--dart-define=SCT_AUTH_MODE=supabase
--dart-define=SCT_BACKEND=local
--dart-define=SUPABASE_URL=https://<PROJECT_REF>.supabase.co
--dart-define=SUPABASE_ANON_KEY=<publishable-ou-anon-key-do-dashboard>
```

Opcional:

```text
--dart-define=SCT_AUTH_REDIRECT_URL=<url-ou-deeplink>
```

`SCT_BACKEND` permanece `local` por padrão. Ativar autenticação remota **não**
liga os repositórios operacionais remotos.

> **Aviso de pré-requisito:** o projeto `<PROJECT_REF>` está vazio intencionalmente (`0` migrations). Não apontar clientes de produção nem aplicar as migrations atuais antes de concluir as correções de segurança da Auditoria G1.

## Checklist de configurações pendentes no Supabase Auth (Dashboard)

Nenhuma configuração de provedor, SMTP ou cadastro público foi alterada no provisionamento inicial. Antes de habilitar autenticação remota para usuários reais, configurar diretamente no Supabase Dashboard (`Authentication`) sem gravar segredos no repositório:

1. **Confirmação de e-mail:** habilitar confirmação obrigatória de e-mail (`Confirm email`) em produção para evitar criação de contas não verificadas; revisar política de cadastro público para não expor criação irrestrita de ambientes.
2. **Custom SMTP (obrigatório):** configurar provedor transacional próprio (ex.: Resend, AWS SES, Postmark ou SendGrid) com SPF/DKIM/DMARC no domínio oficial. O SMTP embutido do Supabase tem limite aproximado de 2 e-mails/hora e é inadequado para cadastro, recuperação de senha e convites.
3. **Política de senha:** definir comprimento mínimo ≥ 8–10 caracteres, requisitos de complexidade adequados e ativar proteção contra senhas vazadas (HIBP, quando disponível no plano).
4. **Recuperação de senha:** revisar template de e-mail de reset e validar que `resetPasswordForEmail` redireciona para URLs permitidas na allowlist abaixo.
5. **Google OAuth:** criar OAuth Client IDs oficiais no Google Cloud Console (Web / Android / iOS) e configurar Client ID + Client Secret exclusivamente no painel do Supabase (`Authentication → Providers → Google`).
6. **Redirect URLs (allowlist em `Authentication → URL Configuration`):**
   - **Web (desenvolvimento):** `http://localhost:3000`, `http://localhost:*`, `http://127.0.0.1:*`
   - **Web (staging/produção):** origem HTTPS oficial do SCT (ex.: `https://<dominio-oficial-sct>/**`) — cadastrar apenas quando o domínio definitivo existir
   - **Android:** `com.projeto_nestor.transport_logistics://login-callback/` e `com.projeto_nestor.transport_logistics://invite`
   - **iOS:** `com.projeto_nestor.transport_logistics://login-callback/` e `com.projeto_nestor.transport_logistics://invite`
7. **Rate limits:** revisar limites de envio de e-mail, tentativas de login/cadastro (`sign_in_sign_ups`), verificação de tokens e refresh de sessão no painel Auth.
8. **CAPTCHA (quando apropriado):** habilitar Cloudflare Turnstile ou hCaptcha em fluxos públicos (cadastro, login repetido e recuperação de senha) antes de abrir o app a múltiplos eventos/usuários externos.

## Migration local (não aplicada remotamente nesta etapa)

Arquivo: `supabase/migrations/20261129000000_create_sct_environment.sql`

Função: `create_sct_environment` — cria `congregations` + membership `ADMIN`
com `auth.uid()`, advisory lock e bloqueio se já houver membership ativa.

Aplicar somente com autorização explícita (`supabase db push` / link staging).

## Google OAuth (pendente de painel)

1. No Google Cloud Console, criar OAuth Client IDs (Web / iOS / Android conforme plataformas).
2. No Supabase Dashboard → Authentication → Providers → Google: informar Client ID/Secret.
3. Redirect URLs no Supabase Auth:
   - Web: origem do app (ex.: `http://localhost:xxxx` ou domínio de staging)
   - Mobile: `com.projeto_nestor.transport_logistics://login-callback/`
4. Confirmar deep links já preparados no app:
   - Android: intent-filter em `AndroidManifest.xml`
   - iOS: `CFBundleURLTypes` em `Info.plist`

Até essa configuração existir, o botão “Continuar com Google” inicia o fluxo
SDK, mas o retorno OAuth não completa em produção.

## Confirmação de e-mail

Se o projeto Supabase exigir confirmação, `signUp` sem sessão retorna mensagem
para verificar o e-mail e **não** considera o usuário autenticado.

## Recuperação de senha

Usa `resetPasswordForEmail` com o mesmo redirect resolvido por
`resolveAuthRedirectUrl()`.

## Etapa B — Convites de ambiente

Migration adicional (também **não** aplicada remotamente nesta etapa):

`supabase/migrations/20261129120000_environment_invitations_etapa_b.sql`

RPCs: `create_environment_invitation`, `accept_environment_invitation`,
`revoke_environment_invitation`, `list_environment_invitations`,
`peek_environment_invitation`, `rotate_environment_invitation_token`.

Deep link nativo: `com.projeto_nestor.transport_logistics://invite?id=...&token=...`\
Web: `{origin}/#/invite?id=...&token=...`

### Lacuna de escopo / visualização (documentada)

- Associação ao ambiente = `congregation_members.role = MEMBER`.
- RLS atual permite que membros da congregação vejam metadados de `events`.
- Tabelas operacionais (veículos, passageiros, passagens, pagamentos) exigem
  `event_staff` / permissões — **não** concedidas no aceite do convite.
- `event_id` opcional no convite é apenas metadado de escopo futuro; não cria
  `event_staff`. A matriz completa de visualização por evento fica na Etapa C.
