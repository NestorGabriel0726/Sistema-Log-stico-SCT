# R6.12 — URLs exatas de callback Auth (São Paulo)

Projeto: `yrueskoitzobtcqjmjwn` (São Paulo). **Não** usar wildcards genéricos além das entradas listadas abaixo.

Fonte de verdade no app: `lib/core/config/auth_redirect.dart` e override `SCT_AUTH_REDIRECT_URL` em `AppConfig`.

## Web

Cadastre no painel **Authentication → URL configuration → Redirect URLs** a origem **exata** onde o `build/web` é servido:

| Ambiente | URL exata |
|----------|-----------|
| Desenvolvimento local (servidor estático na porta padrão) | `http://localhost:8080` |
| Desenvolvimento local (porta alternativa usada na prova) | `http://127.0.0.1:8080` |

O app em web usa `Uri.base.origin` em tempo de execução — o redirect permitido deve **coincidir** com a origem do navegador, não com um valor compilado no artefato.

**Site URL** no painel deve alinhar ao mesmo host usado na prova (ex.: `http://localhost:8080` para teste local servindo `build/web` já compilado).

## Android / iOS (deep links)

| Fluxo | URL exata |
|-------|-----------|
| Login OAuth / recovery | `com.projeto_nestor.transport_logistics://login-callback/` |
| Convite | `com.projeto_nestor.transport_logistics://invite` |

Registrar as mesmas strings em **Redirect URLs** e nos consoles nativos (Android App Links / iOS URL schemes) conforme `docs/auth-etapa-a-setup.md`.

## Override de compilação (opcional)

`--dart-define=SCT_AUTH_REDIRECT_URL=<url-exata>` substitui o deep link padrão em mobile/desktop. Não altera um `build/web` já gerado sem recompilar.

## O que não fazer

- Não pedir `http://localhost:3000` se o app web for servido em outra porta — isso explica falhas de callback em provas anteriores.
- Não assumir que mudar `.env` ou defines **após** o build Android/Web altera o artefato existente.