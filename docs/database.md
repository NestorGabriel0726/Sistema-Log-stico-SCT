# Modelo de Dados e Banco de Dados (docs/database.md)

Este documento descreve o modelo relacional PostgreSQL (Supabase) do Sistema Logístico SCT, o estado após a **Fase 1 de saneamento estrutural/segurança** e o inventário técnico das entidades locais planejadas para a próxima fase.

---

## 1. Diagrama Entidade-Relacionamento (Mermaid)

```mermaid
erDiagram
    CONGREGATIONS ||--o{ CONGREGATION_MEMBERS : possui
    CONGREGATIONS ||--o{ PEOPLE : mantem
    CONGREGATIONS ||--o{ EVENTS : organiza
    CONGREGATIONS ||--o{ ACCESS_ASSIGNMENTS : delega
    CONGREGATIONS ||--o{ AUDIT_LOGS : audita
    PROFILES ||--o{ CONGREGATION_MEMBERS : pertence
    PROFILES ||--o{ ACCESS_ASSIGNMENTS : recebe
    PROFILES ||--o{ NOTIFICATIONS : recebe

    EVENTS ||--o{ EVENT_DAYS : divide
    EVENTS ||--o{ VEHICLES : disponibiliza
    EVENTS ||--o{ EVENT_PASSENGERS : inscreve
    EVENTS ||--o{ PASSAGES : registra
    EVENTS ||--o{ AUDIT_LOGS : audita

    VEHICLES ||--o{ VEHICLE_STOPS : possui
    ACCESS_ASSIGNMENTS ||--o{ ACCESS_ASSIGNMENT_EVENTS : cobre
    ACCESS_ASSIGNMENTS ||--o{ ACCESS_ASSIGNMENT_PERMISSIONS : concede
    ACCESS_ASSIGNMENTS ||--o{ ACCESS_ASSIGNMENT_VEHICLES : autoriza

    PEOPLE ||--o{ EVENT_PASSENGERS : snapshot
    PEOPLE ||--o{ PASSAGES : compra

    EVENT_PASSENGERS ||--o{ PASSENGER_DAYS : viaja
    EVENT_PASSENGERS ||--o{ PASSAGE_PASSENGERS : agrupa
    EVENT_DAYS ||--o{ PASSENGER_DAYS : data

    PASSENGER_DAYS ||--o{ PASSENGER_ALLOCATIONS : assenta
    VEHICLES ||--o{ PASSENGER_ALLOCATIONS : transporta
    VEHICLE_STOPS ||--o{ PASSENGER_ALLOCATIONS : embarca

    PASSENGER_ALLOCATIONS ||--o{ CHECK_INS : confirma

    PASSAGES ||--o{ PASSAGE_PASSENGERS : contem
    PASSAGES ||--o{ PAYMENTS : recebe
    PAYMENTS ||--o{ PAYMENT_RECEIPTS : anexa
```

---

## 2. Entidades, Enums e Views (Schema pós-Fase 1)

### Identidade, Ambientes e Autorização (Etapas A–F)
- **`profiles`**: dados mínimos da conta sincronizados a partir de `auth.users`. Leitura direta por RLS restrita estritamente ao próprio usuário (`id = auth.uid()`). Listagem administrativa ocorre apenas via `list_environment_members`.
- **`congregations` & `congregation_members`**: isolamento multi-ambiente (`ADMIN` / `MEMBER`).
- **`invitations`**: convites de ambiente com `invite_kind = 'ENVIRONMENT_MEMBERSHIP'` e `token_hash` (SHA-256).
- **`access_assignments`** + **`access_assignment_events`**, **`access_assignment_permissions`**, **`access_assignment_vehicles`**: fonte de verdade de autorização granular por ambiente, evento e veículo. Exclusão física bloqueada por trigger (`trg_preserve_access_assignment_history`); revogação via `revoked_at`.
- **`event_staff` & `event_staff_permissions`**: mantidos apenas como legado de leitura para ambientes que ainda não ingressaram no modelo `access_assignments`.

### Domínio Operacional e Financeiro
- **`people`**: cadastro mestre de pessoas (inclui CPF/RG/nascimento). Acesso restrito a administradores, coordenadores e ajudantes com permissão de passagens (`can_manage_congregation_people`).
- **`events` & `event_days`**: configuração do evento, diária em centavos inteiros (`daily_fare_cents`), `minimum_paying_age`, prazos e flags `captain_checkin_enabled` / `helper_checkin_enabled`.
- **`vehicles` & `vehicle_stops`**: capacidades física e local, paradas ordenadas e designação operacional informativa (`operational_captain_person_id`, `operational_captain_name`, `operational_helper_person_id`, `operational_helper_name` — não concede permissão de conta).
- **`event_passengers`**: snapshots históricos, `responsible_person_id` e enum `passenger_category`:
  - `ADULT`, `STUDENT`, `MINOR` — sempre pagam e ocupam assento.
  - `COLO` — adicionado em `20261201120000`; não ocupa assento; só é isento quando idade na `events.start_date` é estritamente menor que `minimum_paying_age` (`public.is_colo_fare_exempt`, `public.is_paying_passenger`, `public.passenger_occupies_seat`).
  - `EXEMPT` — **legado depreciado**, mantido apenas para interpretação explícita de registros antigos; bloqueado em novos cadastros (`DEPRECATED_CATEGORY_EXEMPT`) e nunca convertido automaticamente para `COLO`.
- **`passages`, `passage_passengers`, `payments`, `payment_receipts`**: valores em centavos inteiros (`INTEGER`, sem ponto flutuante). Comprovantes armazenados no bucket privado `payment-receipts` (quando provisionado).
- **`passenger_allocations`**: alocação única ativa por `passenger_day_id` (`idx_unique_active_passenger_day_allocation`). Atualização de parada via RPC atômica `update_allocation_stop`.
- **`check_ins`**: único por `(passenger_allocation_id, trip_direction)` com `outcome` (`check_in_outcome`: `ATTENDED` | `ABSENT`), mantendo ortogonalidade entre direção (`OUTBOUND` / `RETURN`) e operação (`perform_checkin` / `set_checkin_outcome` / `revert_checkin`).
- **`audit_logs`**: possui `congregation_id` e `event_id`, trigger `trg_fill_audit_log_congregation` para preencher `congregation_id` a partir de `event_id` e RLS estrita sem exposição global de `event_id IS NULL`.

### Views Analíticas e Operacionais (todas com `security_invoker = true`)
- **`public.passage_financial_summary`**: calcula esperado, pago, saldo e status financeiro usando `is_paying_passenger(...)`. Por usar `security_invoker = true`, aplica automaticamente a RLS de `passages`/`payments` (retorna 0 linhas para capitães e membros básicos).
- **`public.vehicle_daily_capacity_summary`**: calcula vagas ocupadas (`active_allocations_count`) contando apenas `passenger_occupies_seat(ep.category)`, além de `total_people_count` e `colo_allocations_count`.
- **`public.passenger_operational_list`**: lista operacional sem colunas financeiras, expondo `outbound_checkin_done`, `return_checkin_done`, `outbound_outcome` e `return_outcome`.

---

## 3. Inventário Técnico — Entidades Locais Ainda Sem Representação SQL Equivalente (Seção 18)

As estruturas abaixo existem no modelo Dart (`lib/domain/models.dart`, `lib/core/utils/allocation_financial_gate.dart` e `lib/data/local_app_store.dart`), mas **não possuem ainda tabelas ou RPCs remotas equivalentes** (escopo planejado para a Fase 2/3 de paridade operacional):

| Entidade / Regra Local | Origem Dart | Modelagem SQL Planejada (Tabelas, Relacionamentos e Restrições) |
| :--- | :--- | :--- |
| **`VehicleDaySchedule`** (horário de saída por veículo/dia) | `VehicleDaySchedule` (`vehicleId`, `dayId`, `departureMinutes` 0–1439) | Tabela `public.vehicle_day_schedules (id, vehicle_id FK → vehicles, event_day_id FK → event_days, departure_minutes SMALLINT CHECK (0..1439))` com `UNIQUE (vehicle_id, event_day_id)` e validação de que veículo e dia pertencem ao mesmo `event_id`. |
| **`PaymentAllocation`** (rateio por passageiro/dia sem duplicar receita) | `PaymentAllocation` (`passengerId`, `passengerNameSnapshot`, `dayId`, `eventDate`, `amountCents`) | Tabela `public.payment_allocations (id, payment_id FK → payments ON DELETE CASCADE, event_passenger_id FK → event_passengers, event_day_id FK → event_days, passenger_name_snapshot TEXT, event_date DATE, amount_cents INTEGER CHECK (amount_cents >= 0))`, `UNIQUE (payment_id, event_passenger_id, event_day_id)` + trigger/RPC garantindo `SUM(amount_cents) <= payments.amount_cents` e distinguindo legado (`allocations_mode = 'LEGACY_UNKNOWN'`) de explícito (`'EXPLICIT'`). **`payments.amount_cents` permanece a única fonte de receita contabilizada.** |
| **`PaymentPayer` / Pagador e Data de Pagamento** | `PaymentRecord.paymentDate` (`CivilDate?`), `payerId`, `payerNameSnapshot` | Colunas em `public.payments`: `payment_date DATE` (data civil de negócio, distinta de `paid_at`/`created_at`), `payer_person_id UUID REFERENCES public.people(id) ON DELETE SET NULL`, `payer_name_snapshot TEXT`. |
| **Data de Registro da Passagem** | `PassageGroup.registrationDate` (`CivilDate?`) | Coluna `registration_date DATE` em `public.passages` (independente de `created_at`) para classificação exata de prazo (`isAfterPassageDeadline`). |
| **Gate Financeiro por Dia (Alocação/Realocação)** | `AllocationFinancialGate` (`allocation_financial_gate.dart`) | RPCs atômicas `allocate_passenger` / `relocate_passenger` / `relocate_allocation_group` verificando quitação explícita por `(event_passenger_id, event_day_id)` em `payment_allocations` (com isenção automática apenas para `COLO` qualificado por idade) antes de criar alocação ativa. |
| **Substituição de Passageiro sem Duplicar Pagamento** | `LocalAppStore.markDesisted` com `substitute` e grupo responsável + COLOs | RPC atômica `mark_passenger_desisted_with_substitute` / `mark_group_desisted`: marca desistência com `FOR UPDATE`, valida gate financeiro do substituto (sem criar novo pagamento nem duplicar receita esperada), e vincula `replacement_passenger_id` + histórico em `audit_logs`. |
| **Inclusão Individual de Passageiro / COLO (com ou sem pagamento)** | `addPassenger` e `addPassengerAndPayment` | RPCs atômicas `add_passenger_to_passage` (ex.: inclusão de `COLO` vinculado a responsável na mesma passagem e subconjunto de dias `colo_days ⊆ resp_days`, sem gerar `PaymentRecord`) e `add_passenger_with_payment` (inserindo passageiro + `payments` + `payment_allocations` em transação única). |
| **Remoção Individual Segura de Passageiro e Exclusão Segura de Passagem** | `removePassengerFromPassage` e `deletePassage` | RPCs atômicas validando ausência de alocações/check-ins ativos, preservando/auditando integridade financeira e retornando lista de `storage_path` órfãos para limpeza controlada após commit. |
| **Vínculo COLO → Passageiro Responsável na Mesma Passagem** | `Passenger.responsiblePassengerId` | Avaliar coluna `responsible_event_passenger_id UUID REFERENCES public.event_passengers(id) ON DELETE SET NULL` em `event_passengers` (além de `responsible_person_id`) com constraint/trigger garantindo mesma passagem, não auto-referência, responsável não-COLO e `colo_days ⊆ responsible_days`. |

> **Nota sobre `CheckInOutcome.absent`:** já recebeu representação SQL completa na **Fase 1** (`public.check_in_outcome` + `public.check_ins.outcome` + RPC `public.set_checkin_outcome`).

---

## 4. Plano de Atomicidade e Concorrência (Seção 19)

| Operação | Estado Atual (pós-Fase 1) | Evolução Necessária na Próxima Fase |
| :--- | :--- | :--- |
| **Alocação / Realocação** | `allocate_passenger` e `relocate_passenger` usam `FOR UPDATE` em veículos (ordem determinística de UUID na realocação), respeitam `COLO` sem assento e índice único parcial ativo. | Incorporar `AllocationFinancialGate` no servidor + suporte atômico a grupo (`responsável + COLOs`) em transação única. |
| **Alteração de Parada** | **Atômica na Fase 1** via `public.update_allocation_stop` (`FOR UPDATE` na alocação + validação de veículo/evento/permissão + `audit_logs`). | Manter uso exclusivo via RPC (sem policy ampla de `UPDATE` em `passenger_allocations`). |
| **Check-in / Check-out / Ausência** | **Atômica na Fase 1** via `set_checkin_outcome`, `perform_checkin` e `revert_checkin` (`FOR UPDATE` na alocação + flags de evento/veículo + `audit_logs`). | Adicionar fila offline-first idempotente no cliente para áreas sem sinal. |
| **Pagamentos e Comprovantes** | `record_payment` e `create_passage_group` transacionais para receita única (`amount_cents`); upload de comprovante remove arquivo órfão no Storage se o `INSERT` em `payment_receipts` falhar. | Unificar gravação de `payments` + `payment_allocations` + `payment_date` + `payer_person_id` em RPC atômica única, preservando `payments.amount_cents` como receita única (nunca somar `payment_allocations` como receita). |
