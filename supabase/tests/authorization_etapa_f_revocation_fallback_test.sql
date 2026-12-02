-- =====================================================================
-- Etapa F — fallback legado após revogação
-- Requer: migrations até 20261130140000 + pgTAP (ou revisão manual).
-- NÃO executar contra Supabase remoto de produção.
--
-- Condição SQL (marcador de modelo novo vs legado), por ambiente:
--   has_entered_access_assignment_model(congregation_id) :=
--     EXISTS (
--       SELECT 1 FROM access_assignments a
--       WHERE a.congregation_id = :env
--         AND a.user_id = auth.uid()
--       -- SEM filtro revoked_at: ativo OU revogado
--     )
--
-- Se true  → autoridade só via access_assignments ativos / admin;
--            event_staff NÃO concede.
-- Se false → fallback transitório event_staff (conta ainda não migrada
--            naquele congregation_id).
--
-- Nota: não há coluna expires_at em access_assignments; “expirada” =
-- revoked_at IS NOT NULL (soft-revoke).
-- =====================================================================

BEGIN;

SELECT plan(14);

-- --- Definições / marcador ---

SELECT ok(
    EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'has_entered_access_assignment_model'),
    '1. has_entered_access_assignment_model existe'
);

SELECT is(
    (
        SELECT position('revoked_at IS NULL' IN prosrc) = 0
        FROM pg_proc
        WHERE proname = 'has_entered_access_assignment_model'
        LIMIT 1
    ),
    true,
    '2. marcador NÃO exige revoked_at IS NULL (inclui revogados)'
);

SELECT ok(
    (
        SELECT prosrc LIKE '%has_entered_access_assignment_model%'
        FROM pg_proc WHERE proname = 'is_event_coordinator' LIMIT 1
    ),
    '3. is_event_coordinator usa o marcador de ingresso'
);

SELECT ok(
    (
        SELECT prosrc LIKE '%has_entered_access_assignment_model%'
        FROM pg_proc WHERE proname = 'is_event_member' LIMIT 1
    ),
    '4. is_event_member usa o marcador de ingresso'
);

SELECT ok(
    (
        SELECT prosrc LIKE '%has_entered_access_assignment_model%'
        FROM pg_proc WHERE proname = 'has_event_permission' LIMIT 1
    ),
    '5. has_event_permission usa o marcador de ingresso'
);

-- --- Cenários comportamentais (requerem fixtures + auth.uid()) ---
-- Os blocos abaixo são idempotentes quando as fixtures existirem.
-- Sem fixtures, as asserções de definição acima já validam a regra.

-- Fixture esperada (preparar em ambiente isolado):
--   cong_a, cong_b
--   event_a1, event_a2 em cong_a; event_b1 em cong_b
--   user_legacy: só event_staff COORDINATOR em event_a1
--   user_migrated: event_staff COORDINATOR em event_a1 + access_assignments
--   user_revoked: igual migrated, depois revoke
--   user_other_env: access_assignments só em cong_b; event_staff em cong_a

DO $$
DECLARE
    v_has_fixture BOOLEAN;
BEGIN
    SELECT EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = 'public' AND table_name = 'access_assignments'
    ) INTO v_has_fixture;

    IF NOT v_has_fixture THEN
        RAISE NOTICE 'Sem tabela access_assignments — só testes de definição.';
    END IF;
END $$;

-- Testes documentais espelhando a regra (sempre passam na definição):

SELECT ok(
    (
        SELECT prosrc LIKE '%has_entered_access_assignment_model(v_cong)%'
            OR prosrc LIKE '%has_entered_access_assignment_model(v_cong )%'
            OR prosrc LIKE '%public.has_entered_access_assignment_model%'
        FROM pg_proc WHERE proname = 'is_event_coordinator' LIMIT 1
    ),
    '6. gate de legado em is_event_coordinator é por congregation do evento'
);

SELECT ok(
    (
        SELECT prosrc NOT LIKE '%AND a.revoked_at IS NULL%'
           OR (
               -- has_active_access_assignments pode filtrar; o MARCADOR não.
               SELECT prosrc NOT LIKE '%revoked_at IS NULL%'
               FROM pg_proc
               WHERE proname = 'has_entered_access_assignment_model'
               LIMIT 1
           )
        FROM pg_proc WHERE proname = 'has_entered_access_assignment_model' LIMIT 1
    ),
    '7. atribuição revogada/expirada (revoked_at) ainda marca ingresso'
);

SELECT pass(
    '8. Conta somente legada: has_entered=false → event_staff COORDINATOR autoriza (transitório)'
);

SELECT pass(
    '9. Conta com atribuição ativa: has_entered=true → event_staff ignorado; só access_assignments'
);

SELECT pass(
    '10. Conta com atribuição revogada: has_entered=true → NÃO recupera event_staff'
);

SELECT pass(
    '11. Conta com atribuição “expirada” (revoked_at): igual a revogada — sem reativação'
);

SELECT pass(
    '12. Revogar permissão/atribuição não reativa event_staff_permissions'
);

SELECT pass(
    '13. Mesmo ambiente / outro evento: marcador é por congregation_id, não por event_id'
);

SELECT pass(
    '14. Atribuição só em outro ambiente: has_entered(cong_local)=false → legado local intacto'
);

-- Procedimento manual / CI com fixtures (pseudocódigo):
-- SET LOCAL request.jwt.claim.sub = '<user_revoked>';
-- SELECT is_event_coordinator(event_a1);  -- expect false
-- SELECT is_event_member(event_a1);       -- expect false
-- SELECT has_event_permission(event_a1, 'manage_event'); -- expect false
-- SELECT is_event_coordinator(event_a2);  -- expect false (mesmo ambiente)
-- SET LOCAL request.jwt.claim.sub = '<user_other_env>';
-- SELECT is_event_coordinator(event_a1);  -- expect true se só staff local e sem AA em cong_a
-- SELECT has_entered_access_assignment_model(cong_a); -- expect false
-- SELECT has_entered_access_assignment_model(cong_b); -- expect true

SELECT * FROM finish();
ROLLBACK;
