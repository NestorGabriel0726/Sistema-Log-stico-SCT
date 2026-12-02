# Matriz de Permissões, Segurança e RLS (docs/permissions.md)

Este documento especifica o modelo real de autorização, isolamento multi-ambiente e políticas RLS do SCT (Etapas A–F + **Fase 1 de saneamento**).

---

## 1. Arquitetura de Autorização (Duas Camadas)

1. **Nível de Ambiente (`congregation_members.role`):**
   - **`ADMIN`**: administrador do ambiente SCT; cria/gerencia/exclui eventos do próprio ambiente, convida membros, delega qualquer perfil (incluindo `COORDINATOR` e escopo `ALL_EVENTS`) e consulta logs globais do próprio ambiente.
   - **`MEMBER`**: papel inicial atribuído ao aceitar convite (`accept_environment_invitation`); **somente leitura básica de ambiente**, sem privilégio de escrita em eventos, pessoas, veículos, passagens ou pagamentos.
2. **Nível de Evento (`access_assignments.role` + tabelas filhas):**
   - **`COORDINATOR`**: administra eventos sob sua responsabilidade; delega apenas perfis subordinados (`COORDINATOR_HELPER`, `BUS_CAPTAIN`, `CAPTAIN_HELPER`) e somente em escopos específicos/selecionados onde coordena **todos** os eventos incluídos. Jamais cria/altera `ALL_EVENTS` ou outro `COORDINATOR`.
   - **`COORDINATOR_HELPER`**: possui **leitura financeira e de comprovantes obrigatória e irrevogável** no evento, **nunca** possui escrita financeira (`manage_payments = false`), e recebe sob demanda até 10 permissões operacionais configuráveis.
   - **`BUS_CAPTAIN`**: consulta listas de passageiros e exporta listas sem financeiro; opera check-in/check-out **exclusivamente** nos veículos vinculados em `access_assignment_vehicles` (sujeito a `events.captain_checkin_enabled`). Designação operacional em `vehicles.operational_*` **não concede** permissão.
   - **`CAPTAIN_HELPER`**: apoio no veículo vinculado; flags `check_in_authorized` e `check_out_authorized` independentes (padrão `false`) + sujeito ao toggle `events.helper_checkin_enabled` (bloqueio efetivo no servidor com `CHECKIN_DISABLED_FOR_HELPER`).

---

## 2. Matriz de Permissões (Allowlist Fechada da Etapa C / Fase 1)

As RPCs `set_access_assignment_permission` e `assign_event_access` validam uma **allowlist fechada** e rejeitam qualquer chave desconhecida (`INVALID_PERMISSION_KEY`). Chaves de leitura financeira obrigatória retornam `VIEW_FINANCIAL_NOT_CONFIGURABLE`.

| Código SQL (`SctPermission`) | Admin | Coordenador | Ajudante do Coord. | Capitão | Ajudante do Cap. |
| :--- | :---: | :---: | :---: | :---: | :---: |
| `view_financial_data` | Sim | Sim | **Sim (obrigatório)** | **NÃO** | **NÃO** |
| `view_receipts` | Sim | Sim | **Sim (obrigatório)** | **NÃO** | **NÃO** |
| `manage_payments` | Sim | Sim | **NÃO (bloqueado)** | **NÃO** | **NÃO** |
| `view_passages` / `view_passenger_lists` | Sim | Sim | Sim (obrigatório) | Lista op.* | Lista op.* |
| `register_passages` | Sim | Sim | Configurável (10) | Não | Não |
| `edit_passages` | Sim | Sim | Configurável (10) | Não | Não |
| `delete_passages` | Sim | Sim | Configurável (10) | Não | Não |
| `create_vehicles` | Sim | Sim | Configurável (10) | Não | Não |
| `allocate_passengers` | Sim | Sim | Configurável (10) | Não | Não |
| `export_data` (`exportLists`) | Sim | Sim | Configurável (10) | Sim (s/ fin.) | Sim (s/ fin.) |
| `perform_checkin` | Sim | Sim | Configurável (10) | Veículo + flag | Veículo + flag |
| `perform_checkout` | Sim | Sim | Configurável (10) | Veículo + flag | Veículo + flag |
| `designate_captain` | Sim | Sim | Configurável (10) | Não | Não |
| `designate_helper` | Sim | Sim | Configurável (10) | Não | Não |
| `manage_event` / `manage_event_staff` | Sim | Escopo próprio | Não | Não | Não |

\* Em `passages`, `payments`, `payment_receipts` e na view `passage_financial_summary`, a RLS exige `is_event_coordinator` ou `view_financial_data` — logo capitães e ajudantes de capitão não acessam registros financeiros; utilizam `passenger_operational_list`, `event_passengers`, `vehicles`, `passenger_allocations` e `check_ins`.

---

## 3. Garantias de Segurança SQL / RLS (Fase 1)

- **Zero privilégios de `PUBLIC` e `anon` em tabelas, views e sequências de `public`**, reforçado via `ALTER DEFAULT PRIVILEGES` e revogação de `EXECUTE` em `public.rls_auto_enable()` (mantendo o event trigger `ensure_rls` ativo).
- **Views seguras (`WITH (security_invoker = true)`):** `passage_financial_summary`, `vehicle_daily_capacity_summary` e `passenger_operational_list` respeitam integralmente a RLS do chamador.
- **Anti-shadowing `pg_temp`:** todas as funções `SECURITY DEFINER` utilizam `SET search_path = ''` com referências totalmente qualificadas (`public.*`, `pg_catalog.*`, `auth.uid()`).
- **Sobrecargas legadas removidas:** versões antigas de 2 parâmetros de `allocate_passenger`, `relocate_passenger` e `perform_checkin` foram removidas (`DROP FUNCTION`).
- **`profiles`:** leitura direta restrita a `id = auth.uid()` (`TO authenticated`); listagem do painel apenas via `list_environment_members` respeitando ambiente e escopo do coordenador.
- **`audit_logs`:** nenhum registro com `event_id IS NULL` fica aberto globalmente; logs globais de ambiente são visíveis exclusivamente ao `ADMIN` daquele `congregation_id`; logs órfãos sem ambiente nunca são expostos; `create_environment_invitation` não grava e-mail em texto livre nos logs.
- **`events` e `people`:** políticas separadas (`SELECT`, `INSERT`, `UPDATE`, `DELETE`) `TO authenticated` com `WITH CHECK`; membros básicos não criam/alteram eventos nem acessam/modificam CPF/RG/nascimento de outras pessoas. Em `public.people`, a política `SELECT` usa `public.can_view_person(id, congregation_id)` para garantir que o **Ajudante do Coordenador (mesmo com todas as 10 permissões operacionais desabilitadas)** visualize pagadores, passageiros e responsáveis vinculados às passagens dos eventos autorizados, sem ler pessoas de outros eventos/congregações e sem qualquer escrita.
- **`event_passengers` e `payments`:** políticas explicitamente separadas por `SELECT`, `INSERT`, `UPDATE` e `DELETE` (`TO authenticated`), sem uso de `FOR ALL` misturando leitura e escrita.
- **Storage (`payment-receipts`) e `payment_receipts`:** bucket privado (não provisionado remotamente ainda), validação segura de UUID sem cast direto (`public.try_parse_uuid` + `public.can_access_receipt_storage_path`), `TO authenticated`, leitura liberada para Ajudante do Coordenador e bloqueada para Capitão/membro básico, escrita restrita à autoridade financeira e limpeza controlada de arquivo órfão em caso de falha no metadado.
- **Alocações (`passenger_allocations`):** atualização de parada realizada exclusivamente pela RPC atômica `public.update_allocation_stop`, sem abrir policy ampla de `UPDATE` na tabela.
