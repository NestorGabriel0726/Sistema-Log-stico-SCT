# R6.12 — URLs exatas de callback Auth (São Paulo)

Projeto: `yrueskoitzobtcqjmjwn` (São Paulo). **Não** usar wildcards genéricos além das entradas listadas abaixo.

Fonte de verdade no app: `lib/core/config/auth_redirect.dart` e override `SCT_AUTH_REDIRECT_URL` em `AppConfig`.

## Web

Cadastre no painel **Authentication → URL configuration → Redirect URLs** a origem **exata** onde o `build/web` é servido:

| Ambiente | URL exata |
|----------|-----------|
| Desenvolvimento local (servidor estático na porta padrão) | `http://localhost:8080` |
| Desenvolvimento local (porta alternativa usada na prova) | `http://127.0.0.1:8080` |

Sem override compilado, o app em web usa `Uri.base.origin` em tempo de execução — o redirect permitido deve **coincidir** com a origem do navegador. Com override não vazio, o valor compilado tem precedência também na Web.

**Site URL** no painel deve alinhar ao mesmo host usado na prova (ex.: `http://localhost:8080` para teste local servindo `build/web` já compilado).

## Android / iOS (deep links)

| Fluxo | URL exata |
|-------|-----------|
| Login OAuth / recovery | `com.projetonestor.transportlogistics://login-callback/` |
| Convite | `com.projetonestor.transportlogistics://invite` |

Registrar as mesmas strings em **Redirect URLs** e nos consoles nativos (Android App Links / iOS URL schemes) conforme `docs/auth-etapa-a-setup.md`.

## Override de compilação (opcional)

`--dart-define=SCT_AUTH_REDIRECT_URL=<url-exata>` substitui o retorno padrão em todas as plataformas, inclusive Web. Não altera um `build/web` já gerado sem recompilar.

## O que não fazer

- Não pedir `http://localhost:3000` se o app web for servido em outra porta — isso explica falhas de callback em provas anteriores.
- Não assumir que mudar `.env` ou defines **após** o build Android/Web altera o artefato existente.

## Conferência estática no checkpoint 387f704 (15/12/2026)

Resolver: `lib/core/config/auth_redirect.dart:10-21` (override, origem Web, URI nativa). AndroidManifest: linhas 33–34 e 42–43 (hosts login-callback e invite). iOS Info.plist: esquema correspondente; Apple fora da distribuição prioritária. `AppConfig` mantém autenticação e persistência independentes e padrão local. Essa conferência não comprova redirecionamento em navegador, entrega de link, configuração do painel ou inicialização de sessão. Nenhuma configuração alterada.
