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

## 6. R2.1-F7 — Canais privados e contrato de implantação

O hub Flutter cria canais exclusivamente com `RealtimeChannelConfig(private:
true, replicationReady: true)`, usando o prefixo reservado `sct-r21-`.
Sem sessão Auth, não cria uma inscrição. Não há tentativa de canal público
quando a inscrição privada falha. A leitura inicial e a reconciliação
periódica sob RLS permanecem; a evolução do ciclo de vida é R2.2/R2.3.

A migration `20261204230000_r21_private_channel_admission.sql` versiona a
política de SELECT em `realtime.messages` homologada experimentalmente na
R2.1-F6. Permite entrada no namespace somente a authenticated com auth.uid()
não nulo, para a extensão broadcast usada na autorização do canal privado.
Não concede INSERT, Presence, novos privilégios SQL ou autoridade de negócio.
O nome do tópico não é um segredo e não delimita a autorização das linhas;
os Postgres Changes continuam avaliando RLS nas tabelas de origem. O SCT
não envia Broadcast nem Presence neste mecanismo.

**A migration isoladamente NÃO impede inscrições públicas.** A proteção
contra exposição de atividade anônima depende também da configuração do
projeto Realtime: desabilitar *Allow public access* (apenas canais privados).
O experimento aprovou esta configuração em Realtime 2.167.0, CLI 3.2.0 e
PostgreSQL 17.12; a versão do ambiente hospedado deve ser verificada.

### Checklist de implantação futura (não executar em R2.1)

1. Obter autorização explícita para o ambiente alvo; não usar uma chave
   service_role/admin no aplicativo. Fazer backup e verificar migrations,
   ACLs, versão do serviço, publicação e políticas existentes de
   realtime.messages. A migration falha se houver políticas preexistentes:
   revisar conflitos com outros consumidores em vez de apagar ou relaxar RLS.
2. Aplicar a migration pela via autorizada de deployment e validar a política.
   Não executar o script administrativo da CI em um projeto hospedado.
3. Em janela de manutenção, coordenar a versão privada do Flutter com
   Realtime Settings > Allow public access desabilitado. A mudança pode
   desconectar clientes e versões antigas com canais públicos serão rejeitadas.
   Antes de habilitar acesso ao piloto, exigir os dois controles e validar
   conexões autorizadas, anônimas públicas/privadas e autenticadas públicas.
4. Confirmar a matriz de papéis, as dez tabelas, ausência de DELETE e de
   metadados CDC a rejeitados, revogação com JWT original e funcionamento do
   SDK real, com dados sintéticos. Se algum controle falhar, suspender o
   piloto/uso do transporte, manter consultas autenticadas e corrigir a
   configuração; não reabilitar canais públicos como atalho.
5. Registrar evidências e verificar as plataformas/dispositivos na etapa
   apropriada. Não declarar homologação de produção com base apenas na CI.

Na CI descartável, o script em `supabase/ci/` somente verifica a política
migrada. A API interna da release Realtime atualiza private_only e invalida o
cache sem reiniciar o container (SEED_SELF_HOST ativo pode recriar o tenant).
O workflow executa a suíte Phoenix adversarial completa e, adicionalmente,
o hub Dart real contra o mesmo stack local, com Auth real e evento sintético.
Nenhuma operação administrativa é direcionada a São Paulo ou Ohio.

Referências:
- https://supabase.com/docs/guides/realtime/authorization
- https://supabase.com/docs/guides/realtime/settings
- https://supabase.com/docs/guides/realtime/postgres-changes
