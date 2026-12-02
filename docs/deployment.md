# Estratégia de Ambientes e Deploy (docs/deployment.md)

Este documento estabelece o fluxo de desenvolvimento, testes e implantação do sistema.

---

## 1. Ambientes Isolados

| Ambiente | Banco de Dados | Domínio/Aplicação | Objetivo |
| :--- | :--- | :--- | :--- |
| **Local (Dev)** | Supabase CLI Docker Local (`127.0.0.1:54322`) | Emulador Android, Chrome Local, Windows | Desenvolvimento diário, testes de migrations e seeds. |
| **Oficial SCT (São Paulo)** | Supabase gerenciado (`sa-east-1`, ref `<PROJECT_REF>`) | Web / Android / iOS / Desktop | Nova infraestrutura oficial do SCT (vazia intencionalmente; migrations saneadas na Fase 1 aguardando validação em PostgreSQL 17 local antes da primeira aplicação). |
| **Staging (futuro)** | Projeto dedicado / Branch (em plano Pro) | Preview Web / TestFlight / Firebase App Distribution | Homologação com coordenadores e capitães voluntários. Ver [staging-checklist.md](staging-checklist.md). |

---

## 2. Projeto Supabase Oficial (São Paulo)

- **Nome:** `Sistema Coordenado de Transporte (SP)` *(renomeável para `Sistema Coordenado de Transporte` no Dashboard após encerramento definitivo do projeto legado de Ohio)*
- **Organização:** `Nestor Solutions`
- **Project Ref:** `<PROJECT_REF>`
- **Região:** `sa-east-1` — South America (São Paulo)
- **URL da API:** `https://<PROJECT_REF>.supabase.co`
- **Plano atual:** `Free` (sem contratação de add-ons ou cobranças adicionais)
- **Estado do schema:** **Vazio intencionalmente** (`0` migrations, `0` tabelas de domínio, `0` buckets). As correções estruturais e de segurança da **Fase 1** foram implementadas localmente nas migrations `20261201120000_fase1_enum_colo_and_checkin_outcome.sql` e `20261201120100_fase1_security_rls_views_rpcs.sql` (além da correção de assinatura em `20261110000000`). **Não executar `supabase db push` ou `supabase migration up`** antes da validação em PostgreSQL 17 local e autorização expressa do proprietário.
- **Chaves:** utilizar exclusivamente a chave pública (`publishable` / `anon`) obtida no Supabase Dashboard (`Project Settings → API Keys`) via `--dart-define`. **Nunca** gravar `service_role`, senhas de banco ou segredos OAuth no repositório.

### Vínculo CLI (quando autorizado após correções da Auditoria G1)

```powershell
npx supabase login
npx supabase link --project-ref <PROJECT_REF>
```

> O diretório `supabase/.temp/` já está listado no `.gitignore` para não versionar artefatos locais de vínculo.

### Comandos Flutter (`--dart-define`)

Enquanto a integração operacional remota não estiver concluída, **mantenha `SCT_BACKEND=local`** (padrão) separado de `SCT_AUTH_MODE`:

```powershell
# Desenvolvimento local completo (sem Supabase)
flutter run -d windows

# Autenticação Supabase (somente após aplicar migrations saneadas e configurar Auth)
# mantendo o painel operacional em modo local:
flutter run -d chrome `
  --dart-define=SCT_AUTH_MODE=supabase `
  --dart-define=SCT_BACKEND=local `
  --dart-define=SUPABASE_URL=https://<PROJECT_REF>.supabase.co `
  --dart-define=SUPABASE_ANON_KEY=<CHAVE_PUBLISHABLE_DO_DASHBOARD>
```

> Não ativar `--dart-define=SCT_BACKEND=supabase` em produção até concluir o saneamento das migrations, a paridade de domínio (`COLO`, `PaymentAllocation`, `VehicleDaySchedule`, mappers) e a migração das telas operacionais.

---

## 3. Regra Absoluta de Banco de Dados

- **NUNCA** alterar esquemas diretamente pelo Table Editor do Supabase em produção;
- Toda e qualquer alteração de tabela, enum, índice, RLS ou function deve ser commitada como migração versionada em `supabase/migrations/`;
- **NUNCA** executar `supabase db reset --linked` apontando para o ambiente de produção.

---

## 4. Planejamento de Storage (`payment-receipts` — NÃO criado ainda)

O bucket de comprovantes financeiros **não foi criado** no projeto `<PROJECT_REF>` e somente deverá ser provisionado após a correção das policies de `storage.objects` e `public.payment_receipts` apontadas na Auditoria G1:

- **Visibilidade:** bucket estritamente **privado** (`public = false`), acesso exclusivamente via Signed URLs curtas após validação de permissão.
- **Limite por arquivo:** até `10 MB` no bucket (com recomendação de compressão no cliente Flutter para ~1–2 MB antes do upload).
- **MIME types permitidos:** `image/jpeg`, `image/png`, `image/webp`, `application/pdf`.
- **Acesso financeiro (RLS — corrigido na Fase 1):** restrito exclusivamente a usuários autenticados (`TO authenticated`) com permissão financeira no evento (`ADMIN` / `COORDINATOR` possuem leitura e escrita; **`COORDINATOR_HELPER` possui leitura integral obrigatória dos comprovantes, sem escrita/upload/exclusão**); **capitães, ajudantes de capitão e membros básicos nunca podem visualizar, baixar, enviar ou excluir comprovantes**.
- **Upload e exclusão (implementado na Fase 1):**
  - Validação segura de UUID no prefixo `<event_id>/<payment_id>/<arquivo>` via `public.try_parse_uuid` e `public.can_access_receipt_storage_path` (sem cast direto inseguro `::UUID`, bloqueio de `..` e checagem de pertencimento `payment_id -> event_id`).
  - Políticas `SELECT`, `INSERT` e `DELETE` restritas em `public.payment_receipts` + validação de MIME/tamanho e remoção controlada de arquivo órfão no Storage em `SupabaseReceiptsRepository.uploadReceipt` caso o `INSERT` de metadados falhe.
- **Backup independente dos arquivos:** backups nativos do PostgreSQL no Supabase **não incluem os objetos binários do Storage** (apenas metadados em `storage.objects`). Antes da entrada em produção, definir rotina periódica de backup/replicação externa dos comprovantes (ex.: bucket S3/R2 criptografado com retenção financeira).
