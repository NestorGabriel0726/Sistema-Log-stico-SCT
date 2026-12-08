# F4 — Revisão dos limites e retenção das reservas I14

Baseline homologada: 74eb2830e5c03def742f32ddeff6982d420ebee5. Escopo: somente reservas privadas do diagnóstico I14. Não é uma política de retenção de passageiros, eventos, pagamentos ou outros dados do SCT.

## Estado encontrado

- `sct_enrollment_private.reserve` usa a sessão e associação ativa sob bloqueio, aceita TTL de 1 a 300000 ms e limita a oito reservas RESERVED/VERIFYING não expiradas por conta e ambiente.
- O limite é de simultaneidade, não de emissões acumuladas. Expirar, rejeitar ou revogar uma reserva libera capacidade; não impede novas emissões sucessivas.
- A chave primária de instalação, o hash de nonce único e o identificador único da tentativa retêm barreiras contra reutilização. Expiração impede claim; finish exige estado VERIFYING, tentativa/chave, sessão e revisões válidas. Revogação não apaga a linha.
- A tabela mantém registros expirados e terminais, inclusive identificadores de conta/ambiente/sessão, chave pública e evidências de confiança quando existentes. Não há processo de descarte ou compactação nem limite histórico. Não há nonce em texto claro, FID, chave privada, JWT ou cadeia de certificados nessa tabela.
- A restrição de oito reservas tem evidência de concorrência no PostgreSQL descartável com o isolamento usado pelo CI. Não estender essa conclusão a configurações de transação ainda não testadas.

Fontes: migration 20261207232803_r36f4_enrollment_persistence.sql, migration 20261208000905_r36f4_enrollment_service_identities.sql, testes tool/ci/r36f4_i14_persistence_candidate_test.mjs e workflow supabase-database-validation.yml.

## Decisão desta revisão

Preservar os limites atuais e todas as barreiras anti-replay; não executar DELETE ou redefinir estados antigos. Não inventar período definitivo de retenção nem quota de emissão de produção sem dimensionamento. A retenção indefinida da linha completa não é solução final de minimização de dados.

Adicionar quatro regressões obrigatórias no gate de persistência existente: TTL de fronteira; unicidade após expiração; unicidade de nonce/tentativa após revogação; recuperação de capacidade com isolamento entre contas e preservação do registro revogado. Total esperado: 11 casos de persistência, distintos dos 25 casos integrados da composição restrita. Resultado pendente até CI.

## Próxima intervenção delimitada

1. Definir e testar uma quota de emissão por janela para conta/ambiente que não possa ser contornada por expiração, revogação ou rotação de sessão; dimensionar limites de volume e de concorrência para o piloto sem confundir usuários operacionais com passageiros.
2. Avaliar compactação de evidência terminal após prazo justificado, mantendo marcadores mínimos de instalação, nonce e tentativa que preservem as garantias atuais. Avaliar minimização de identificadores pessoais, retenção e exclusão com segurança; não apagar barreiras simplesmente porque a reserva expirou.
3. Implementar candidato somente em PostgreSQL descartável, com índices e bloqueios apropriados, sem modificar migrations homologadas. Testar fronteiras, concorrência entre sessões, rollback, isolamento e revogação. Somente versionar nova migration conforme o procedimento já adotado, após aprovação do candidato.
4. Exigir os seis workflows verdes no mesmo SHA, com regressões anteriores preservadas. Registrar explicitamente os limites selecionados, justificativa, custo e retenção; nenhuma aprovação de produção será inferida dos testes locais.

Critérios para encerrar esta pendência: quota histórica comprovada sem contorno; tratamento de registros expirados e terminais com minimização e proteção anti-replay; comportamento concorrente comprovado; política de retenção documentada e nenhuma ampliação de acesso. Até lá, a revisão não equivale à homologação de uma política final de retenção.

Sem mudanças hospedadas, credenciais reais, comunicação oficial externa, envios reais, promoção de branch ou início de F5. O roadmap R0–R10 permanece oficial.

## Candidato de implementação — baseline 592ed00 homologada

Decisões experimentais: 32 emissões confirmadas por conta/ambiente em janela móvel de 24 horas, preservando oito ativas e TTL máximo de cinco minutos. O orçamento permite quatro ciclos completos de oito reservas por dia; não é limite de passageiros nem política de produção. Contagem inclui todos os estados, sessões e linhas compactadas dentro da janela; rollback e conflito não contam como emissão. A serialização reutiliza o bloqueio de associação e exige READ COMMITTED (outra isolação rejeitada). O relógio é o do banco, sem timestamp do cliente; saltos de relógio e dimensionamento operacional exigem avaliação antes de produção.

Compactação somente após 24 horas da expiração, até 100 linhas por chamada privada do owner, SKIP LOCKED, sem agendador. Transforma em REVOKED e remove chave pública, revisões/hashes de confiança e timestamp de verificação. Mantém identificadores únicos de instalação, nonce e tentativa, conta/ambiente/sessão e tempos de emissão/expiração para preservar as barreiras e o contrato de escopo. Não há DELETE; portanto crescimento de tombstones e retenção dos identificadores de escopo ainda exigem revisão de volume e privacidade antes de produção. Não promete eliminação física de versões MVCC, WAL ou backups. Nenhum acesso adicional concedido. O candidato SQL roda somente no stack descartável após todos os gates versionados; nenhuma migration histórica alterada. Oito novos casos abrangem quota histórica, concorrência entre sessões, isolamento, rollback, isolamento transacional, compactação, concorrência e ACL. A aprovação é pendente; após aprovação, decidir se o candidato deve ser versionado por CLI local.

### Correção do fixture de envelhecimento — 8054fb6

Database Validation 175: candidato aplicado com sucesso; quatro de oito casos passaram (concorrência de emissão, isolamento de escopo, rollback de emissão/isolamento transacional e ACL/RLS/unicidade estrutural). Casos 1, 5, 6 e 7 interrompidos por SQLSTATE 42601 no helper age(), não por uma asserção de segurança. Corrigida exclusivamente a construção do intervalo no fixture descartável, com inteiro limitado, timestamp único do servidor e verificação da atualização de uma única linha com TTL de um minuto. Os oito casos e as regras do candidato permanecem obrigatórios. Não há evidência suficiente ainda para homologar compactação ou proteção anti-replay após compactação; aguardar todos os gates antes de versionar.

### Aprovação do candidato e preparação do versionamento — 7c52f63

Database Validation 176, reexecução 147642934722: 68 migrations, 1158 pgTAP principais, 18 Deno, 25 integrados, 11 persistência, 8/8 quota/retenção (incluindo 1, 5, 6 e 7), auditoria 7/7. Outros workflows e 12/13 jobs aprovados, 103 protótipos e 1423 Flutter; macOS 147642974418 na fila. Autorização expressa do responsável: prosseguir com o versionamento local da F4 apesar da pendência de plataforma Apple. Exceção de sequência, não aprovação fictícia: manter todos os gates Apple, inclusive iOS já aprovado; homologação integral do SHA ainda pendente. Não altera política de distribuição ou autoriza F5.

Passo CI gera a 69ª migration com o CLI fixado (sem inventar versão), preserva integralmente o DDL do candidato e substitui exclusivamente o guard de aplicação manual (GUC de CI) pelo guard de owner/database, porque o reset local aplica migrations automaticamente. A restrição operacional permanece: apenas reset --local --no-seed em stack descartável. Verifica caminho, hash, 69 registros de migrations, suíte principal pgTAP, 11 casos de persistência e oito de retenção após reset. Arquivo temporário removido ao sair; o próximo commit deve usar exatamente o caminho e hash gerados e repetir os seis workflows sem reaplicar o candidato. Nenhuma migration versionada adicionada ainda, nenhuma aplicação hospedada, grants, agendamento, credencial real ou envio real.

### Consolidação versionada — 1441691

Database Validation 177 e demais cinco workflows, 13/13 jobs aprovados, incluindo macOS/iOS. Reset descartável com 69 migrations, 1158 pgTAP, 11 persistência e 8 retenção; 103 protótipos, 18 Deno, 25 integrados e 1423 Flutter preservados. Arquivo gerado pelo CLI: supabase/migrations/20261208171713_r36f4_enrollment_retention.sql; SHA-256 f55717b5f894feba34b759b75ccc999958f326f6062baf8f9c87d4667caf3ece. Conteúdo reconstruído pelo algoritmo exato do CI e hash conferido antes do commit. Gate verifica hash, registro da migration e oito testes sem reaplicação manual. Suíte integral do novo SHA pendente; sem alteração hospedada, credenciais, envios, F5 ou ampliação do escopo.

### Homologação integral da 69ª migration — 2fc858d

Commit 2fc858de7a75308de85943fa1657ccdb3bdb766c homologado: Database Validation 178 (48136164655), Flutter CI 248 (48136164630), Realtime 136 (48136164618), Firebase SDK Probe 59 (48136164723), Session Gate 59 (48136164930) e Secret Scan 35 (48136164647); 6/6 workflows, 13/13 jobs, 69/69 migrations, 1158 pgTAP principais, 1423 Flutter, 103 protótipos, 18 Deno, 25 integrados, 11 persistência, 8 retenção, 5 builds, 7/7 critérios SQL, 698 arquivos e zero detecções de credenciais de alta confiança. 185 apontamentos estáticos informativos não bloqueantes. Homologação local, não autorização de produção.

A migration 20261208171713_r36f4_enrollment_retention.sql, SHA-256 f55717b5f894feba34b759b75ccc999958f326f6062baf8f9c87d4667caf3ece, foi aplicada pelo reset normal; oito casos aprovados sem reaplicação manual. Quota experimental de 32 emissões/24h, oito reservas ativas, TTL de cinco minutos e compactação 24h após expiração, até 100 linhas, preservados. Sem DELETE, agendamento ou grants adicionais. Limitações de volume e privacidade mantidas. Nenhuma aplicação hospedada.
