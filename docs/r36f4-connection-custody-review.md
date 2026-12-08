# F4 — Revisão da conexão e custódia definitivas

## Baseline e evidências

Commit 2fc858de7a75308de85943fa1657ccdb3bdb766c homologado: Database Validation 178 (48136164655), Flutter CI 248 (48136164630), Realtime 136 (48136164618), Firebase SDK Probe 59 (48136164723), Session Gate 59 (48136164930) e Secret Scan 35 (48136164647); 6/6 workflows, 13/13 jobs, 69/69 migrations, 1158 pgTAP principais, 1423 Flutter, 103 protótipos, 18 Deno, 25 integrados, 11 persistência, 8 retenção, 5 builds, 7/7 critérios SQL, 698 arquivos e zero detecções de credenciais de alta confiança. 185 apontamentos estáticos informativos não bloqueantes. Homologação local, não autorização de produção.

69ª migration: `supabase/migrations/20261208171713_r36f4_enrollment_retention.sql`.
SHA-256: `f55717b5f894feba34b759b75ccc999958f326f6062baf8f9c87d4667caf3ece`.

## Escopo auditado

- `tool/ci/r36f4_restricted_pg_connection.mjs`: psql com Bind, allowlist fechada, duas identidades independentes, transações por operação, sem pool/reuso, limites de conexão, erro sanitizado, encerramento do processo, TLS verify-full e inspeção pg_stat_ssl. Destino exclusivamente loopback. Passfile Linux 0600 desvinculado antes de receber senha, descritor fechado pelo pai após spawn. Credenciais temporárias ficam na memória do processo JS; não há prova de eliminação de memória, proteção contra processo privilegiado ou de mesmo UID.
- `tool/ci/r36f4_restricted_official_diagnostic.mjs`: composição privada sem listener; opt-in explícito, verificação de sessão por executor restrito após assinatura, vinculação da conta/sessão/ambiente, hash de fonte e finalização transacional. Nenhuma autorização operacional.
- Migration 20261208000905: papéis NOLOGIN separados de publicador/verificador, sem grants de cliente ou acesso direto às tabelas privadas; wrappers estreitos, search_path vazio e validação de papel/identidade. Migration de sessão 20261208012131 e quota/retencao 20261208171713 preservadas.
- O teste TLS atual usa logins temporários de CI, CA descartável e psql local. Não equivale à disponibilidade de psql, /proc, TLS ou custódia de segredos em runtime hospedado.

## Contrato para implementação definitiva (candidato, não provisionamento)

| Frente | Critério obrigatório | Evidência atual |
|---|---|---|
| Identidades | Publicador e verificador distintos, privilégio mínimo, sem owner/service_role; provisionamento separado do cliente, ACLs verificáveis | Contratos locais aprovados; identidades definitivas pendentes |
| Endpoint/driver | Endpoint fixado por configuração confiável; driver compatível com runtime e rede escolhidos; parâmetros vinculados, TLS com hostname/CA verificados, sem fallback, sem destino vindo do usuário | psql loopback aprovado; runtime/endpoint definitivos não demonstrados |
| Custódia | Segredo somente no processo autorizado, nunca em cliente, URL, argv, log ou repositório; acesso mínimo, rotação e revogação auditáveis, expiração e falha fechada | Descritor local aprovado; provedor definitivo e ciclo de vida hospedado pendentes |
| Ciclo de vida | Senha anterior não autentica novas conexões após rotação; expiração, revogação de papel e NOLOGIN impedem operações posteriores; independência dos papéis | Três testes adicionais descartáveis, pendentes de CI |
| Sessão/transação | Transação independente com SET LOCAL, limites de concorrência e prazos; sem retry automático de commit ambíguo; cancelar ou encerrar conexões e não reutilizar contexto | 25 casos aprovados; cancelamento/isolamento no runtime definitivo pendente |
| Observabilidade | Erros sanitizados, sem logs de segredos; revisão independente dos controles e evidências negativas | CI aprovado; revisão final pendente |

O contrato não escolhe provedor ou driver definitivo sem evidência do runtime e do endpoint autorizado. Avaliar conexão direta TLS como hipótese, sem assumir que a configuração de rede do ambiente final permita seu uso. Não substituir por owner, service_role ou pool que altere semântica transacional. Nenhum serviço exposto, acesso remoto, token real ou dependência nova nesta revisão.

## Próxima prova local

Os 25 testes integrados existentes permanecem intactos. Três casos acrescentados ao mesmo gate (28 total) criam papéis aleatórios apenas no PostgreSQL descartável: rotação de senha do verificador, expiração da senha do publicador e revogação de associação/NOLOGIN do verificador. Validam novas conexões e independência dos papéis, não revogação instantânea de conexões preexistentes nem rotação automática de um secret manager. Nenhuma mudança no transporte, nas migrations, no mecanismo de custódia ou nos grants persistentes. Cleanup remove logins temporários. Aguardar resultados reais do CI antes de homologar.

## Encerramento

Ainda pendentes: seleção validada do driver/runtime e endpoint definitivos, custódia e identidades provisionadas sob autorização futura, compatibilidade oficial CRL/JWKS, hardware físico, revisão independente e matriz final. As restrições impedem comprovação real desses pontos nesta intervenção. Não transferir requisito para F5/F6 automaticamente; F4 permanece aberta. R0–R10 preservado. Nenhum ambiente hospedado, credencial real, envio real, promoção de branch ou F5.

## Homologação da prova de ciclo de vida — 99f8858

Commit 99f88583ebaac53a5e813964520668e04a70f969 homologado localmente: Database 179 (48167688942), Flutter 249 (48167688870), Realtime 137 (48167688858), Firebase 60 (48167689023), Session Gate 60 (48167688774), Secret Scan 36 (48167688804); 6/6 workflows, 13/13 jobs, 69 migrations, 1158 pgTAP principais, 1423 Flutter, 103 protótipos, 18 Deno, 28 integrados (25 preservados + 3 ciclo de vida), 11 persistência, 8 retenção, 5 builds, 7/7 critérios SQL e 699 arquivos/0 detecções de alta confiança. Logs TAP: casos 24–26 de rotação, expiração, revogação e NOLOGIN aprovados; nenhuma falha, skip ou cancelamento. Firebase debug/release, contratos FID, manifesto sem permissão de rede/inicialização automática e checkout intacto aprovados. Nenhuma autorização de produção.

## Revisão de opções e preparação da prova de driver — 08/12/2026

Documentação consultada: https://supabase.com/docs/guides/database/connecting-to-postgres ; https://supabase.com/docs/guides/functions/connect-to-postgres ; https://supabase.com/docs/guides/platform/ssl-enforcement ; https://supabase.com/docs/guides/functions/secrets ; https://supabase.com/docs/guides/database/postgres-js ; https://github.com/porsager/postgres/blob/v3.4.10/package.json ; https://github.com/porsager/postgres/blob/v3.4.10/README.md ; https://github.com/porsager/postgres/blob/v4.2.0/package.json . Changelog Supabase consultado: https://supabase.com/changelog.md . Nenhuma fonte oficial CRL/JWKS consultada; somente documentação pública.

| Opção | Decisão de escopo |
|---|---|
| psql/libpq loopback | Baseline descartável aprovada, não depender de subprocesso ou /proc em Edge Runtime. |
| Postgres.js 3.4.10 | Candidato de prova: versão exata, manifesto upstream sem dependências de runtime, upstream inclui testes Deno. A série 4.x mais recente não é adotada automaticamente: manifesto 4.2.0 não declara teste Deno. Nenhuma versão é declarada segura ou compatível sem revisão de integridade, advisories e testes. |
| Conexão direta TLS | Referência inicial para provar semântica existente sem pooler; acesso IPv6 ou add-on IPv4 depende do ambiente final. |
| Pooler sessão/IPv4 | Alternativa condicional; identidade customizada, isolamento, revogação, TLS e compatibilidade precisam de prova própria. |
| Pooler transacional | Documentação recomenda para Edge/serverless, mas prepared statements e estado de sessão têm limitações; não adotar por padrão nem flexibilizar SET LOCAL e transação por operação. |
| Custódia | Segredos exclusivos server-side para cada papel, entregues por configuração confiável, sem senha em URL/argv/log, sem credencial owner/service_role; provedor definitivo e rotação real não demonstrados. |

A tentativa de consultar metadados do npm no ambiente local falhou por DNS (EAI_AGAIN); não há Deno, psql ou Docker local disponível. Próxima prova em CI: resolver exclusivamente metadados públicos de postgres@3.4.10, em diretório descartável e ambiente limpo, sem scripts, sem instalar dependência e sem conexão ao banco pelo driver candidato. Gate exige lock v3, exatamente um pacote, versão fixa, URL pública exata e integridade SHA-512; emite lock base64 e SHA-256 verificáveis para consolidação. O manifesto é isolado em tool/ci/r36f4-driver-candidate; não faz parte do Flutter ou do runtime. Antes de instalar, conferir integridade e proveniência, revisar advisories e incorporar lockfile exato. Em seguida, teste descartável no Deno fixado com rede limitada ao loopback, TLS estrito, autenticação dos papéis temporários e Bind, transação/SET LOCAL, limites/cancelamento e fechamento sem reuso; negativos de CA/hostname e ciclo de vida. Sem nova dependência instalada nesta intervenção, sem endpoint hospedado e sem autorização de produção. A geração do lock não equivale a homologação do driver. Sem F5.

## Correção da resolução isolada — 25f4635

Database Validation 180 (147848140468): 69 migrations, 1158 pgTAP principais, 18 Deno, 28 integrados (incluindo rotação, expiração e revogação), 11 persistência, 8 retenção, 7/7 auditoria SQL aprovados. Falha exclusivamente na inicialização do npm: `double-loading config "/dev/null" as "global", previously loaded as "user"`. Nenhum lock ou digest emitido. Session Gate 61: Android Keystore 147848139744 falhou antes da instrumentação devido a HTTP 429 Maven Central na resolução Kotlin/Gradle; os outros dois jobs passaram, incluindo 103 protótipos. Realtime 138 e Secret Scan 37 aprovados (700 arquivos, zero detecções de alta confiança). Flutter 250 e Firebase 61 pendentes na consulta; 1423 Flutter e builds Web/Windows confirmados. Baseline homologada permanece 99f8858.

Correção: arquivos npmrc distintos, vazios, em diretório temporário com umask 077; env -i, registry fixado, sem scripts, sem audit, sem instalação. A leitura de configuração com npm 10.9.2 em ambiente local foi validada. O gate adicional baixa somente o arquivo público fixado, limitado a 4 MiB, sem extrair ou executar, e compara SHA-512 real do arquivo, integridade declarada no registro e lockfile, registrando SHA-256 do arquivo/lock e gitHead quando disponível. Repositório declarado deve ser porsager/postgres; attestation presente/ausente é apenas um indicador, não verificação criptográfica. Antes de consolidar, conferir o gitHead/tag e evidências de proveniência disponíveis e avisos de segurança; não declarar ausência de riscos. Consulta pública em 08/12/2026: https://github.com/porsager/postgres/security/advisories e https://security.snyk.io/package/npm/postgres não apresentavam avisos publicados/diretos; isso não substitui revisão de código, integridade ou consulta de advisories atualizada. O gate permanece obrigatório; nenhum driver instalado e nenhuma conexão por ele. Não alterar versões, dependências Gradle, critérios de instrumentação, migrations ou permissões. F4 aberta, F5 não iniciada.

## Integridade aprovada e prova descartável — 30712ac

Commit 30712acb3d5ccede4a20b998782e623a76ba00d9: Database 181, Realtime 139, Session Gate 62, Firebase 62 e Secret Scan 38 aprovados; sete jobs confirmados no SHA, 69 migrations, 1158 pgTAP principais, 103 protótipos, 18 Deno, 28 integrados, 11 persistência, 8 retenção, 7/7 auditoria SQL, 700 arquivos e zero detecções de alta confiança. Flutter CI não localizado no SHA apesar do trigger push da branch; seis jobs não confirmados, causa não demonstrada. Baseline integral permanece 99f8858. Critérios de segurança disponíveis aprovados; avanço exclusivamente da prova descartável independente do Flutter, sem homologação fictícia.

Lockfile exato recuperado do Database 181 (147852539219), 725 bytes, SHA-256 e238e37b9a5af0fd1872b01c219be119aeb507983f1d85dcf0f3de27c2949a05; pacote SHA-256 6299c44a79964dbe22b0543a77a38d6999e083e2e2be47e117fb200a124e0f8d e SHA-512 sha512-BqCyGqTstLoPKOVRaSRpMfxqyLo7vT0Emnj2w+qUBXoMotWHHj9Vau7+7zYkqaY6OgNAJHGxo59OrcUnOqqJnQ==. Metadados npm identificam porsager/postgres e gitHead 9c97c320de1da6dd8659ca18eb146a3eefcc7288 correspondente à tag v3.4.10. Sem atestação criptográfica da publicação: hashes e gitHead não comprovam por si sós cadeia de build do mantenedor. Somente candidato CI, não aprovação de produção.

Prova separada no Deno fixado: nove marcadores obrigatórios, 1 TLS e papéis independentes; 2 CA incorreta; 3 hostname incorreto; 4 fronteiras ACL; 5 isolamento de contas e parâmetros vinculados; 6 rollback e anti-replay; 7 rotação; 8 revogação de membership; 9 NOLOGIN. A instalação npm ci em diretório descartável só ocorre após revalidar arquivo, lock e gitHead, sem scripts ou auditoria remota. O processo Deno usa rede restrita a 127.0.0.1:54322, sem permissão subprocesso ou escrita, cache local, credenciais temporárias por stdin e erros redigidos. O owner fica no harness apenas para setup, observações e cleanup; não é passado ao driver. Nova conexão por operação, transação e SET LOCAL, TLS estrito com CA e hostname fixos, sem reuso entre operações, prazos e limite de uma conexão por cliente. Os 28 testes anteriores são intocados; CA pública descartável é copiada para o gate posterior, não chave privada. Nenhum endpoint hospedado, credencial real, acesso a CRL/JWKS externos ou F5. Deno, psql e Docker indisponíveis neste ambiente de edição: execução real depende do CI. A prova não é adaptador operacional, não prova cancelamento em runtime final, nem custódia definitiva ou revogação instantânea de sessões preexistentes.
