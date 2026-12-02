# Checklist Staging / Pré-implantação (Supabase remoto)

Use após validar localmente com `scripts/validate-dev.ps1` **e somente depois de validar toda a cadeia de 17 migrations (incluindo Fase 1) em PostgreSQL 17 local**.

1. Projeto oficial provisionado em São Paulo (`sa-east-1`): ref `<PROJECT_REF>` (`https://<PROJECT_REF>.supabase.co`) — permanece vazio até aprovação da validação local.
2. Validar em PostgreSQL 17 local limpo todas as 17 migrations (`20261009160000` .. `20261201120100`) e executar `supabase/tests/fase1_security_compatibility_test.sql` + testes das Etapas A–F.
3. `npx supabase link --project-ref <PROJECT_REF>`
4. **Apenas após aprovação da validação local e autorização expressa:** `npx supabase db push` (somente migrations versionadas).
5. Configurar Auth no Dashboard (Custom SMTP, confirmação de e-mail, política de senha, Google OAuth e Redirect URLs Web/Android/iOS — ver [auth-etapa-a-setup.md](auth-etapa-a-setup.md)).
6. Executar build Flutter Web apontando para o projeto (mantendo `SCT_BACKEND=local` até concluir a integração operacional remota):

```powershell
flutter build web `
  --dart-define=SCT_AUTH_MODE=supabase `
  --dart-define=SCT_BACKEND=local `
  --dart-define=SUPABASE_URL=https://<PROJECT_REF>.supabase.co `
  --dart-define=SUPABASE_ANON_KEY=<publishable_key_do_dashboard>
```

6. Homologar fluxos: login, convites, lista de eventos, dashboard e RLS financeiro com perfil de capitão.

Consulte também [deployment.md](deployment.md).
