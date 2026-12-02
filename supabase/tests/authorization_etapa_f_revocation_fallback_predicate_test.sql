-- =====================================================================
-- Etapa F — testes da PREDICADO do marcador (sem auth.uid() / sem remoto)
-- Executável em qualquer PostgreSQL isolado com pgTAP.
-- Valida a condição SQL usada para decidir modelo novo vs legado.
-- =====================================================================

BEGIN;

SELECT plan(10);

CREATE TEMP TABLE tmp_access_assignments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    congregation_id UUID NOT NULL,
    user_id UUID NOT NULL,
    revoked_at TIMESTAMPTZ
);

-- Predicado canônico (igual a has_entered_access_assignment_model):
-- EXISTS (SELECT 1 FROM access_assignments
--         WHERE congregation_id = :env AND user_id = :uid)
-- SEM filtro revoked_at.

CREATE OR REPLACE FUNCTION pg_temp.entered_model(p_cong UUID, p_uid UUID)
RETURNS BOOLEAN AS $$
    SELECT EXISTS (
        SELECT 1 FROM tmp_access_assignments a
        WHERE a.congregation_id = p_cong
          AND a.user_id = p_uid
    );
$$ LANGUAGE sql;

CREATE OR REPLACE FUNCTION pg_temp.active_only(p_cong UUID, p_uid UUID)
RETURNS BOOLEAN AS $$
    SELECT EXISTS (
        SELECT 1 FROM tmp_access_assignments a
        WHERE a.congregation_id = p_cong
          AND a.user_id = p_uid
          AND a.revoked_at IS NULL
    );
$$ LANGUAGE sql;

-- Fallback legado permitido somente se NOT entered_model.
CREATE OR REPLACE FUNCTION pg_temp.legacy_fallback_allowed(p_cong UUID, p_uid UUID)
RETURNS BOOLEAN AS $$
    SELECT NOT pg_temp.entered_model(p_cong, p_uid);
$$ LANGUAGE sql;

DO $$
DECLARE
    cong_a UUID := 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
    cong_b UUID := 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
    u_legacy UUID := '11111111-1111-1111-1111-111111111111';
    u_active UUID := '22222222-2222-2222-2222-222222222222';
    u_revoked UUID := '33333333-3333-3333-3333-333333333333';
    u_other UUID := '44444444-4444-4444-4444-444444444444';
BEGIN
    TRUNCATE tmp_access_assignments;

    -- Conta somente legada: sem linhas AA.
    -- u_legacy: nenhuma inserção

    -- Conta com atribuição ativa em cong_a
    INSERT INTO tmp_access_assignments (congregation_id, user_id, revoked_at)
    VALUES (cong_a, u_active, NULL);

    -- Conta com atribuição revogada (“expirada”) em cong_a
    INSERT INTO tmp_access_assignments (congregation_id, user_id, revoked_at)
    VALUES (cong_a, u_revoked, now());

    -- Conta com AA só em outro ambiente
    INSERT INTO tmp_access_assignments (congregation_id, user_id, revoked_at)
    VALUES (cong_b, u_other, NULL);
END $$;

-- 1) Somente legado
SELECT is(
    pg_temp.entered_model(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        '11111111-1111-1111-1111-111111111111'
    ),
    false,
    '1. conta só legada: entered=false'
);

SELECT is(
    pg_temp.legacy_fallback_allowed(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        '11111111-1111-1111-1111-111111111111'
    ),
    true,
    '2. conta só legada: fallback event_staff permitido (transitório)'
);

-- 2) Atribuição ativa → ignora legado
SELECT is(
    pg_temp.entered_model(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        '22222222-2222-2222-2222-222222222222'
    ),
    true,
    '3. atribuição ativa: entered=true'
);

SELECT is(
    pg_temp.legacy_fallback_allowed(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        '22222222-2222-2222-2222-222222222222'
    ),
    false,
    '4. atribuição ativa: fallback legado BLOQUEADO'
);

-- 3) Revogada → NÃO recupera legado
SELECT is(
    pg_temp.active_only(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        '33333333-3333-3333-3333-333333333333'
    ),
    false,
    '5. após revogação: active_only=false'
);

SELECT is(
    pg_temp.entered_model(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        '33333333-3333-3333-3333-333333333333'
    ),
    true,
    '6. após revogação: entered=true (histórico)'
);

SELECT is(
    pg_temp.legacy_fallback_allowed(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        '33333333-3333-3333-3333-333333333333'
    ),
    false,
    '7. após revogação: NÃO reativa fallback legado'
);

-- 4) “Expirada” = revoked_at (sem coluna expires_at no schema)
SELECT is(
    pg_temp.legacy_fallback_allowed(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        '33333333-3333-3333-3333-333333333333'
    ),
    false,
    '8. atribuição expirada/revogada: sem reativação indevida'
);

-- 5) Outro evento no mesmo ambiente: marcador por congregation, não por evento
SELECT is(
    pg_temp.entered_model(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        '33333333-3333-3333-3333-333333333333'
    ),
    true,
    '9. mesmo ambiente (qualquer evento): still entered — legado bloqueado'
);

-- 6) AA em outro ambiente não altera precedência local
SELECT is(
    pg_temp.entered_model(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
        '44444444-4444-4444-4444-444444444444'
    ),
    false,
    '10. AA só em outro ambiente: cong_a entered=false (legado local intacto)'
);

SELECT * FROM finish();
ROLLBACK;
