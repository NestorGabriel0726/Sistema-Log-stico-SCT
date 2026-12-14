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
