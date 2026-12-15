# R6.12 — Revisão individual SECURITY DEFINER (lote 1)

Base histórica: `6a2961d37af2f571437e50af05d9396d80e479c2`, 83 migrations. Realtime 49353745272 / 151881772837: 6/6 workflows e 11/11 jobs; CAPTURE 12/12, hashes e volumes exatos; CDC e rollback M84 aprovados. Instabilidade histórica não definitivamente resolvida. Os componentes não rodaram no caminho verde original; passam a ser observados também após aprovação, sem alterar as medições obrigatórias.

## Escopo e método

Inventário anterior: 77 funções públicas SECURITY DEFINER executáveis por authenticated, proprietário postgres e search_path vazio. Não confundir inventário com aprovação individual. Revisão do código versionado e dos testes históricos; o fingerprint da definição instalada, assinatura, ACL efetiva e dependências de catálogo serão registrados por função no banco descartável. Dependências PL/pgSQL/dinâmicas exigem revisão do corpo. Nenhuma alteração nas migrations, grants, policies ou ambientes hospedados. M84 continua candidata separada.

## Lote 1 — convites e identidade (9/77 revisadas em código; homologação individual pendente)

| Função | Fonte histórica e escopo | Evidência / pendência |
|---|---|---|
| create_environment_invitation | 20261130180000, reescrita crypto; admin ativo no ambiente, evento da mesma congregação, 32 bytes aleatórios, hash persistido, retorno único | environment_invitations_etapa_b_test: criação, token, limites de validade. Verificar concorrência de duas criações para mesmo e-mail/escopo e ausência de exposição do token em auditoria. |
| rotate_environment_invitation_token | 20261130180000; FOR UPDATE, admin do ambiente, PENDING, validade, novo hash | Testes de rotação e negativa de membro, hash anterior invalidado. Testar corrida com aceite/revogação. |
| accept_environment_invitation | 20261202140000; FOR UPDATE, token, tipo, estado, validade, auth.users.email, vínculo MEMBER novo | fase2_invitation_email_identity_test: e-mail de perfil forjado negado; titular aceito. Revisar reativação de vínculo antigo privilegiado pelo ON CONFLICT e trigger de autoproteção: não afirmar escalada sem prova real. Verificar aceite simultâneo. |
| revoke_environment_invitation | 20261129120000; endurecimento 20261130180000; FOR UPDATE, admin do ambiente e estado PENDING | Negativas de escopo e estado e corrida com aceite/rotação devem ter evidência explícita. |
| list_environment_invitations | 20261129120000; endurecimento 20261130180000; admin ativo, filtro por congregação/tipo, sem token/hash no retorno | Não é leitura pura: atualiza expirados PENDING. Verificar negativa cruzada e retorno exato, concorrência e preservação de terminalidade. |
| peek_environment_invitation | 20261129120000; endurecimento 20261130180000; único anon público previsto; token+id+tipo+hash, retorna nome/estado/e-mail mascarado | Risco a investigar: SELECT sem FOR UPDATE seguido de UPDATE por id ao expirar; verificar concorrência com estados terminais e rotação. Não atribuir vulnerabilidade explorável sem teste. |
| current_auth_email | 20261202140000; leitura exclusiva de auth.users por auth.uid(), normalização, sem parâmetro de usuário | Teste fase2 prova identidade independente de profiles.email; anon negado. Verificar sessão revogada via M84, e ausência de identidade. |
| is_environment_admin | 20261130170000; auth.uid(), congregação, role ADMIN e status ACTIVE | Predicado booleano, sem DML, referências qualificadas. Verificar negação por vínculo revogado/inativo e outro ambiente, mais fingerprint instalado. |
| is_congregation_member | 20261130170000; auth.uid(), congregação e status ACTIVE | Predicado booleano, sem DML. Testes R1 e autorização; revisar escopo cruzado e uso por funções chamadas. |

Notas: funções com auth.uid() não comprovam, isoladamente, existência de auth.sessions. M84 pre_request cobre RPC HTTP autenticado no descartável; não alegar que a candidata já foi aplicada em São Paulo. Os testes históricos incluem testes declarativos pass(), que não equivalem a chamadas reais. Riscos acima são hipóteses específicas até prova reproduzível, não alterações de regra de negócio.

## Rotina gerenciada supabase_functions.http_request()

Inventário prévio: owner supabase_functions_admin, EXECUTE efetivo anon/authenticated e search_path não estritamente vazio. Isso não implica exposição RPC: é necessário verificar tipo de retorno, USAGE no schema, privilégio TRIGGER e possibilidade de associação a tabela temporária. Prova nova registra o catálogo real e tenta apenas CREATE TRIGGER numa tabela temporária, com cada papel de cliente, sem argumentos, sem DML e sem disparo de HTTP. Rollback obrigatório. Resultado permitido significa superfície a investigar, não confirmação de envio nem exploração. Não alterar ACL gerenciada sem prova e decisão explícita.

## Continuidade

9/77 revisões de código iniciais registradas, 68 restantes. Todas as 77 ainda exigem confirmação de definição instalada e evidência individual suficiente. Rotina gerenciada em investigação. Próximos lotes: autorização/delegação, financeiro/Storage, operacional, notificações/dispositivos e exportações. R6.12 não encerrada. R7/F5 não iniciadas.


## Lote 2 — predicados de autorização (mais 5 revisões de código; total 14/77)

| Função | Evidência de código | Prova individual pendente |
|---|---|---|
| has_active_access_assignments | 20261130170000: auth.uid(), congregação e revoked_at IS NULL; não verifica membership ativa diretamente | Confirmar que seu uso não concede autorização isolada após remoção da membership; separar existência de atribuição da permissão efetiva. |
| has_entered_access_assignment_model | 20261130170000: histórico de atribuições inclusive revogadas, por auth.uid() e ambiente | Confirmar que a revogação não reabre o fallback legado; preservar histórico. |
| is_event_coordinator | 20261204190000: evento existente, membership ativa, admin ou atribuição COORDINATOR ativa; fallback apenas sem histórico | Negativas por ambiente, membership e atribuição revogada, inclusive JWT original. |
| is_event_member | 20261204190000: evento e membership ativa, admin ou atribuição ativa; fallback somente sem histórico | Validar isolamento e ausência de fallback após revogação. |
| has_event_permission | 20261204200000: membership ativa, admin/coordenador, união de atribuições; limites financeiros e fallback legado | Verificar matriz de múltiplas atribuições, permissões desconhecidas e separação de operação de veículo. A autorização de sessão viva continua dependente do gate M84 para HTTP. |

Os cinco corpos foram lidos, sem modificar RLS nem autorizações. As 14 revisões de código são preliminares, não homologações individuais. Restam 63 revisões de código.

## Evidência do checkpoint a63e35f (Database 151897160537)

77 assinaturas distintas, 77 fingerprints SHA-256, owner postgres em todas, authenticated 77, service_role 64, anon apenas peek. Na rotina gerenciada, owner supabase_functions_admin, trigger, schema USAGE e TEMP efetivos nos dois papéis de cliente, zero bindings existentes, zero TRIGGER grants em tabelas públicas para authenticated. Ambos os papéis conseguiram associar trigger temporário (allowed_no_fire). Não foi disparado HTTP. A prova de associação confirma a superfície de privilégios SQL, não exposição pública pela API.

Candidata estritamente transacional: retirar somente EXECUTE de PUBLIC/anon/authenticated nessa rotina, provar a negativa de associação, preservar owner/service_role/demais ACLs e metadados, rollback com fingerprint completo. Exige definição exata e ausência de bindings; falha fechada se houver deriva. Nenhuma mudança hospedada, nenhuma requisição HTTP e nenhuma migration nova. Não é correção definitiva de ambiente nem homologação até CI.

O Realtime do checkpoint ainda estava em execução durante a preparação desta revisão; seus resultados não são presumidos. Provas de concorrência dos convites permanecem pendentes.


## Checkpoint ef2dfc2 — prova HTTP homologada localmente

Database 151918059858: 77 fingerprints, owner postgres, 64 service_role e somente peek para anon. Antes da candidata, ambos os papéis associaram trigger sem dispará-lo. Após REVOKE, ambos negados 42501; owner, service_role, demais ACLs/metadados preservados; rollback integral confirmado. Não houve disparo HTTP. Candidata continua apenas descartável, não instalada.

Realtime 151918059553: 12/12 braços CAPTURE, 25013/251, hashes e oito segundos; J01–J11, 14 paridades M83, J05 7221 ms, CDC/Auth/Storage/M81 e fingerprint M84 aprovados. Componentes original/M82: roots 322.970/112.158 ms, days 2772.701/452.308 ms, allocations 1460.874/1023.083 ms; buffers days 260205/75273, zero shared read. Mesmo trabalho em buffers de days comparado ao runner reprovado, tempos variam; não alterar controle histórico, nem afirmar causa definitiva da variação entre runners.

## Lote 3 — hidratação e escopo de veículo (6 revisões adicionais; total 20/77)

| Função | Código revisado e limite | Prova individual pendente |
|---|---|---|
| list_environment_members | 20261130010000 + path 20261130180000: membership ativa; admin/coordenador lista ambiente; membro comum apenas si; retorna dados de perfil | Confirmar escopo e interpretação do comentário "membros ativos": consulta ampliada não filtra status. Não alterar regra sem prova. |
| list_environment_event_summaries | 20261130010000: membership ativa, filtro por congregação; somente id/título | Negativa de ambiente e contrato de hidratação view-only. |
| list_environment_vehicle_summaries | 20261130010000: membership ativa, JOIN evento e filtro de ambiente/evento | Mistura de IDs e resposta mínima, sem alargar escopo. |
| list_environment_access_assignments | 20261204190000: exige membership ativa; admin, próprio vínculo e coordenador com escopo sobreposto | Testar ausência de atribuições alheias sem sobreposição e comportamento do histórico revogado; revisar permissões expostas. |
| can_operate_vehicle_check | 20261129230000 + path 20261130180000: evento/veículo correspondente, operações enumeradas, admin/coordenador, vínculos ativos e flags; _active_access_roles_for_event endurecida em R1 | Não confundir predicado de escopo com switches de evento: R1.4 exige também helper interno nos RPCs de check-in/out. Testar negativa cruzada e revogação. |
| is_assigned_captain | 20261129230000 + path 20261130180000: delega ao predicado de check-in; não prova papel exclusivamente capitão | Validar todos os consumidores e semântica de escopo, não renomear nem mudar regras. |

20 revisões de código preliminares, 57 restantes; nenhuma homologação individual definitiva inferida. Novas provas concorrentes: 6 cenários independentes, duas sessões reais, espera por lock e commit explícito, estado final e ausência de escalada/atribuições. Caso de expiração versus revogação é gate obrigatório e pode revelar defeito histórico; não maquiar eventual reprovação. Dados sintéticos exclusivamente no stack CI descartável, destruído pelo cleanup existente, sem e-mail, HTTP ou impressão de tokens. Migrations e timeouts históricos intactos.


## Checkpoint c7809a4 — defeito real reproduzido

Database 151934982271: 1075 pgTAP, 77 fingerprints e candidata HTTP (42501 ambos papéis, rollback exato) passaram. Os cinco primeiros cenários concorrentes passaram integralmente. No sexto, lock e COMMIT confirmados; o estado persistido foi EXPIRED, não REVOKED. O SELECT histórico não bloqueava a linha; o UPDATE por id sobrescreveu a revogação concorrente. Causa confirmada no banco real, não um problema do harness.

Candidata descartável: alteração apenas do trecho de expiração na definição instalada de peek_environment_invitation (SHA histórico 6ab0c6da3ee5e1f8c179a8254c90efbb3beef5ed7d5c7393328215519cbdffc3). Releitura com FOR UPDATE apenas depois da validação do token e da condição de expiração, filtrando tipo e hash; transição somente se ainda PENDING; resposta baseada na versão bloqueada. Não bloquear consultas normais nem IDs com token inválido. Preservar OID, ACL, owner, config e assinatura. Baseline histórica mantém os cinco casos positivos e exige reprodução específica EXPIRED no sexto, sem escalada; não conta como aprovação do caso de segurança. Candidata deve passar os seis critérios originais, mais ordem inversa e anon. Verifica status retornado e persistido; rollback em finally com fingerprint completo da rotina. Nenhum timeout ampliado, nenhuma migration alterada, sem aplicação hospedada. Gate ainda não executado. Revisões de código seguem 20/77 até aprovação da candidata.


## Checkpoint 3c9534e — candidata de concorrência homologada localmente

Database 151963434730: reprodução histórica EXPIRED versus REVOKED confirmada; oito cenários concorrentes da candidata, duas ordens, anon, resultado retornado/persistido, ausência de escalada, metadados e rollback exato aprovados. Proteção HTTP 42501 e 77 fingerprints preservados. Realtime 151963434970: 12/12 CAPTURE (25013/251), J01–J11, 14 paridades, J05 5463 ms, M84 integrado e rollback. Componentes original/M82: roots 262.060/87.972 ms, days 2196.642/366.557 ms, allocations 1147.145/824.037 ms. A candidata peek é prova descartável, não alteração definitiva.

## Lote 4 — identidade, notificações e Storage (8 revisões adicionais, 28/77)

| Função | Revisão de código | Prova pendente |
|---|---|---|
| get_my_congregations | 20261013160000, path 20261130180000: auth.uid, somente memberships ACTIVE, sem identidade fornecida | Exclusão de outras contas e memberships inativas |
| get_my_pending_invitations | 20261013160000, path 20261130180000: leitura de profiles.email antes de auth.users; M de identidade 20261202140000 endurece aceite/RLS mas não redefine esta listagem | Hipótese de exposição com perfil legado inconsistente; prova e candidata descartável nova, não presumir acesso indevido em produção |
| ensure_profile_exists | 20261013160000, path 20261130180000: upsert somente auth.uid, e-mail de auth.users; metadata de usuário apenas nome/avatar | Revogação, ausência de auth.users, preservação de perfil e sem autorização por metadata |
| create_sct_environment | 20261129000000, path 20261130180000: lock por uid, valida entradas, membership ativa preexistente rejeitada, admin somente do novo ambiente, auditoria | Concorrência criação/criação e interação com aceite de convite; não inferir que lock protege operações que não o adquirem |
| mark_notification_read | 20261205000000: recipiente e ambiente explícitos, occurrence_key, can_read, idempotência do timestamp | Rejeitar outro recipiente e escopo revogado, preservar timestamp |
| mark_all_notifications_read | 20261205000000: cutoff não futuro, somente próprio recipiente/ambiente, não lidas e autorizadas | Limite temporal, revogação e outros destinatários |
| can_access_receipt_storage_path | 20261204160000: segmentos e UUIDs, pagamento pertence ao evento, SELECT autorizado, INSERT coordenador e ativo, DELETE negado | Composição com M81 e M84; matriz negativa path/evento/pagamento e roles, sem inferir sessão viva no corpo histórico |
| patch_event_checkin_settings | 20261204170000: lock de evento, coordenação, estado aberto, flags independentes, audit log quando muda | Revogação concorrente e evento alheio, ausência de mutações colaterais |

Fingerprints observados no Database 151963434730 (âncoras para revisão; não equivalem a homologação):
- `public.can_access_receipt_storage_path(p_object_name text, p_action text)`: `59f472890ae557a02e760ec0b5f41122e4181ae37a4ff95542adaa129ce1c2da`
- `public.create_sct_environment(p_name text, p_city text, p_state text, p_code text, p_country_code text)`: `74c42110c1fe5b5ed543c8038b72052740e3569e965704dc410d2befca81f0d4`
- `public.ensure_profile_exists()`: `a2c69bbe9c7733670a05705bc39c7779c981a86d4ee68428cac964cb40cca6fc`
- `public.get_my_congregations()`: `277c3a38eaf41b5d169a86fa414b9992909b3d0f592851ac260fa1f0ec3a668d`
- `public.get_my_pending_invitations()`: `7ead6a8d8c47b39e25dd113dc8e4c8b2edc4d38a3487827bddf51f563bde3583`
- `public.mark_all_notifications_read(p_congregation_id uuid, p_through timestamp with time zone)`: `15a3f04aea66f5a1f88a900849ff2f3b558f54df121f7167f9d9e5eade9f4b39`
- `public.mark_notification_read(p_congregation_id uuid, p_notification_id uuid)`: `67f6594b3bd3e806610a01f76cd621b00e6a4037b6f7c1da07b8328f5b3e2b09`
- `public.patch_event_checkin_settings(p_event_id uuid, p_captain_checkin_enabled boolean, p_helper_checkin_enabled boolean)`: `b3b6b67c0a40093591ded83c9be16ca7a6ba73844315b255c76397aab7de7f8b`

Nova prova de identidade: em transação descartável, simular perfil legado inconsistente com técnica do teste fase2 (desativar e restaurar somente trigger de e-mail para fixture). Confirmar RLS direto 0, RPC histórico 1 (hipótese ainda não executada), candidata com current_auth_email, negativa e positivo titular, metadados exatos e rollback. Não afirmar que um cliente consegue criar o estado inconsistente; auth.users tem sincronização de perfil e proteção vigente. Nenhuma migration alterada. Restam 49 revisões de código; homologação individual definitiva permanece pendente.


## Checkpoint 752321d — identidade de convites homologada localmente

Database 151984979201: 1075 pgTAP, 77 registros de catálogo exatamente iguais aos 77 do job 151963434730. Candidata de listagem: fixture sintética com perfil divergente, RLS direto 0 e RPC histórico 1; após usar current_auth_email, outra conta negada e destinatário legítimo permitido; metadados e rollback exatos. Não demonstrada uma rota de cliente capaz de produzir a divergência, nem exposição de dados reais. Correção apenas descartável. Proteção HTTP e oito casos de concorrência também aprovados. Realtime ainda estava ativo durante preparação deste lote.

## Lote 5 — delegação e designação (6 revisões adicionais; 34/77)

| Função | Código e evidência revisados | Pendência individual |
|---|---|---|
| assign_event_access | 20261201120100 substitui a versão antiga: auth.uid, sem autoatribuição, admin para COORDINATOR/ALL_EVENTS, coordenador cobre cada evento, target membership ativa, allowlist e veículos no escopo, flags só CAPTAIN_HELPER. fase1_security_compatibility_test caso 45 realmente chama RPC e nega coordenador conceder COORDINATOR. | Positivos por papel, negativos por ambiente/veículo, arrays/JSON inválidos, revogação concorrente do ator/target. |
| revoke_event_access | 20261201120100: FOR UPDATE do vínculo, nega self, admin ou helper interno que exige todos eventos e exclui ALL_EVENTS/COORDINATOR; revogação lógica. fase1_security_compatibility_test chama RPC antes de verificar ausência de fallback. | Repetição altera revoked_at novamente: confirmar contrato de histórico, concorrência com operações de concessão e revogação do ator. |
| set_access_assignment_permission | 20261201120100: lock, vínculo ativo, nega self, allowlists fechadas por papel, proíbe configurar leitura financeira, exige cobertura integral. fase1_security_compatibility_test casos 41–44 reais (chave inválida, leitura financeira, ALL_EVENTS, cobertura parcial). | Positivos e persistência; revogação concorrente e garantia de não haver reabertura após revogação. |
| assign_vehicle_staff | 20261203200000: lock evento e veículos ordenados, estado, escopo e pessoa/passag. ativos, permissão granular do alvo, sem concessão de acesso, auditoria. fase_d3_assign_vehicle_staff_test chamadas reais 1–22, incl. negativas pessoa/evento/veículo e alteração granular. | Verificar efeito colateral da limpeza de designação em outros veículos quando ator tem somente designate_captain ou designate_helper. Contrato de exclusividade versus permissão granular; não presumir falha nem mudar regra sem prova. |
| set_access_assignment_vehicles | 20261201120100: lock ativo, sem self, apenas capitão/ajudante, cobertura integral, valida todos IDs antes de substituir links, ambiente/escopo. | Estado exato após rejeição, concorrência com revoke e permissão efetiva de veículo; evidência individual ainda a vincular. |
| set_captain_helper_check_flags | 20261201120100: lock ativo, sem self, somente CAPTAIN_HELPER, admin ou cobertura integral, flags independentes; R1.4 helper aplica switches do evento separadamente. | Testes de cada flag, escopo parcial, revoke concorrente, interação com permissões equivalentes. |

Helper _coordinator_covers_full_assignment também revisado em 20261201120100: rejeita escopo global, coordenador-alvo e escopo vazio; exige cobertura de todos eventos via is_event_coordinator (endurecida R1). Não conta como uma das 77 públicas.

Fingerprints de referência observados:
- `public.assign_event_access(p_congregation_id uuid, p_user_id uuid, p_role invitation_role, p_scope_kind text, p_event_ids uuid[], p_permissions jsonb, p_vehicle_ids uuid[], p_check_in_authorized boolean, p_check_out_authorized boolean)`: `e3d435088a689375264a2951c60a0fee0dc5d670639f9c3dc27750bb42c683a8`
- `public.assign_vehicle_staff(p_event_id uuid, p_vehicle_id uuid, p_captain_user_id uuid, p_helper_user_id uuid, p_captain_person_id uuid, p_helper_person_id uuid)`: `fa861ac353df81684edd9e81df671578013d80d801b0bc36a1e300b850c49aeb`
- `public.revoke_event_access(p_assignment_id uuid)`: `311cf2a8a8400f5282b300cf0bf852c77f48cc86367220f6422d54d028285095`
- `public.set_access_assignment_permission(p_assignment_id uuid, p_permission text, p_is_granted boolean)`: `633769568374c80c015eca216b96351c2be78f1b3314ed5d930de924fdfe262f`
- `public.set_access_assignment_vehicles(p_assignment_id uuid, p_vehicle_ids uuid[])`: `d96a377964dc3603b157200932e8ee79109f2961b6072489f9fd344ac66c365a`
- `public.set_captain_helper_check_flags(p_assignment_id uuid, p_check_in_authorized boolean, p_check_out_authorized boolean)`: `7ddcd6b8f684837961595cd3245be259041a6a9275cbac8f6ae708c3008f746e`

Novo gate read-only compara a lista inteira (77 assinaturas, SHA-256 da definição e EXECUTE efetivo de service_role) com o catálogo confirmado em dois checkpoints consecutivos, além da auditoria de owner/path/ACL existente. Nenhum corpo de função é impresso. O gate não é homologação individual nem substitui as provas de comportamento. 34 revisões preliminares, 43 restantes; nenhum ambiente hospedado alterado, nenhuma migration alterada.


## Lote de provas — revogação e designação granular

Novas provas descartáveis, ainda não executadas: reutilização do bloco de fixture D3 sem modificar teste histórico. Revogação repetida em transações reais independentes: hipótese de regravação de revoked_at/updated_at; candidata preserva linha inteira após primeira revogação e mantém autorização antes da condição idempotente. Teste adicional de outra congregação após revogação. Designação: duas direções de limpeza de função oposta com permissão granular única; candidata exige também permissão da função removida, preserva movimentações da mesma função e ambas direções administrativas. Compara linhas completas de veículos na negativa e todas as atribuições, permissões e equipe antes/depois. Não confundir efeito colateral histórico com escalada de acesso de conta. Fingerprints instalados exatos, metadata preservada e rollback integral em finally. Nenhuma migration, controle histórico ou timeout alterado; stack descartável e limpeza existente.

## Lote 6 — arquivamento (2 revisões adicionais; 36/77)

- archive_transport_event (20261203180000): auth.uid, lock de evento, admin/coordenador, idempotência de estado ARCHIVED, não DELETE, audit before/after. Pendente verificar versão instalada e concorrência com mutações operacionais, além da matriz de roles e paridade do histórico.
- get_event_deletion_impact (20261203180000): auth.uid, admin/coordenador antes de contagens e centavos, joins por evento; somente leitura. Revisar semântica do somatório incluindo estornos e contagem de staff legado (marcador da identidade do ator, não do staff), distinguir impacto histórico de autorização efetiva. Não declarar defeito sem prova.

36 revisões preliminares, 41 restantes. Homologação individual definitiva pendente. CI do HEAD 6bf88e5 ainda em execução durante preparação; não presumir aprovação.


## Checkpoint 1238a044 — delegação homologada em CI, CAPTURE histórico ainda bloqueante

Database 152020794364 / run 49392670269: R612_FINGERPRINT_BASELINE exact=77 differences=0 service_acl_exact=true. Confirmados novamente HTTP, identidade de convites e oito corridas de convites. Revogação histórica repetida altera timestamp; candidata preserva primeiro timestamp e linha integral, nega terceiro. Designação histórica limpa função oposta nas duas direções; candidata nega ambas sem alterar linhas, permite movimentação de mesma função e ambas direções administrativas, preserva catálogo de acesso; rollback exato nas duas candidatas. Provas locais descartáveis, não instalação definitiva.

Realtime 152020793895 / run 49392670215: falha no estágio r42c2b_root_volume_baseline_warm, 57014 em 8013 ms, após M82 instalado completar 25013 linhas/251 páginas em 1462 ms. Diagnóstico de sessão autenticadora: full_json_only 8001.004 ms e full_json_reused 8000.885 ms (57014 ambos); full_with_sub 2585.236 ms, minimal_json_only 3428.034 ms (00000). Identidade auth confirmada nos quatro perfis; rollback e restauração da candidata confirmados. Esses dados isolam uma associação com o contexto JWT/plano, mas não estabelecem causa raiz definitiva. Não substituir o contexto real por claims mínimos nem por sub legado para aprovar o controle. Nenhum aumento do limite de 8 s, redução de volume ou repetição automática para ocultar falha. CAPTURE A/B não alcançado neste job.

Prova independente M84 após falha preservada: reset limpo M83, 82 arquivos históricos exatos; CDC restritivo em dez tabelas; Storage (papéis, bytes, metadados, JWT original revogado); M81 carência de 24h e exclusão/retiro permanente por executor restrito; peer recebeu INSERT/UPDATE idênticos, socket aberto revogado não recebeu nenhum; Kong/Auth/Storage/Realtime integrado e rollback de fingerprint, RLS e publicação exatos. O sucesso independente não transforma o job em aprovado. Cinco de seis workflows verdes; R6 não encerrada.

## Lote 7 — operações e horários (cinco revisões de código registradas; total versionado 41/77)

| Função | Corpo versionado conferido | Prova individual ainda necessária |
|---|---|---|
| perform_checkin | 20261201120100, wrapper SECURITY DEFINER com search_path vazio, delega exclusivamente a set_checkin_outcome com ATTENDED e argumentos originais | Provar equivalência de autorização e ausência de bypass pelo wrapper, inclusive JWT revogado e confirmação antecipada. |
| set_checkin_outcome | 20261204210000, identidade auth.uid, lock de alocação ativa, contexto por passenger_day, presença antecipada exige confirmação e coordenação; autorização dupla por operação/veículo e atribuição habilitada; upsert por alocação/direção e auditoria | Matriz de presença/ausência, duas direções, revogação e concorrência; verificar contrato da repetição e distinção entre ausência antecipada e presença antecipada. |
| revert_checkin | 20261204210000, lock/contexto, autorização dupla por perform_checkout independente da direção, DELETE restrito à alocação/direção, auditoria | Provar negação cruzada, revogação, ausência de efeitos colaterais e comportamento de repetição sem registro. |
| set_vehicle_day_departure | 20261204140000, auth.uid, evento lock SHARE e veículo UPDATE; admin/coordenador, evento não terminal e veículo ativo; dia do mesmo evento, minuto 0–1439 ou NULL para remoção, auditoria apenas em mudança | Testar limites, dia/veículo cruzado, revogação concorrente, remoção repetida e preservação de outros dias. |
| update_allocation_stop | 20261204080000, lock de contexto, alocação e passageiro ativos, evento não terminal, permissão operacional canônica, veículo ativo e stop estritamente pertencente ao veículo; NULL limpa ponto; auditoria | Validar autorização granular, ponto cruzado, revogação/alteração concorrente e repetição; não inferir idempotência da auditoria. |

Fingerprints de referência confirmados no Database 152020794364 (todos com EXECUTE efetivo de service_role):
- perform_checkin: f86d8c4fdecb7efef04df590175ab3956ae491b3cc5b6a149755ea3673ea0ea2
- set_checkin_outcome: 5481edef6638eb07156fb22cc980479416e2f3c045b742f08da54bee7a6b7d88
- revert_checkin: 4aa670ee0bfaa8059d394009dbfb20a07bb0b40d9ade5dd4d7369bdbcc90fe8a
- set_vehicle_day_departure: a8ff9b30c12ea255622b2e365f1a6cfea95f393696bfb53c026e5e9b5e9a4601
- update_allocation_stop: 75a29155085cb1d7e3fd867d34951a064392f3049ad82b0d38733281e06548e2

Contagem conservadora baseada exclusivamente no documento versionado: 36 anteriores + 5 acima = 41/77 revisões de código preliminares, 36 restantes. Não contar revisões relatadas fora do repositório sem localizar a evidência. Homologação individual ainda exige vínculo da definição instalada e provas de comportamento; inventário de 77/77 não equivale a homologação. Nenhuma migration, timeout, política, ACL ou ambiente hospedado alterado. Sem R7/F5.


## Lote 8 — financeiro, exclusão e veículos (cinco revisões preliminares adicionais; 46/77)

| Função | Fonte e controles conferidos | Pendências de prova individual |
|---|---|---|
| delete_passage | 20261203170000: auth.uid, coordenação ou delete_passages, locks passagem/evento/passageiros/dias, bloqueia pagamentos, passageiro compartilhado, responsável Colo, equipe e registros operacionais; exclusão e auditoria | Matriz cruzada, concorrência pagamento/exclusão, conservação de linhas históricas e rollback |
| upsert_vehicle_with_stops | 20261203190000 e ajuste contextual M79: distingue create_vehicles/manage_vehicles, bloqueia evento terminal, trava veículo, capacidade contextual, valida IDs de pontos e remapeamento; GUC de exclusão de ponto limitado à transação e restaurado | Verificar limite de lotação contextual M79, escopo cruzado, GUC/trigger, concorrência e nenhuma exclusão indevida |
| record_payment | 20261204000000: locks canônicos, admin/coordenador/manage_payments, evento/passagem ativos, pagador do ambiente, valida identidade e snapshots de dias, centavos positivos, destinos não duplicados, cobertura de tarifa e teto do pagamento; auditoria | Ligar J05 e concorrência à assinatura instalada; revogação, replay de resposta perdida, matriz de valores e destinos |
| reconcile_payment_allocations | 20261204000000: mesmas permissões e locks, nega estornado, valida destino/passagem/dia, proíbe remover destino existente, preserva cobertura de alocação ativa, auditoria | Ligar provas de perda de resposta e reconciliação, centavos e histórico; verificar revogação concorrente e rollback integral |
| void_payment | 20261204000000: locks ordenados, permissões financeiras, motivo obrigatório, nega estorno repetido, preserva cobertura ativa, UPDATE lógico e auditoria | Ligar J06, provas de cobertura e estorno concorrente, preservação de destinos e comprovantes, revogação |

Fingerprints observados no Database 152020794364 (não são homologação):
- delete_passage: 90861fce06718b397be3d0345989fac2b8c92f3ad0318b17bac99e0967f80ac3
- upsert_vehicle_with_stops: 91bc7978e411e3cfc1af96068d258547084ab2fa257ec702bdbca33c4eb8702b
- record_payment: b02dfdc72b478f16583fc90f9c3d5e3850e45de0d24792ed2b6712107a7ee78d
- reconcile_payment_allocations: e3fd5db33dea5e55320bb16c79b6e7f7c74edd089150c8d5f0e5fa093cdb6d7a
- void_payment: c119a3dbb498e4cc2cba5b80010a8855e192dfef7ba471445ff5e8bee4208853

46 revisões preliminares documentadas, 31 restantes. A vinculação da definição instalada às provas individuais permanece pendente.

## CAPTURE — diagnóstico antecipado no caminho reprovado

No HEAD 6b517494, Database 152056889672 e Realtime 152056889707 ainda em execução nas consultas desta revisão. Não presumir resultados. O caminho histórico warm pode falhar antes das medições de componentes dos braços M84. Novo diagnóstico exclusivamente após 57014, usando as definições CTE exatas de captureSql, sob executor sem bypass, transações READ ONLY e 8 s por observação. Compara days e allocations sob o mesmo JSON completo de JWT, com e sem GUC legado sub (contraste diagnóstico, nunca substituição do contexto HTTP). Registra somente contagens, tempos e buffers, verifica paridade de contagem quando ambos respondem e ausência de snapshots residuais. Não executa junto do gate, não repete o OPEN obrigatório, não modifica baseline, não reduz volume nem amplia timeout. O erro original continua propagado. Causa não demonstrada; não declarar correção definitiva. Novo código ainda requer CI.


## Lote 9 — passagens, grupos familiares e substituições (13 revisões preliminares adicionais; 59/77)

| Função | Fonte e controles examinados | Prova individual pendente |
|---|---|---|
| add_colo_passenger | 20261203150000: identidade, permissões edit_passages/manage_passages ou coordenação; lock passagem/evento, documento/nascimento, dias válidos, responsável pagante não Colo na mesma passagem, locks consultivos de deduplicação e auditoria. | Provar identidade duplicada concorrente, responsável/dias cruzados, cobertura financeira e regra contextual M79. |
| remove_passenger_from_passage | 20261203160000: delete_passages ou coordenação; locks passagem/evento/passageiros/dias; impede último passageiro, responsável Colo, equipe, histórico operacional e pagamentos compartilhados/não destinados; recalcula valor e audita. | Provar rollback exato e corrida com pagamento/alocação, sem perda de histórico. |
| replace_passenger_days | 20261203130000: identidade, permissão de edição, evento/passageiro ativos, dias pertencentes ao evento, histórico operacional e vínculos do responsável antes de substituir dias; auditoria. | Validar exclusão de dia pago, cobertura ativa, concorrência e vínculos Colo. |
| update_passage_group | 20261203140000: passagem travada por id+evento, edit_passages/manage_passages ou coordenação; bloqueia remoção implícita, identidade duplicada, histórico e esperado inferior ao recebido; preserva responsável e dias. | Provar escopo, atomicidade do payload, cobertura e concorrência de pagamento; verificar contrato de auditoria. |
| create_passage_group_detailed | 20261204040000: identidade; register_passages/manage_passages, permissão financeira separada para pagamento, evento travado, prazo/bypass restrito, dados de passageiro e responsável, metadados de pagamento e auditoria. | Ligar J03–J05, testar negativa de pagamento sem permissão, prazo, duplicação concorrente e rollback de grupo. |
| create_passage_group | 20261204040000: wrapper SQL delega exclusivamente a create_passage_group_detailed, passa sete argumentos originais e quatro NULL de metadados. | Provar paridade de autorização e resultado do wrapper, inclusive revogação. |
| allocate_passenger_for_day | 20261204060000: identidade, permissão operacional canônica, passagem/veículo/dia/passageiro travados e mesmo evento; responsável alocado, grupo no mesmo veículo, ponto obrigatório; delega allocate_passenger (contextual M79). | Provar J07 por assinatura, última vaga, cobertura, Colo contextual, rollback exato. |
| relocate_travel_group | 20261204060000 + helper atualizado 20261204090000: valida grupo completo, locks ordenados, releitura ativa após lock, mesmo dia/passagem/veículo, permissão operacional, ponto obrigatório; chama relocate_passenger para cada membro. | Provar grupo parcial/stale, duas ordens concorrentes, capacidade e atomicidade de todos os membros. |
| mark_passenger_desisted | 20261204060000: wrapper chama _mark_passenger_desisted_row (corpo 20261204050000), verifica dependentes Colo ativos após mutação; exceção reverte linha e auditoria. Helper autoriza coordenação, ajudante com allocate_passengers ou capitão/ajudante restrito ao veículo. | Provar rejeição de grupo incompleto e rollback, revogação, preservação de check-in/finanças; distinguir flags de check-in da regra de desistência. |
| mark_travel_group_desisted | 20261204060000 + helper 20261204090000: grupo completo após locks/releitura; cada membro autorizado pelo helper de desistência, falha de um reverte todos. | Provar autorização granular de cada membro, ausência de mutação parcial e efeito de corrida stale. |
| substitute_allocated_passenger | 20261204130000: permissão operacional, locks de ambas passagens, evento/veículo, mesmo contexto, responsável Colo, veículo ativo e cobertura financeira; desistência e alocação ou uso de existente, vínculos de substituição e auditoria. | Provar substituto existente, dias/veículos cruzados, preservação financeira e histórico J07. |
| substitute_with_relocation | 20261204120000 + helper 20261204090000: permissão operacional, locks de passagens/veículos, grupo completo e responsável, desistência seguida de realocação atômica, vínculos de histórico. | Provar grupo parcial, concorrência, ausência de perda de vaga e rollback de toda transferência. |
| substitute_new_passenger | 20261204120000: permissão operacional e edição de passagem, locks passagem/evento/veículo, cobertura, deduplicação por lock consultivo, cria Colo por RPC ou novo passageiro e delega substituição, preserva posição. | Provar falta de cobertura, documentos, duplicação concorrente e rollback de pessoa/passageiro/dia/passagem/alocação. |

Fingerprints observados no Database 152020794364 (não equivalem à homologação):
- add_colo_passenger: ecb5ec4e97a6f2f4b27f7b51bc83132b95697f0a799e9976e32ce8477d818357; service_role=true
- remove_passenger_from_passage: 81a4317cdf595dc4af69846808c98561c4ed74e0f98841110ee87e8532619c6d; service_role=true
- replace_passenger_days: 52044103e4fa6508225853d39065472bbf361eddc1d0802e4174aa070050e332; service_role=true
- update_passage_group: a2378a8fd7bbf0ca5af2c2299c4e4ac7db7eb0f507af2285ff2f7987181f67e4; service_role=true
- create_passage_group_detailed: 2d6ba9fccc60050df06f3ce5026e3f084af24ccb753b8319cad67d97f0f87358; service_role=true
- create_passage_group: 661b8ee9331ae4f70b78d621219ca653623ce7ba54be5c1fa4f9783b49eff771; service_role=true
- allocate_passenger_for_day: e7f85d217daf1bbe833d40530c5101e3e5842e888d8189b050d8addcbd83a0c2; service_role=true
- relocate_travel_group: 6d2f3c42eedfc0bf42104b6ecf033f3354312a33a30c062d9095a726be38612b; service_role=true
- mark_passenger_desisted: 3b5bc4268d7313cedf611f37a05c7823e024f8d2ba1fb5575ac6bc32c0bf846a; service_role=true
- mark_travel_group_desisted: a65124c186ede5a6b3a562be56e09a5630e54beb748b2f51343763233c7f8ae1; service_role=true
- substitute_allocated_passenger: e10a61f234f32cd8c718eaa4a3ef12732c29cbf8137cf6ee7b50b995341fd45d; service_role=true
- substitute_with_relocation: 1ad835c74ec0a2b8bd7599f19941d44dd53c328dce4bcc4e5df2f5b8a005342c; service_role=true
- substitute_new_passenger: b97b016ff12f25f76f1cfb2b11c07b357806c51b2e33b47b0debcc427f5ded46; service_role=true

59/77 revisões preliminares, 18 restantes. Contagem condicionada à integração deste lote. Nenhuma mudança de código, migration, ACL, RLS ou ambiente hospedado. Database 49402797831 e Realtime 49402797966 cancelados antes de completar. No HEAD 7b99cf5, sete jobs verdes e quatro ainda ativos na última consulta; preservar HEAD até finalizar. O novo diagnóstico R612_EARLY_COMPONENT ainda não possui resultado confirmado. Este lote é preparado como commit candidato sem atualização de ref, para não cancelar CI em execução. Não declarar homologação individual nem CAPTURE corrigido.


## Checkpoint 7b99cf5 — CI integral aprovado

Database 152061764304: 77 registros de catálogo, R612_FINGERPRINT_BASELINE exact=77 differences=0 service_acl_exact=true; candidatas HTTP, identidade, oito corridas de convites, revogação idempotente, designação granular e rollbacks exatos. Firebase 152061790269 e Keystore 152061562193: cache exato, APK isolado debug/release, gates offline e instrumentação/F3 aprovados. Realtime 152061788560: 12/12 CAPTURE, 25013/251, 14 paridades M83, J01–J11, M81/M84 integradas e rollback exato; 6/6 workflows, 11/11 jobs. A original: 5553/5585/5569 ms; B: 3561/3568/3515; C: 3234/3285/3218; D: 3571/3548/3625. Warm original 4072 ms; M82 instalado 816 ms. Contexto completo JSON 877.590 ms, com sub 468.079 ms, mínimo 568.213 ms, completo reutilizado 801.847 ms. Componentes original/M82 roots 257.562/90.404 ms; days 2225.778/362.508 ms e buffers 260209/75272; allocations 1190.179/814.272 ms. R612_EARLY_COMPONENT não acionado no caminho verde, não homologar seu caminho de falha. Instabilidade histórica 57014 não definitivamente resolvida. Nenhum timeout, volume, hash ou contexto alterado.

## Lote 10 — eventos, equipe, pessoas e dispositivos (18 revisões preliminares adicionais; 77/77)

| Função | Fonte e controles examinados | Prova individual pendente |
|---|---|---|
| can_manage_congregation_people | 20261201120100: identidade, admin ou permissão de registro/edição em evento do ambiente; predicado sem DML. | Provar escopo entre congregações, revogação e efeito de permissão por evento sobre cadastro compartilhado. |
| can_view_person | 20261201120200: nega nulos; autoridade de cadastro retorna true antes de verificar vínculo da pessoa; alternativa financeira verifica comprador/passageiro/responsável no ambiente. | Testar IDs misturados no predicado e RLS real; distinguir resposta booleana de exposição de registro, verificar consumidores. |
| create_transport_event | 20261201120100: auth.uid, datas/tarifa, admin ativo explícito ou única congregação administrativa inferida; cria evento OPEN, dias e auditoria. | Negativas cruzadas, concorrência com revogação, limites de datas, rollback de dias e evento. |
| update_transport_event | 20261110000000 + path endurecido 20261130180000: lock exclusivo, coordenação, datas/tarifa, impede remover dias com passageiros; atualiza flags/status e sequência de dias, audita. | Verificar transições de estado inclusive reabertura de arquivado, triggers de cobertura M79, revogação e preservação de histórico. |
| get_event_team_details | 20261110000000 + path 20261130180000: membro do evento, leitura de event_staff legado com perfil/email/veículo e flags; nenhum DML. | Verificar escopo de dados pessoais e distinção entre flags legadas exibidas e autoridade efetiva do modelo novo. |
| remove_event_staff | 20261201120200: coordenação, impede remover último coordenador legado, DELETE e auditoria; contagem sem lock explícito. | Provar concorrência das remoções, não reativação de fallback e sem confundir remoção de equipe com revogação de atribuições. |
| update_staff_permissions | 20261110000000 + path 20261130180000: coordenação, staff do evento, itera JSONB e upsert de permissões legadas; sem allowlist explícita no corpo. | Testar JSON inválido e chaves desconhecidas, sem elevação efetiva no modelo novo; regra do legado puro e rollback. |
| open_notification_device_context | 20261211020000: gate beta fail-closed antes de delegar impl; 20261205030000: sessão/membership, lock, proprietário, impede downgrade de secure_mode e invalida geração ao trocar ambiente. | Negativa beta e bypass de impl, sessão revogada, troca A-B-A e ausência de destino real. |
| register_notification_device | 20261211013000: wrapper beta fail-closed; impl 20261205030000 valida sessão/membership, geração/revisão, plataforma/token, lock, impede downgrade; hash e reserva lógica. | Provar negativa beta, exclusividade, expiração, revisão obsoleta, sem envio real. |
| begin_notification_device_proof | 20261211013000: wrapper beta; impl 20261205030000 usa contexto/consentimento, limites de tentativas, desafio com expiração e segredos cifrados; retorna ID sem nonce/token. | Provar consentimento, replay, concorrência, limites, ausência de envio real e ACL do impl. |
| complete_notification_device_proof | 20261211013000: wrapper beta; impl 20261205030000 trava desafio da sessão, valida contexto, entrega, prazo, hash nonce e consentimento; revisão e takeover simulado. | Provar repetição, desafio alheio, revogação, takeover e invalidação da prova. |
| select_secure_notification_device_context | 20261211013000: wrapper beta; impl 20261205030000 exige sessão/membership, lock, geração/revisão e proprietário; ativa secure_mode sem reaproveitar token. | Provar downgrade negado, geração A-B-A, ACL do impl e revogação. |
| set_notification_device_consent | 20261211013000: beta bloqueia concessão, não bloqueia retirada; impl 20261205030000 exige contexto, nega NULL, incrementa revisão e registra consentimento concedido. | Provar revogação de consentimento no beta fechado, revisão e invalidade da prova anterior. |
| notification_device_context_status | 20261205030000: sessão exigida, leitura apenas do binding próprio, retorna metadados geração/revisão/secure/closed sem token. | Provar identidade, ausência de sessão e contrato de resposta sem segredos. |
| clear_notification_device_context | 20261205030000: sessão e lock; limpa apenas contexto próprio do ambiente, não fechado e não secure_mode, incrementa geração e limpa dados lógicos. | Provar que limpeza antiga não afeta contexto seguro ou alheio, revogação e A-B-A. |
| clear_secure_notification_device_context | 20261205030000: sessão/lock, proprietário e ambiente, geração exata, revisão não negativa e menor/igual à atual; limpa e incrementa geração. | Provar saída mesmo após rotação na mesma geração, rejeita A-B-A antigo, sem mutação cruzada. |
| close_notification_device_session | 20261205020000: sessão, lock, upsert fechado, incrementa geração e limpa token/ambiente. | Provar vínculo da sessão a auth.uid, impossibilidade de reabertura, repetição e revogação. |
| unregister_notification_device | 20261205020000: sessão, lock, proprietário, ambiente, geração/revisão exatas e não fechado; limpa dados lógicos e incrementa revisão. | Provar limpeza com beta fechado, revisão stale, isolamento e efeito sobre prova/entrega. |

Fingerprints observados no Database 152061764304:
- can_manage_congregation_people: 9d77239c61cec6cbfcd479b33e16cca52664bd074987787587e7787a65555d7b; service_role=true
- can_view_person: b131dc54b5998eaa6d5d939aac189762f35c9ec673b4d771f4b5e092ec8f2d0d; service_role=true
- create_transport_event: b47d80806e4bc40d9cdc910ccd8902ee359f262c5294e89d20042e15edf027fe; service_role=true
- update_transport_event: 3575972cd2f49e9675332e5b73ca1234c95dde4a41f11f9faeb08e393d242d79; service_role=true
- get_event_team_details: 7fbd5d81ce687ed24cb04f06413fdb0c26a9fae7fb91ec0df88ff02ac50d7d7f; service_role=true
- remove_event_staff: 6308f428eecc8cd9d59a4c58c9b92c2b9b3d874c2184a90fd5af4170429f6098; service_role=true
- update_staff_permissions: b45f4ee02869c37d03576ba676b647ab12e4c395fabfdf40119997f0a7344e58; service_role=true
- open_notification_device_context: 1e32b24b78552cc02b5a0e5796a2f061955c30ec49f5c86c6b3804ad57f58c42; service_role=false
- register_notification_device: 4ad07c63fb92627bf3d6b4f8a0e5b3b17525097dd914afc91164615d508d1adc; service_role=false
- begin_notification_device_proof: 621e3638cced645f0afdb487c85b6c7ebfd931e18175d59d11e276713cee1424; service_role=false
- complete_notification_device_proof: 4edf6bdba0b0581269d537d57e9648704ea063afb428a3276fcd57e92bb75de0; service_role=false
- select_secure_notification_device_context: 7763a9d9391a3acc04eb6840b17bc2f287be7bc23e9a82e4deed856e652a2832; service_role=false
- set_notification_device_consent: 7d5a655bc4971b9cd43e4971804dc858982cb7cda4c4aec52381fbe651aeb41a; service_role=false
- notification_device_context_status: 207706c441758d22aab4e6d5915b30031674fba2ee6036d010412dc1d205b58d; service_role=false
- clear_notification_device_context: e1d28f520c938b9223450365f2cc41a87487cfb85500c9388accc0a8ba3e3074; service_role=false
- clear_secure_notification_device_context: 34a2e2fe0655799e3dc5479887a719c27c1073128304727f0b531dfd4ab36590; service_role=false
- close_notification_device_session: bdb7f155a21d1a163272fa4431c108b78cd69e0e8e7e63ce82bcc5ea8be9bd30; service_role=false
- unregister_notification_device: d6490f7d6f740a77b1d08702bdf196c836ec1eb9231a573f1f7950c5896b9e1f; service_role=false

Inventário comparado com o documento anterior: exatamente 18 nomes restantes das 77 assinaturas distintas, sem duplicação. 77/77 revisões preliminares de código documentadas; nenhuma homologação individual definitiva inferida a partir do catálogo. Próxima etapa: vincular provas comportamentais existentes por assinatura, fingerprint e marcador, desenvolver casos ausentes em stack descartável, especialmente concorrência de equipe legada, escopo de pessoas e wrappers beta, e manter controles fail-closed. Nenhuma alteração em código, migrations, ACLs, RLS ou ambientes hospedados. M84 não instalada fora de CI. R7/F5 não iniciadas.


## Matriz comportamental — primeira vinculação

docs/r612-security-definer-behavior-matrix.json contém 77 assinaturas, fingerprints e seis dimensões por função. Indexadas 12 das 46 suites pgTAP aprovadas; referências são pistas, não homologação automática. Nove funções com asserções explicitamente vinculadas. Novo gate descartável supabase/ci/r612_priority_behavior_proof.sql: escopo RLS de pessoas, equipe legada, escrita de permissões, não reativação após revogação, status de dispositivo/sessão expirada, rollback de fixtures. Claims sintéticos sob authenticated; não substitui HTTP assinado. Gate adicional preserva 1075 pgTAP e 83 migrations, verifica fingerprint novamente. Ainda não executado. R612_EARLY_COMPONENT inalterado.


## Segunda vinculação comportamental

Database 152070903970: 46 suítes / 1075 pgTAP aprovados; catálogo exact=77 differences=0 service_acl_exact=true. Indexadas as 34 suítes restantes, total 46/46, 55 funções com referências diretas de fonte. 15 funções com 23 dimensões de prova explícita; demais permanecem pendentes. Identificado que create_sct_environment_test.sql tem provas de catálogo/ACL e pass() declarativos, não prova runtime. Preservar distinção de provas de candidatas e definições históricas. Nenhuma migration alterada. O gate prioritário permanece pendente de execução.


## Realtime 152070904046 e correção candidata J11

HEAD 48c0355: 10/11, falha J11 linha 399 (canExportVehicleList). M82 1314 ms, warm original 7725 ms, quatro diagnósticos de contexto passaram; CAPTURE A/B/C/D não alcançado. R612_EARLY_COMPONENT não acionado. M84 integrada e rollback exato passaram apesar da falha SDK. Hidratação operacional lista somente eventos não arquivados por padrão; J11 dependia de snapshot pré-arquivamento. Candidato exige refresh e negativa operacional, consulta explícita assinada p_include_archived=true e vínculo veículo/evento, nova confirmação de ACL, contexto histórico restrito ao teste usando resolver existente e sem atribuição artificial. Não muda produção, nem amplia permissões ou prazo. Necessita CI para confirmar causa e correção.

Novo gate create_sct_environment: chamadas reais SQL authenticated com claims sintéticos, valida identidade ausente, nome inválido, normalização, admin próprio, segunda criação negada, isolamento, grafo e auditoria, rollback de subtransação e fixtures. Concorrência multissessão ainda pendente; não confundir serialização declarada com prova real. Sem alteração dos 1075 pgTAP históricos ou migrations.


## Checkpoint e3788ca — evidência SQL e nova falha CAPTURE

Database 152084472064 aprovou R612_PRIORITY_BEHAVIOR e R612_CREATE_ENV, 1075 pgTAP, 46 suites e fingerprints exatos antes/depois. Matriz: 21 funções com 40 dimensões de prova vinculadas; nenhum status definitivo automático. Novo teste concorrente de criação de ambiente em duas sessões prova commit/duplicação e rollback/segunda criação, espera de lock real e grafo único; ainda não executado, fixtures descartadas no cleanup obrigatório. Realtime 152084472090 falhou em CAPTURE histórico 57014 (8008 ms); M82 1486 ms, 25013/251. R612_EARLY_COMPONENT: days 5158.283/1136.822 ms, mesmos 142871 buffers; allocations 4343.767/941.313 ms, 99235/99077 buffers; nenhuma leitura de disco/temporário e sem vazamento de snapshot. Contraste JWT completo vs completo+sub é diagnóstico, não substituição do contexto real. Forte indício de custo de resolução de identidade; causa interna não comprovada. M84 integrada e rollback exato novamente aprovados. J11 candidata não alcançada. Preservar gates históricos, M82/M83 e oito segundos.


## Checkpoint 144ae296 — rastreabilidade e validação complementar

Database 152707074473: R612_PRIORITY_BEHAVIOR, R612_CREATE_ENV e R612_CREATE_ENV_RACE commit/rollback aprovados; inventário e fingerprint exatos. Realtime 152707073540: J11 aprovada, 14 paridades M83 emitidas, M84 integrada e rollback exato aprovados, mas CAPTURE A reprovado (8027/8005/8005 ms). Total 5/6 workflows, 10/11 jobs conforme relatório do operador. R6 permanece aberta. Revisão documental das 47 referências da matriz nos sete arquivos e commits exatos: 28/28 intervalos válidos e 19/19 marcadores únicos. Localização estruturada adicionada; marcadores continuam sendo a referência primária, line_hint apenas auxiliar. Dois registros de concorrência de criação de ambiente vinculados à mesma dimensão já executada; agora 41/462 dimensões vinculadas, 421 pendentes de aplicabilidade ou evidência. Nenhuma função promovida a homologada. Regressão offline de aceitação do log CAPTURE 12/12 em cópia local do verificador, sem banco; verificador original não alterado. CI do novo código ainda não executado. Nenhuma modificação em migrations, SQL de produção, RLS, Auth ou ambientes hospedados.
