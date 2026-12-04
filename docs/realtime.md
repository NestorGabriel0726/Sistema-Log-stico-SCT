# Arquitetura e Sincronização em Tempo Real (docs/realtime.md)

Este documento descreve como o sistema sincroniza alterações operacionais instantaneamente entre múltiplos dispositivos sem requerer recarregamento da página (F5).

---

## 1. Princípio de Funcionamento

O sistema utiliza o **Supabase Realtime (WebSockets)** integrado aos eventos de replicação lógica do PostgreSQL:

```text
Ação do Usuário A (ex: Coordenador realoca João do Ônibus 2 para o Ônibus 1)
   │
   ▼
Chamada RPC: relocate_passenger()
   │
   ▼
Transação PostgreSQL (atualiza passenger_allocations, insere audit_logs, commit)
   │
   ▼
Supabase Realtime Engine (Postgres Changes)
   │
   ├──▶ Dispositivo B (Capitão Ônibus 2): João aparece com badge "Relocado para Ônibus 1" (Lotação: 30/30 -> 29/30)
   │
   └──▶ Dispositivo C (Capitão Ônibus 1): João entra na lista (Lotação: 28/30 -> 29/30)
```

---

## 2. Inscrições Seletivas por Tela (Otimização de Recursos)

Para garantir excelente desempenho e economia de banda em conexões móveis:
- **Tela de Lista do Veículo**: Escuta apenas `passenger_allocations` com filtro no `vehicle_id` e dia selecionado;
- **Tela de Check-in**: Escuta `check_ins` do dia e veículo correspondente;
- **Centro de Notificações**: Escuta `notifications` filtrado por `recipient_user_id = eq.<auth.uid>`.

---

## 3. Tratamento de Desconexão e Reconexão

Quando um dispositivo perde a conectividade:
1. O aplicativo exibe indicador visual contextual (`● Reconectando...`);
2. Bloqueia temporariamente submissões que dependam de confirmação atômica;
3. Ao restabelecer a conexão, o canal reativa a subscrição e executa uma query de reconciliação de estado, garantindo que nenhum evento perdido permaneça defasado.


## 4. Contrato implementado na branch de integração final

As listas de eventos, veículos, passageiros, passagens, alocações e check-ins
fazem uma leitura autenticada inicial e reconciliam a cada 10 segundos enquanto
houver uma assinatura ativa. Notificações INSERT/UPDATE e reconexões também
disparam leitura quando a publicação do servidor estiver habilitada.
DELETE é reconciliado por SELECT sob RLS, não por payload de exclusão.
Não são habilitadas novas publicações de dados pessoais ou financeiros por
esta alteração. Requisições concorrentes de leitura do mesmo stream são
coalescidas; erros não encerram permanentemente a sincronização. A autoridade
para escritas permanece no banco. O intervalo é uma tentativa de atualização,
não garantia de entrega em dez segundos. A sincronização de permissões,
detalhes/dias, anexos e testes de dois dispositivos ainda requer homologação.

## 5. R2.1 — Limite de segurança do transporte

A publicação `supabase_realtime` contém somente as dez tabelas já publicadas
nas migrations históricas: events, event_days, vehicles, vehicle_stops,
event_passengers, passenger_allocations, check_ins, passages, payments e
notifications. A nova migration configura INSERT/UPDATE, excluindo DELETE
e TRUNCATE no servidor. Exclusões continuam reconciliadas por SELECT.
Não se publicam pessoas, comprovantes, destinações financeiras, auditoria,
atribuições de acesso ou dispositivos de notificação. A RLS e os contratos
RPC da R1 permanecem inalterados.

O cliente descarta o conteúdo do payload e usa o evento como sinal.
Isso não significa anonimização do transporte: os Postgres Changes podem
conter dados pessoais e financeiros dos registros que a sessão tem
autorização de ler. A política de SELECT é a fronteira de autorização,
inclusive para assinantes sem filtros. O nome do canal não é uma credencial.
Os filtros de evento reduzem notificações irrelevantes quando existe a coluna
na tabela base; tabelas relacionadas sem event_id permanecem sob RLS e
reconciliação. Não são utilizados Broadcast ou Presence para dados do SCT
neste mecanismo. A troca de sessão, ambiente e descarte de cache pertencem à
R2.2; as dependências de atualização ficam nas R2.4/R2.5 e a integração de
permissões dinâmicas na R2.6.

O workflow independente `Supabase Realtime Transport Validation` usa a CLI
fixada, banco descartável sem seed, Auth real, API PostgREST e conexões
WebSocket Phoenix reais. Verifica catálogo/ACL/RLS, recebimento positivo,
isolamento de papéis e congregações, filtro de evento, notificações
individuais, ausência de DELETE no transporte e revogação com JWT já aberto.
Os testes não substituem a CI SQL/Flutter anterior nem o teste em dispositivos.
Nenhuma alteração é aplicada aos projetos Supabase hospedados nesta missão.
Referência: https://supabase.com/docs/guides/realtime/postgres-changes
