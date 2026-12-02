# SCT — Documento de referência do projeto

> Atualizado com base no código real em `lib/`, `supabase/`, `test/` e `pubspec.yaml` (pós-Etapas A–F e Fase 1 de saneamento estrutural/segurança).
> Fonte da verdade: código-fonte e migrations versionadas.

**Pacote:** `transport_logistics` · **versão:** `2.0.0+1` · **SDK:** `^3.12.2`

---

## 1. Visão geral do sistema

### Problema que resolve
Gestão logística de transporte de passageiros (congregações / ambientes SCT) para assembleias e congressos: eventos, dias do evento, veículos, horários de saída por veículo/dia, paradas, passagens/pagamentos com rateio por passageiro/dia, comprovantes, alocação por dia, check-in/check-out ida e volta (comparecimento e ausência), exportação PDF/DOCX e histórico operacional.

### Papéis e autorização
- **Nível de Ambiente (`EnvironmentRole` / `member_role`):** `ADMIN` (administrador do ambiente SCT) e `MEMBER` (membro inicial view-only).
- **Nível de Evento (`EventAccessRole` / `invitation_role` em `access_assignments`):**
  - `COORDINATOR` — administra eventos sob sua responsabilidade e delega subordinados apenas nesses eventos.
  - `COORDINATOR_HELPER` — **leitura financeira e de comprovantes sempre ativa**, sem escrita financeira (`manage_payments` bloqueado), mais **10 permissões operacionais configuráveis** (allowlist fechada).
  - `BUS_CAPTAIN` — listas de passageiros, exportação sem financeiro e check-in/check-out restritos aos veículos explicitamente vinculados em `access_assignment_vehicles`.
  - `CAPTAIN_HELPER` — apoio ao capitão no veículo vinculado, com flags independentes `check_in_authorized` e `check_out_authorized` (padrão `false`) e sujeito ao toggle `helper_checkin_enabled` do evento.
- **Modo Local / Demo (`UserRole`):** `coordinator`, `coordinatorHelper`, `captain`, `captainHelper` em `WelcomePage`.

### Plataformas
Pastas nativas presentes: `android/`, `ios/`, `web/`, `windows/`, `macos/`. (`linux/` ausente.)

---

## 2. Arquitetura e tecnologias

| Área | Tecnologia |
| :--- | :--- |
| UI | Flutter + Material 3 (temas claro e escuro) |
| Estado | `flutter_riverpod` (`localStoreProvider`, `identitySessionProvider`, `authorizationProviders`) |
| Navegação | `go_router` (`lib/app/router.dart`) |
| Persistência local | `shared_preferences` (`sct_local_state_v3` + backup) e `idb_shim` / arquivos locais (`ReceiptStorageService`) |
| Backend / Auth remoto | `supabase_flutter` (PostgreSQL 17, RLS, RPCs `SECURITY DEFINER`, Storage privado, Realtime) |
| Exportação | `pdf`, `printing`, `archive` (PDF e DOCX) |
| Mídia / i18n | `file_picker`, `image_picker`, `path_provider`, `google_fonts`, `flutter_localizations`, `intl` |

### Separação obrigatória: Autenticação × Backend Operacional
- `SCT_AUTH_MODE` (`local` padrão | `supabase`) e `SCT_BACKEND` (`local` padrão | `supabase`) são **independentes** (`lib/core/config/app_config.dart`).
- Habilitar `SCT_AUTH_MODE=supabase` ativa o fluxo completo de identidade (`LoginPage`, `RegisterPage`, `ForgotPasswordPage`, `CreateEnvironmentPage`, `EnvironmentHubPage`, `EnvironmentInvitesPage`, `InviteLandingPage`, `GlobalAccessPanelPage`), mantendo o painel operacional em `LocalAppStore` até que a integração operacional remota seja concluída.
- Se `SCT_BACKEND=supabase` ou `SCT_AUTH_MODE=supabase` for solicitado sem credenciais ou com erro de inicialização, o app bloqueia explicitamente (fail-closed, sem fallback silencioso).

---

## 3. Mapa dos principais diretórios

| Caminho | Conteúdo |
| :--- | :--- |
| `lib/app/` | `TransportApp`, `GoRouter` (rotas demo, auth, hub de ambientes, convites, painel global de acesso, eventos) |
| `lib/core/config/` | `AppConfig`, `AuthMode`, `BackendMode`, `resolveAuthRedirectUrl`, `SupabaseInitializer` |
| `lib/core/utils/` | `DomainCalculations`, `AllocationFinancialGate`, `PaymentAllocationBuilder`, `CivilDate` |
| `lib/core/services/receipt_storage_service.dart` | Armazenamento local/web (IndexedDB) de comprovantes |
| `lib/domain/models.dart` | Modelos de domínio (`TransportEvent`, `Vehicle`, `VehicleDaySchedule`, `Passenger`, `PassengerDomain`, `PassageGroup`, `PaymentRecord`, `PaymentAllocation`, `Allocation`, `CheckInRecord`, `CheckInOutcome`) |
| `lib/domain/authorization/` | `PermissionResolver`, `OperationalAuthorizationBridge`, `VehicleCheckAuthorization`, `SctPermission`, modelos de `AccessAssignment` |
| `lib/domain/identity_models.dart` | `AuthAccount`, `EnvironmentMembership`, `EnvironmentInvitation`, `IdentitySession` |
| `lib/data/local_app_store.dart` | Persistência local (`sct_local_state_v3`) e regras operacionais/financeiras locais |
| `lib/data/repositories/` | Implementações locais, em memória e Supabase (`supabase_mappers.dart`, `supabase_*_repository.dart`) |
| `lib/features/auth/` | Telas completas de autenticação, criação de ambiente, convites e painel global de acesso |
| `lib/features/events/` & `lib/features/event/` | Telas operacionais, abas, exportação PDF/DOCX (`export/`) e widgets |
| `supabase/migrations/` | 17 migrations SQL versionadas (`20261009160000` a `20261201120100`) |
| `supabase/tests/` | Suíte de testes SQL de segurança, autorização e compatibilidade (Etapas A–F + Fase 1) |

---

## 4. Regras de negócio canônicas

1. **Capacidade por veículo e por dia:** controlada individualmente por `(vehicle_id, event_day_id)` em `local_capacity`.
2. **COLO vs. MENOR (local e SQL):**
   - `COLO` **não ocupa assento**, continua sendo passageiro transportado, aparece em listas e possui check-in/check-out.
   - `COLO` só é isento financeiramente quando sua idade civil na **data inicial do evento** é estritamente menor que `minimum_paying_age`; sem nascimento ou com idade ≥ `minimum_paying_age`, paga normalmente.
   - `MINOR` sempre **paga e ocupa assento**.
   - `EXEMPT` no SQL é legado depreciado: mantido apenas para leitura explícita histórica, bloqueado para novos cadastros (`DEPRECATED_CATEGORY_EXEMPT`) e nunca convertido automaticamente para `COLO`.
3. **Check-in / Check-out:**
   - Direção (`OUTBOUND` / `RETURN`) é ortogonal à operação (`perform_checkin` / `perform_checkout`).
   - Desfecho (`CheckInOutcome.attended` / `CheckInOutcome.absent`, SQL `ATTENDED` / `ABSENT`) é independente por trecho; ausência de registro = pendente.
   - `CAPTAIN_HELPER` respeita flags independentes (`check_in_authorized` / `check_out_authorized`, padrão `false`) e o toggle `helper_checkin_enabled` do evento (bloqueio efetivo no servidor).
4. **Integridade financeira e isolamento:**
   - Todos os valores monetários em centavos inteiros (`INTEGER`, nunca `double`).
   - `PaymentRecord.amountCents` é a receita contabilizada uma única vez; `PaymentAllocation` apenas destina parcelas a passageiro/dia sem duplicar receita.
   - Substituição de passageiro não duplica pagamentos e preserva histórico financeiro.
   - Ajudante do Coordenador sempre visualiza dados financeiros e comprovantes, **sem** permissão de escrita financeira (`manage_payments`).
   - Capitães, ajudantes de capitão e membros básicos não acessam dados financeiros nem comprovantes.

---

## 5. Infraestrutura Supabase e Cadeia de Migrations

- **Projeto oficial provisionado (vazio intencionalmente):** `Sistema Coordenado de Transporte (SP)`, ref `<PROJECT_REF>`, região `sa-east-1` (São Paulo), PostgreSQL `17.12`, plano `Free`, `0` migrations aplicadas até aprovação da validação em PostgreSQL local.
- **Cadeia completa de 17 migrations em `supabase/migrations/`:**
  - Base e operacional inicial (`20261009160000`, `20261013160000`, `20261110000000` com assinatura de `assign_vehicle_staff` corrigida para 6 UUIDs).
  - Etapas A–F (`20261129000000` a `20261130180000`): criação de ambiente, convites com `token_hash` SHA-256, `access_assignments`, vínculo conta↔veículo, hidratação do painel global, separação direção/operação, marcador de modelo e endurecimento `SET search_path = ''`.
  - **Fase 1 (`20261201120000` e `20261201120100`):** enum `COLO` e `check_in_outcome`, remoção de sobrecargas órfãs de 2 args, 3 views com `security_invoker = true`, proteção de `profiles`, `audit_logs`, `events`, `people`, `default ACLs`, revogação de `rls_auto_enable()`, correção do bloqueio `CHECKIN_DISABLED_FOR_HELPER`, `set_checkin_outcome`, `update_allocation_stop`, allowlist fechada em `set_access_assignment_permission`/`assign_event_access` e policies seguras de Storage/`payment_receipts`.

---

## 6. Pendências conhecidas (próximas fases)

1. **Validação em PostgreSQL 17 local:** aplicar as 17 migrations em banco limpo (`supabase db reset` / `psql`) e executar toda a suíte `supabase/tests/*.sql`, incluindo `fase1_security_compatibility_test.sql`.
2. **Paridade remota de entidades ainda exclusivas do `LocalAppStore`:** `VehicleDaySchedule`, `PaymentAllocation`, `PaymentPayer`, `registrationDate`, `paymentDate`, gate financeiro por dia, substituição atômica sem duplicar pagamento e inclusão/remoção individual de passageiros/COLO (detalhado em `docs/database.md`).
3. **Migração da UI operacional:** substituir leituras diretas de `localStoreProvider` nas telas operacionais por repositórios + Realtime filtrado por evento e conectar `ReceiptsRepository` na UI.
4. **Prontidão de produção:** configurar Custom SMTP, Redirect URLs e Google OAuth no Dashboard, migrar para plano Pro (+ PITR conforme criticidade financeira) e backup externo dos objetos do Storage.
