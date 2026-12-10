# R4.2 — contrato operacional e runbook (C2M.4 e C2N homologadas em CI)

**Não executar em Supabase hospedado nesta etapa.** SCT_FINANCIAL_SNAPSHOT permanece false por padrão. Este documento não autoriza implantação. F4 suspensa, F5 não iniciada, sem cobrança.

## Capacidade inicial do piloto

- Manter oito slots globais (migration 71), um snapshot por conta/sessão, TTL máximo 5 minutos, 100000 linhas e 32 MiB de corpo por snapshot, 64 KiB por linha, 100 registros/página e payload máximo 1 MiB. Não são limites comerciais de usuários, passageiros ou eventos.
- Piloto: até cinco usuários, aproximadamente 100 passageiros. Cinco sessões simultâneas deixam três slots livres somente se não houver outras sessões/capturas. Reconexões e dispositivos adicionais podem consumir a margem.
- 8 × 32 MiB = 256 MiB de corpos JSON confirmados no pior caso. Não confundir com tamanho físico, índices, TOAST, MVCC, WAL, temporários ou backups. Não assumir que Free Tier suporta esse pior caso.
- Medidas CI R42C2M_STORAGE: número de linhas, soma dos bytes de corpo, maior linha, tamanho total das três relações. Medição sintética, não garantia de custos ou oito capturas máximas simultâneas. Antes de ativar, exigir autorização, métricas de capacidade real, espaço, WAL, compute, latência e carga representativa.
- Saturação 54000/R42_CAPACITY_BUSY: falhar fechado, sem fallback, retry indiscriminado ou aumento de timeout. Investigar saturação repetida; qualquer alteração de slots requer migration separada e aprovação. Não alterar regras financeiras ou RLS.

## Manutenção proposta

- Job sct-r42-financial-purge, owner postgres, database postgres, comando SELECT sct_financial_snapshot_private.purge_stale(), intervalo proposto de um minuto. TTL e revogação negam leitura imediatamente; a remoção pode atrasar por locks, falhas ou indisponibilidade. Dois segundos só no CI.
- Purge homologado, no máximo 100 snapshots/run, SKIP LOCKED. Oito slots cabem no lote; nenhum grant novo.
- Retenção diária proposta de sete dias: sct-r42-financial-history-retention, owner postgres, instrução operacional versionada em `supabase/ops/r42_financial_history_retention.sql`, fora das migrations; somente os dois nomes reservados futuros, sem o nome descartável. C2N comprovada no commit 1981af67a04f1332302714920c5c41b3613229ea; implantação não autorizada. A instalação dos dois agendamentos permanece bloqueada até autorização explícita, revisão do alvo, capacidade, credenciais e horários. Não incluir agendamento automático nas migrations. Limite 2000 registros terminais por lote, identidades reservadas SCT, owner/database/jobid/comando coincidentes; nunca apagar outros jobs, runs recentes, não terminais, sem end_time, dados financeiros ou passageiros. 1440 runs/dia + 1 de retenção em regime nominal; investigar backlog. Histórico de jobs removidos ou modificados exige revisão específica de IDs antigos, não exclusão abrangente.
- CI prova 2001 registros sintéticos antigos sobre pg_cron real, remoção em lotes 2000+1, proteção de três registros e outro job, rollback completo das fixtures. Sem scheduler permanente. Prova adicional C2N: 2001 registros divididos entre os dois jobs reservados, dois lotes, proteção do job descartável e de controle, rollback dos nomes reservados; execução de DELETE como postgres, fixtures somente via admin local.
- Monitoramento owner-only agregado: último sucesso do purge, falhas, slots ocupados, expirados e idade mais antiga, bytes de relações e crescimento, 54000, latência, backlog de retenção. Propor alerta de ausência de sucesso ou snapshot expirado há mais de 3 min no perfil 1/min; bloquear expansão e investigar. Sem publicar payloads, identidades ou mensagens brutas.
- Referências: https://supabase.com/docs/guides/cron ; https://supabase.com/docs/guides/cron/quickstart ; https://supabase.com/kb/troubleshooting/supabase_troubleshooting_cron ; https://github.com/citusdata/pg_cron .

## Implantação futura — somente sob autorização explícita

1. Confirmar alvo, backup restaurável, PostgreSQL 17, CLI pinada, hashes 70/71/72, capacidade, janela sem chamadas concorrentes. Flag de cliente não impede chamadas RPC diretas por usuários autorizados; não confundir flag com segurança no servidor.
2. Verificar catálogo e histórico reais, staging vazio, lock exclusivo da 71. Abort se houver dados/locks; não descartar snapshots válidos, flexibilizar políticas ou ampliar timeout. Confirmar RLS, ACL, executor, slots e funções.
3. Validar migrations registradas, três RPCs, quatro helpers, advisors do alvo, manutenção real, retenção e alertas. CI não certifica ambiente hospedado. Não habilitar flag sem esses gates.
4. Interrupção após COMMIT e antes do histórico 71/72: parar e manter flag desligada, não reaplicar às cegas nem reparar automaticamente. Comparar catálogo, constraints, RLS, funções, ACL, histórico, logs e backup com SQL aprovado. Se divergente, restauração ou correção específica autorizada. Se equivalente, revisão humana e autorização explícita de reparo de histórico segundo a CLI. Nunca editar migration aplicada.
5. Se ativação futura falhar, desabilitar distribuição habilitada/flag; preservar autorização e manutenção. Não apagar schema ou registros financeiros nem introduzir fallback silencioso. Decidir rollback/restore sob autorização específica.

## Fechamento técnico R4.2

Exigir 72 migrations, seis workflows/11 jobs, 1456 Flutter, 1158 pgTAP, 18 Deno, 103 protótipos, caches exatos, zero WARN/ERROR local, marcadores acumulados C2A–L e gates C2M de capacidade e retenção e marcador C2N do SQL operacional exato. Riscos de infraestrutura real e necessidade de autorização registrados. Homologação do código não equivale a implantação. Sem serviço hospedado, credenciais reais, push, cobrança ou F5.

Homologação técnica: 1981af67a04f1332302714920c5c41b3613229ea, seis workflows e 11 jobs aprovados, ambos marcadores C2N, 209 execuções cron sem falhas. Captura 25013 linhas 5253ms (8s mantidos), 14852 linhas 2053ms. Variabilidade e dimensionamento do alvo continuam pendências de R4.4/R6, não SLA. Nenhum scheduler hospedado ativado.
