# SCT — Documento de referência do projeto

> Gerado por reconhecimento técnico do código atual.  
> Fonte da verdade: código em `lib/`, `supabase/`, `test/` e `pubspec.yaml`.  
> Documentação legada (`README.md`, `ARCHITECTURE.md`, `docs/*`) foi cruzada, mas **não** prevalece sobre o código quando houver divergência.

**Pacote:** `transport_logistics` · **versão:** `2.0.0+1` · **SDK:** `^3.12.2`

---

## 1. Visão geral do sistema

### Problema que resolve

Gestão logística de transporte de passageiros (congregações) para assembleias e congressos: eventos, veículos, passagens/pagamentos, alocação por dia, paradas, check-in ida/volta e histórico operacional.

### Usuários (papéis no app)

| Papel (`UserRole`) | Papel típico | Evidência |
|---|---|---|
| `coordinator` | Coordenador do evento | `lib/domain/models.dart` |
| `coordinatorHelper` | Ajudante do coordenador | idem |
| `captain` | Capitão de ônibus | idem |
| `captainHelper` | Ajudante do capitão | idem |

### Fluxo geral de utilização (modo padrão = local)

1. Abrir o app → `WelcomePage` (`/`) — informar nome e escolher perfil.
2. Lista de eventos → `EventsPage` (`/events`).
3. Detalhe do evento → `EventDetailPage` (`/events/:id`) com abas condicionais por papel.
4. Operar: visão geral, ônibus/alocações, passageiros, passagens (financeiro), check-in, histórico, configurações.

### Plataformas

Pastas nativas presentes: `android/`, `ios/`, `web/`, `windows/`, `macos/`.  
`linux/` **ausente**.  
Objetivo multiplataforma declarado nas regras do projeto; **execução em todas as plataformas não foi verificada nesta tarefa**.

---

## 2. Arquitetura e tecnologias (como encontrada)

### Stack principal (`pubspec.yaml`)

| Área | Tecnologia |
|---|---|
| UI | Flutter + Material 3 |
| Estado | `flutter_riverpod` |
| Navegação | `go_router` |
| Persistência local | `shared_preferences` (+ `idb_shim` para comprovantes web) |
| Backend opcional | `supabase_flutter` |
| Fontes / i18n | `google_fonts`, `flutter_localizations`, `intl` |
| Mídia | `file_picker`, `image_picker`, `path_provider` |

### Camadas reais

```text
lib/
  app/          → TransportApp, GoRouter
  features/     → UI (welcome, events, event + tabs)
  domain/       → models.dart + interfaces de repositório
  data/         → LocalAppStore, seed, repositórios local/supabase
  core/         → config, tema, widgets, formatters, utils, receipts
```

Não há pasta dedicada de *use cases*. A maior parte das regras de negócio locais está em `LocalAppStore` (`lib/data/local_app_store.dart`) e em `DomainCalculations` (`lib/core/utils/domain_calculations.dart`).

### Gerenciamento de estado

- Provider central de UI: `localStoreProvider` (`ChangeNotifierProvider<LocalAppStore>` em `lib/data/providers.dart`).
- Leituras de telas: quase exclusivamente `ref.watch(localStoreProvider)`.
- Escritas: mistura — algumas usam `*RepositoryProvider` (allocations, passages, check-in, vehicles, events/settings); outras ainda chamam o store diretamente (auth welcome, CRUD de eventos em `EventFormPage`, histórico, overview).
- Tema: `themeModeProvider` (`lib/core/theme/theme_mode_provider.dart`).

### Navegação (`lib/app/router.dart`)

| Rota | Tela |
|---|---|
| `/` | `WelcomePage` |
| `/events` | `EventsPage` |
| `/events/:id` | `EventDetailPage` |

Redirect baseado em `localStoreProvider.user` (não em `AuthRepository`).

### Backend híbrido (importante)

| Modo | Condição | Comportamento |
|---|---|---|
| **Local (padrão)** | `SCT_BACKEND` ≠ `supabase` (default `local`) | Dados no aparelho via `LocalAppStore` |
| **Supabase** | `SCT_BACKEND=supabase` + URL/anon key + `Supabase.initialize` OK | Providers resolvem para `Supabase*Repository` |
| **Erro de config** | `SCT_BACKEND=supabase` sem credenciais/init | App bloqueia (sem fallback silencioso local) — `lib/app/app.dart` |

Evidência: `lib/core/config/app_config.dart`, `lib/core/config/backend_mode.dart`, `lib/main.dart`, `lib/domain/repositories/repositories_provider.dart`.

**Estado real de runtime padrão:** local-first. Camada Supabase existe no código e em migrations, mas a UI **não assina** streams `watch*` dos repositórios e continua centrada no `LocalAppStore`.

---

## 3. Mapa dos principais diretórios

| Caminho | Conteúdo |
|---|---|
| `lib/main.dart` | Bootstrap, init Supabase opcional, hydrate store |
| `lib/app/` | App shell + router |
| `lib/features/welcome/` | Entrada / “login” demo |
| `lib/features/events/` | Lista e formulário de eventos |
| `lib/features/event/` | Detalhe + abas + formulário de passagem |
| `lib/domain/models.dart` | Modelos e enums de domínio |
| `lib/domain/repositories/` | Contratos + providers de repositório |
| `lib/data/local_app_store.dart` | Persistência e regras locais |
| `lib/data/seed_data.dart` | Dados de demonstração |
| `lib/data/repositories/` | Implementações local e Supabase |
| `lib/core/config/` | Backend, Supabase client |
| `lib/core/theme/` | Tema, cores, spacing, responsive (helpers pouco usados) |
| `lib/core/services/receipt_storage_service.dart` | Comprovantes (implementação ativa) |
| `supabase/migrations/` | Schema, RLS, RPCs |
| `supabase/tests/` | Testes SQL (não executados nesta tarefa) |
| `test/` | Testes Flutter (não executados nesta tarefa) |
| `docs/` | Documentação (parcialmente desatualizada) |
| `.cursor/rules/sct-project.mdc` | Regras permanentes do Agent |

---

## 4. Módulos e funcionalidades — classificação

Legenda: **I** Implementada · **P** Parcial · **N** Não implementada · **?** Não foi possível confirmar

| # | Funcionalidade | Status | Onde (evidência) | Observação |
|---|---|---|---|---|
| 1 | Autenticação local por perfil (demo) | **I** | `welcome_page.dart`, `LocalAppStore.signIn` | Sem senha |
| 2 | Autenticação remota Supabase (email/senha) | **P** | `supabase_auth_repository.dart` | Sem UI de login; router não usa `authRepositoryProvider` |
| 3 | CRUD de eventos | **I** | `events_page.dart`, `event_form_page.dart`, store/repos | |
| 4 | Dias do evento derivados de datas | **I** | store / `create_transport_event` (SQL) | Sem tela dedicada de edição de dias |
| 5 | Veículos (capacidade física × local) | **I** | `vehicles_tab.dart`, `vehicle_sheet.dart` | |
| 6 | Paradas / pontos de embarque | **I** | `VehicleStop`, sheet, alocação, check-in | Parada obrigatória se o veículo tem stops |
| 7 | Passageiros (lista, filtros, validação) | **I** | `passengers_tab.dart`, `Passenger` | |
| 8 | Passagens (grupo pagador) | **I** | `passages_tab.dart`, `passage_form_page.dart` | Aba só se `canViewFinance` |
| 9 | Pagamentos PIX/espécie + registros | **I** | `PaymentRecord`, `addPayment` | |
| 10 | Comprovantes (arquivo/imagem) | **I** | `core/services/receipt_storage_service.dart`, UI passagens | Local: bytes no device; Supabase Storage em repo receipts |
| 11 | Alocação por dia e capacidade local | **I** | `LocalAppStore.allocate`, RPCs SQL | Capacidade **por dia** |
| 12 | Realocação entre veículos | **I** | `_relocateFlow`, `relocate` | |
| 13 | Desistência (vaga seca / substituto) | **I** (local) / **P** (Supabase) | `markDesisted` | Cliente Supabase não envia substituto ao RPC |
| 14 | Check-in ida (`OUTBOUND`) e volta (`RETURN`) | **I** | `check_in_tab.dart` | Reversão suportada |
| 15 | Toggle check-in capitão/ajudante | **I** | `settings_tab.dart`, flags no evento | |
| 16 | Dashboard / indicadores | **I** | `overview_tab.dart` | Financeiro oculto sem `canViewFinance` |
| 17 | Histórico de atividades | **I** | `history_tab.dart`, `ActivityEntry` | |
| 18 | Equipe do evento e permissões granulares (UI) | **P** | `settings_tab.dart`, `EventStaffMember` | Flags editáveis, mas **não** aplicadas ao `AppUser` logado |
| 19 | Restrição financeira a capitães/ajudantes | **I** (UI role) / **P** (flags staff) | `AppUser.canViewFinance` | Ver §6 |
| 20 | Responsável por menor/estudante | **I** | `needsResponsible`, formulário | |
| 21 | Isenção por idade na data do evento | **I** | `DomainCalculations` | |
| 22 | Persistência local com backup | **I** | SharedPreferences `sct_local_state_v2` (+ backup) | |
| 23 | Sync realtime multi-dispositivo na UI | **N** | `supabase_realtime.dart` só nos repos | UI não consome `watch*` |
| 24 | Convites / aceitar invitation (app) | **?** / **P** backend | RPCs em migration Phase 1 | Sem fluxo Flutter encontrado |
| 25 | Modo operacional “coordenador como capitão” | **N** | Citado em `docs/permissions.md` | Sem implementação em `lib/features` |
| 26 | Configuração de métodos de pagamento | **N** | — | Apenas enum fixo PIX/cash |
| 27 | Helpers `AppResponsive` / `ResponsiveCenter` | **N** (código morto) | `lib/core/theme/responsive.dart` | Sem imports em `lib/` |
| 28 | Export PDF/CSV | **N** | Citado em docs de permissões | Sem implementação no app |

---

## 5. Detalhamento por funcionalidade-chave

### 5.1 Autenticação e usuários

- **Usuário faz:** escolhe nome + papel na welcome; sai pela lista de eventos.
- **Implementação:** `WelcomePage` → `LocalAppStore.signIn` (não `AuthRepository`).
- **Capitão/ajudante:** `assignedVehicleId` pode ser preenchido automaticamente no demo.
- **Pendência:** `SupabaseAuthRepository` + `LocalAuthRepository` existem, mas a UI de entrada não os usa.

### 5.2 Eventos

- Campos: tema, tipo (`EventKind`), ciclo de vida, datas, diária (`dailyFareCents`), idade mínima (`minimumPayingAge`), prazos (passagem / lista preliminar / final), flags de check-in.
- Soft delete / arquivo quando há impacto financeiro (store + RPC `archive_transport_event` no SQL).
- **Impacto de exclusão no Supabase:** `describeDeletionImpact` zera `allocationCount`/`checkInCount` no cliente remoto (paridade incompleta).

### 5.3 Passageiros e passagens

- Passagem = grupo pagador (`PassageGroup`) + lista de `Passenger`.
- Categorias: adulto, estudante, menor, isento.
- Validação: documento, responsável (menor/estudante), revisão de idade para isentos.
- Dias individuais por passageiro (`dayIds`).

### 5.4 Veículos, capacidade, paradas, alocações

- Capacidade efetiva = `localCapacity` (≤ física).
- Ocupação contada só em alocações `active` **no mesmo `dayId`**.
- Paradas: `VehicleStop` com sequência; alocação exige `stopId` se houver paradas.
- Status de alocação: `active`, `desisted`, `relocated`.
- Realocação marca origem como `relocated` e cria nova ativa.

### 5.5 Pagamentos e comprovantes

- Métodos: `pix`, `cash`.
- Status financeiro: unpaid / partial / paid / overpaid / notApplicable (`DomainCalculations` + formatters).
- Comprovantes: serviço ativo em `lib/core/services/receipt_storage_service.dart`.
- Arquivo órfão: `lib/core/receipt_storage_service.dart` exporta stubs inexistentes (`_stub/_io/_web`) — **não usar** como API ativa.
- `LocalReceiptsRepository.uploadReceipt` retorna erro (comprovante via notas/paths na passagem).
- `SupabaseReceiptsRepository` faz upload Storage + URL assinada.

### 5.6 Check-in

- Direções: `OUTBOUND` (ida), `RETURN` (volta).
- Permissão: `AppUser.canCheckIn(event)`.
- Escopo visual: capitão/ajudante filtrados ao veículo atribuído (UI).
- Backend SQL reforça veículo atribuído + toggles (migrations `20261110…`).

### 5.7 Equipe e configurações

`SettingsTab`: equipe, edição de `canManageAllocations` / `canViewFinancial`, remoção de membro, toggles de check-in, tema, reset demo.  
**Gap:** permissões de staff não influenciam o usuário logado na sessão atual.

---

## 6. Regras de negócio identificadas no código

| Regra | Onde está aplicada |
|---|---|
| Capacidade por veículo **por dia** | `LocalAppStore.allocate` / `relocate`; SQL `allocate_passenger` |
| Passageiro só aloca em dias em que viaja | `allocate` checa `passenger.dayIds` |
| Uma alocação ativa por passageiro/dia | store + índice SQL |
| Parada obrigatória se veículo tem stops | `allocate` / `relocate` |
| Check-in separado ida/volta | `CheckInRecord.direction` |
| Diária × dias; isento = 0 | `DomainCalculations.calculatePassengerDueCents` |
| Idade/isenção na **data do evento** | `calculateAgeOnDate`, `isExemptByAge` |
| Financeiro só coordinator + coordinatorHelper (UI) | `AppUser.canViewFinance` |
| Só coordinator gerencia evento/config | `canManageEvent` |
| Operações de alocação: coordinator + helper | `canEditOperations` |
| Check-in de capitão/ajudante depende de flags do evento | `canCheckIn` |
| Menor/estudante exige responsável | `Passenger.needsResponsible` |
| Desistência reduz expectativa financeira (local) | lógica de due/finance no store |
| Soft archive se há financeiro/check-ins | delete event no store / SQL archive |

### Diferenças relevantes: implementado vs regras desejadas / docs

| Tema | Código atual | Docs / regra desejada |
|---|---|---|
| Permissões granulares por staff | UI edita; sessão usa só `UserRole` | Matriz granular em `docs/permissions.md` |
| Ajudante coordenador financeiro | Sempre `canViewFinance == true` | Docs: “se concedido” |
| Capitão vê outros ônibus | UI lista todos (operação); filtro forte no próprio veículo para ações | Docs: outros só leitura (parcialmente alinhado na prática de edição) |
| RLS financeiro | Presente no SQL | Alinha com regra de bloqueio a capitães **no backend** |
| UI em modo Supabase | Leituras ainda no `LocalAppStore` | `ARCHITECTURE.md` assume Postgres como verdade única na prática do cliente |
| “Modo operacional do veículo” | Não encontrado | Citado em `docs/permissions.md` |
| README “Sem Supabase” | `supabase_flutter` presente + dual repos | README/`SETUP.md` desatualizados |

---

## 7. Permissões e níveis de acesso (app Flutter)

Base: getters em `AppUser` (`lib/domain/models.dart`).

| Capacidade | Coordinator | Coord. Helper | Captain | Captain Helper |
|---|---|---|---|---|
| Ver financeiro / aba Passagens | Sim | Sim | Não | Não |
| Criar/editar/excluir evento / Configurações | Sim | Não | Não | Não |
| Alocar / realocar / desistir / editar veículos* | Sim | Sim | Não* | Não* |
| Check-in | Sim | Sim | Se flag | Se flag |
| Ver lista de passageiros | Sim | Sim | Sim (filtro veículo) | Sim (filtro veículo) |

\* Capitães não têm `canEditOperations`; menus de alocação ficam restritos.

`EventStaffMember.canViewFinancial` / `canManageAllocations`: persistidos via settings/repos, **sem enforcement** na navegação atual.

---

## 8. Fluxos principais

### Fluxo A — Demo local (caminho padrão)

```text
Welcome (nome+papel) → Events → EventDetail
  ├─ Visão geral (métricas)
  ├─ Ônibus (dia → alocar/realocar/desistir/paradas)
  ├─ Passageiros
  ├─ Passagens (+ pagamentos/comprovantes) [só financeiro]
  ├─ Check-in (ida/volta)
  ├─ Histórico
  └─ Configurações [só coordenador]
```

### Fluxo B — Passagem

```text
FAB/Passagens → PassageFormPage → create/update via PassagesRepository
  → LocalAppStore (modo local) ou RPCs create/update_passage_group (Supabase)
```

### Fluxo C — Alocação

```text
Ônibus (dia) → selecionar passageiro (+parada) → AllocationsRepository.allocate
  → valida capacidade do dia + stop
```

### Fluxo D — Check-in

```text
Check-in → dia/veículo → OUTBOUND|RETURN → CheckInRepository.performCheckIn / revertCheckIn
```

---

## 9. Estratégia de persistência

### Local (ativo por padrão)

- Blob JSON em SharedPreferences: chave `sct_local_state_v2` (+ `_backup`).
- Conteúdo: user, events, days, vehicles, passengers, allocations, passages, checkIns, people, activity.
- **Não persistido:** mapa `_eventStaff` (equipe em memória; recriada/default).
- Seed aplicado no construtor; `hydrate()` sobrepõe estado salvo.
- Comprovantes: arquivos locais / IndexedDB web via `ReceiptStorageService` (services).

### Remoto (opt-in)

- PostgreSQL via Supabase: tabelas + RLS + RPCs + Storage `payment-receipts`.
- Migrations:  
  - `supabase/migrations/20261009160000_initial_schema.sql`  
  - `supabase/migrations/20261013160000_phase1_auth_invitations.sql`  
  - `supabase/migrations/20261110000000_stops_and_captain_restrictions.sql`
- Realtime: `SupabaseRealtimeHub` nos `watch*` dos repos Supabase — **não ligado às telas**.

### Repositórios

| Domínio | Local | Supabase |
|---|---|---|
| Auth | `LocalAuthRepository` | `SupabaseAuthRepository` |
| Events | `LocalEventsRepository` | `SupabaseEventsRepository` |
| Vehicles | `LocalVehiclesRepository` | `SupabaseVehiclesRepository` |
| Passengers | `LocalPassengersRepository` | `SupabasePassengersRepository` |
| Passages | `LocalPassagesRepository` | `SupabasePassagesRepository` |
| Allocations | `LocalAllocationsRepository` | `SupabaseAllocationsRepository` |
| Check-in | `LocalCheckInRepository` | `SupabaseCheckInRepository` |
| Receipts | `LocalReceiptsRepository` (limitado) | `SupabaseReceiptsRepository` |

---

## 10. Interface e UX (levantamento)

### Telas

- Welcome, Events, EventForm, EventDetail (7 abas dinâmicas), PassageForm, VehicleSheet (modal).

### Identidade visual

- Temas claro/escuro: `AppTheme` / `AppColors` / Google Fonts.
- Toggle de tema em welcome, events, detail, settings.
- `DemoBanner` indica modo local.

### Responsividade

- Ad hoc: `MediaQuery`, breakpoints em `AppSpacing`, `LayoutBuilder` no overview.
- Helpers em `responsive.dart` **não utilizados**.

### Componentes compartilhados

- `lib/core/widgets/ui_bits.dart`, `demo_banner.dart`, `receipt_view_modal.dart`.

---

## 11. Qualidade, testes e pendências comprovadas

### Testes existentes (não executados nesta tarefa)

| Arquivo | Foco aparente |
|---|---|
| `test/unit/domain_calculations_test.dart` | Idade, isenção, valores |
| `test/unit/local_store_test.dart` | Store: check-in, desistência, finanças, stops, persistência |
| `test/unit/supabase_integration_test.dart` | **Sem DB real** — mappers/erros/modo local |
| `test/unit/new_multiplatform_features_test.dart` | Formatters, substituto, receipts |
| `test/widget/passage_form_test.dart` | Formulário de passagem |
| `test/widget/redesign_responsive_theme_test.dart` | Tema e overflow |
| `test/widget_test.dart` | Smoke welcome→events |
| `supabase/tests/database_security_test.sql` | Convites/RLS Phase 1 |
| `supabase/tests/backend_security_integrity_test.sql` | Capacidade, stops, check-in capitão |

### Pendências / inconsistências relevantes (com evidência)

1. **UI store-centric vs repos híbridos** — leituras em `localStoreProvider`; risco alto se `SCT_BACKEND=supabase` sem sincronizar o store (`lib/features/**`).
2. **Auth remota sem tela** — `SupabaseAuthRepository` sem uso na welcome/router.
3. **Permissões de staff não aplicadas à sessão** — `SettingsTab` vs `AppUser`.
4. **Paridade local/Supabase incompleta** — substituto em `markDesisted`; `describeDeletionImpact`; paths de recibo em create/addPayment remoto; `assignVehicleStaff` local omite user ids.
5. **Dois `ReceiptStorageService`** — ativo em `core/services/`; abstrato quebrado em `core/receipt_storage_service.dart`.
6. **Documentação desatualizada** — `README.md` / `SETUP.md` (“sem Supabase”) vs `pubspec` e dual backend; `CHANGELOG` menciona badge realtime ausente.
7. **Filtro “Pend. pagamento” / chip financeiro** em `passengers_tab.dart` parcialmente visível mesmo quando valores são ocultados.
8. **Equipe do evento não persistida no blob local** — `_eventStaff` só em memória.
9. **Convites / congregações** — SQL + docs; sem fluxo Flutter encontrado.
10. **`AppResponsive` morto** — `lib/core/theme/responsive.dart`.

### Funcionalidades sem testes dedicados óbvios

- Fluxo completo Supabase E2E no Flutter.
- Settings/equipe/permissions UI.
- Welcome auth remota.
- Navegação por papel (widget tests de gating).

---

## 12. Arquivos importantes para futuras alterações

| Objetivo | Arquivos |
|---|---|
| Regras de domínio / modelos | `lib/domain/models.dart` |
| Cálculos financeiros/idade | `lib/core/utils/domain_calculations.dart` |
| Lógica local central | `lib/data/local_app_store.dart` |
| Troca local/remoto | `lib/domain/repositories/repositories_provider.dart`, `lib/core/config/app_config.dart` |
| Telas do evento | `lib/features/event/**` |
| Alocações/UI ônibus | `lib/features/event/tabs/vehicles_tab.dart` |
| Check-in | `lib/features/event/tabs/check_in_tab.dart` |
| Passagens/pagamentos | `lib/features/event/tabs/passages_tab.dart`, `passage_form_page.dart` |
| Tema | `lib/core/theme/app_theme.dart`, `app_colors.dart` |
| Schema/RLS/RPC | `supabase/migrations/*.sql` |
| Regras do Agent | `.cursor/rules/sct-project.mdc` |

---

## 13. Contagem resumida da classificação

Com base na tabela da seção 4 (28 itens analisados):

| Classificação | Quantidade (aprox.) |
|---|---|
| Implementada | 18 |
| Parcialmente implementada | 5 |
| Não implementada | 4 |
| Não foi possível confirmar / híbrido doc-only | 1+ |

> Números são do inventário desta referência; subitens de backend SQL (convites etc.) elevam o conjunto “parcial / não confirmado no app”.

---

## 14. Como usar este documento

- Preferir este arquivo + código atual a `README.md` / `ARCHITECTURE.md` quando houver conflito.
- Antes de qualquer feature: confirmar se o caminho afetado é **local**, **Supabase** ou **ambos**.
- Não assumir que providers Supabase alimentam a UI até que leituras deixem de depender só do `LocalAppStore`.
- Respeitar `.cursor/rules/sct-project.mdc` (dados, papéis, git, Supabase remoto, escopo).

---

*Documento criado apenas para referência do Agent. Nenhuma alteração de código de produto foi feita neste reconhecimento.*
