# R5.3-C2/C4 — candidato SQL contextual e contrato Flutter

## C1: evidências executadas

Database #348 [job 150363377832](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48892776893/job/150363377832), HEAD `8e1fef456230d08113e9b98d2c5f34e14e03ed1b`: sucesso. 78/78 hashes históricos, 637 arquivos rastreados, 337 linhas R53_SOURCE, 42 rotinas candidatas, 2 views, 16 triggers e uma dependência catalogada da função unária (view de capacidade). A função unária e as cinco rotinas consumidoras diretas são exatamente as listadas no catálogo. A sexta rotina alterada no candidato é o trigger de alteração do evento, necessário para bloquear sobrelotação após alteração de início/idade mínima. `_check_passage_finance` vigente não contém o bloqueio obsoleto `COLO_CANNOT_OCCUPY_SEAT`; não reescrever. 1075 pgTAP e 46 arquivos no M78. Push OFF.

Realtime #307 [job 150363377413](https://github.com/NestorGabriel0726/Sistema-Log-stico-SCT/actions/runs/48892776884/job/150363377413): falhou de forma independente no estágio histórico `r42c2b_root_volume_capture`, código 57014, 8007 ms, acima do limite de 8000 ms. A jornada R5.2/R5.3 executou em teste separado e emitiu o diagnóstico de assento bloqueado. Não atribuir a regressão a este candidato (ainda não existia); não aumentar limites, não declarar causa de desempenho resolvida. Os outros cinco workflows terminaram com sucesso; esta consulta não leu novamente todos os logs dos dez jobs.

## C2: implementação SQL candidata

Arquivo `supabase/ci/r53_contextual_colo_seat_occupancy_candidate.sql`: uma instrução atômica DO, que poderá ser promovida sem reescrita para a migration versionada depois dos gates. Conferência exata dos hashes de seis rotinas instaladas, identidade e propriedades integrais pg_proc excluindo apenas prosrc; hash e propriedades/colunas da view; sem ampliar ACL/owner/search_path, sem editar funções financeiras ou snapshots R4. Usa a regra de isenção por idade existente para contexto válido e ocupa conservadoramente diante de contexto ausente/inválido. Bloqueia instalação se houver dados Colo inválidos ou sobrelotação preexistente; locks de instalação NOWAIT, sem correção silenciosa de registros. Preserva locks canônicos dos RPCs, muda o predicado de ocupação e protege transições in-place e alterações de início/idade do evento. Mantém assinatura unária histórica apenas para compatibilidade M78, verifica ausência de chamadas unárias nos corpos instalados e dependência da view contextual. Não concede acesso financeiro.

O candidato usa o mesmo contrato de cobrança para datas válidas; contexto inválido (inclusive nascimento posterior ao evento) conta vaga conservadoramente. A função histórica de cobrança não foi alterada. A promoção definitiva deve fechar a validação de entradas inválidas no cadastro/edição e mudança do evento, sem alterar silenciosamente centavos de registros históricos.

## C4: prova transacional candidata

`supabase/ci/r53_m79_candidate_preflight.sql` usa fixture local real e RPCs de criação, pagamento explícito e alocação. Demonstra instalação incompatível rejeitada com P0001, restauração exata de catálogo e dados, instalação compatível, preservação integral de linhas e centavos, limites etários e contexto inválido, view com total de pessoas/Colo/assentos independentes, ACL, rejeição de Colo pagante em ônibus cheio, Colo isento junto do responsável, redução de capacidade e realocação de grupo rejeitadas atomicamente, evento tarifa zero, mudança de idade mínima e nascimento rejeitadas quando incompatíveis. Injeta P0001 depois de DDL e mutações e compara catálogo e dados com snapshot M78 não trivial. O teste externo exige exatamente dois erros intencionais e cinco marcadores, além de verificar 78 migrations, ausência da função candidata e Push OFF após ROLLBACK. Nada é instalado permanentemente na stack por este preflight.

## C3: contrato puro Flutter (parcial)

`PassengerDomain.occupiesSeatInContext`, Passenger/PassengerDraft.occupiesSeatForEvent e dez testes novos (contagem planejada, não ainda confirmada). Regra contextual por data civil, mínimo zero, tarifa zero, aniversário segundo dia, bissexto, contexto ausente/inválido e evento divergente; testes de paridade com cobrança para dados válidos. Nenhum consumidor operacional foi migrado nesta intervenção, evitando desencontro com M78. O getter histórico permanece temporariamente. Antes da promoção, migrar todos consumidores inventariados: LocalAppStore (incluindo edições de idade/início, alocação e substituições), contadores, snapshot, queries, UI e textos. A contagem da categoria Colo é independente do total de vagas; revisar os testes antigos que afirmam expressamente que Colo pagante não ocupa vaga, por exemplo `fase_e1b4_allocation_financial_gate_test.sql` e `colo_domain_e1_test.dart`. Preservar as provas financeiras e operacionais antigas e justificar cada expectativa modificada. Sem redução do total de testes.

## Estado e próximos gates

C1 inventário executado; C2 código candidato publicado, C3 contrato puro iniciado, C4 provas candidatas implementadas, **sem execução comprovada ainda**. Não é M79 versionada: permanece na área ci/ e deve ser promovida atomicamente com consumidores Flutter e gates de instalação, após validação. C5 concorrência real multi-sessão/integração J04 obrigatória e C6 instalação incremental e reset limpo 79, baselines e CI final ainda pendentes. A prova SQL candidata não é teste concorrente. Não confundir CI M78 verde com aceite final R5.3. Preserve 9a165e0, 92123da, 1e3c185, 1a1209f e 01472c3, 78 migrations, F4 externa suspensa, Push desabilitado. R5.4/R6/F5 não iniciadas. Sem Supabase hospedado ou Cursor. Autorização da M79 já concedida; continuar sem pedir nova autorização.

## Complemento C2/C4 — validação de contexto civil

Candidato amplia a proteção de integridade: trigger interno não executável por API, validação de nascimento posterior ao início do evento em cadastro e edição, proteção de mudança da data inicial para todos os Colos vinculados, inclusive sem alocação ou pagamento. Mantém o lock compartilhado do evento e os locks canônicos anteriores. Provas descartáveis de cadastro composto, edição sem alocação, alteração do evento, ACL e rollback exato incluem a nova rotina. Implementação ainda sem homologação; C5 deve demonstrar serialização entre edição do evento e cadastro/edição concorrentes. Nenhuma alteração das 78 migrations ou promoção de M79 nesta intervenção.

## C3 — APIs candidatas de leitura contextual

Contador compartilhado, VehicleOperationalQuery, OperationalCheckInSnapshot, CheckInListMetrics e OverviewSnapshot passam a oferecer caminhos candidatos com contexto explícito de evento, contagem de Colo independente da ocupação, e tratamento conservador de contexto/identidade ausente. Os consumidores M78 existentes continuam com seu contrato anterior até a promoção conjunta M79; as novas APIs não constituem ativação em produção. Testes adicionais verificam limites civis, histórico inativo, escopo de evento, ausência de passageiro e paridade entre projeções. LocalAppStore, telas, provider e demais consumidores ainda exigem migração; remover os caminhos legados na promoção.

## C5 — concorrência específica candidata

Cinco corridas RPC com sessões independentes e espera de lock observada: limiar antes/depois da alocação, dois Colos pagantes concorrendo pela última vaga, data do evento antes/depois de cadastro de recém-nascido. Oráculos persistidos de capacidade, pessoas, categoria Colo, vínculo na mesma passagem e centavos exatos (tarifa zero). Executar ao final dos gates históricos em stack local descartável; reset limpo M78 antes e restauração verificada via EXIT trap mesmo em falha. Nenhuma ampliação de timeout; ainda pendente de execução CI.

## C6 — geração CLI descartável

Gate financeiro dc1845ab: 11/11 jobs aprovados, três rodadas concorrentes e margem 8437 exata; timeout intermitente não reproduzido, causa ainda não demonstrada. Geração M79 pelo CLI fixado no CI após restauração M78, cópia byte-exata do SQL candidato aprovado, impressão de versão e SHA256, instalação incremental, cinco corridas reais com migration instalada, reset limpo com paridade de catálogo e restauração obrigatória de M78. O arquivo gerado ainda não será versionado até recuperar a evidência do job e integrar conjuntamente o candidato Flutter. Nenhum acesso hospedado.

## C3 — remoção dos caminhos de ocupação por categoria

Candidato consolidado elimina getter sem evento, helper unário Flutter e projeção de veículos legada; `fromData` preserva assinatura compatível mas sem isenção implícita. Fixtures explicitam a idade civil e mantêm volumes históricos. J04 deixa de aceitar observação bloqueada: exige paridade contextual individual para as seis identidades persistidas e mantém todas as provas de centavos e vínculos. Esse candidato ainda depende de compilação, auditoria das demais fixtures e da instalação M79; não publicar isoladamente sobre M78.

## C6 — identidade efetivamente gerada

Database Validation 359, job 150444843880: Supabase CLI 3.2.0 gerou supabase/migrations/20261212020618_r53_contextual_colo_seat_occupancy.sql, SHA-256 afb2d66e212e311d386f21b21bcec2ed25b08ea353e7690d98b491eef25dda94. Instalação incremental, cinco corridas RPC sobre M79, reset limpo e restauração M78 aprovados. Catálogo comparado: 5e18f98c44017d3bd7005c77433d0c4da8a086c89aa3819de266ba9bb10d6270. O blob SQL é exatamente o candidato copiado pelo CLI; a identidade é exigida no gate de publicação. Diagnóstico de staging parametrizado também cobre margem de 8437 linhas em caso de 57014. Nenhuma homologação integral do Flutter ou alteração hospedada.
