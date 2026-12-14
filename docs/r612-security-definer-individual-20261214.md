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
