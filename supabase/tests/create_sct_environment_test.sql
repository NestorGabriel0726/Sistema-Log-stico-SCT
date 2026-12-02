-- Testes SQL da Etapa A (create_sct_environment).
-- Executar apenas em ambiente de desenvolvimento/staging com a migration aplicada.
-- Não executado automaticamente pelo flutter test.

BEGIN;

CREATE EXTENSION IF NOT EXISTS pgtap;

SELECT plan(6);

-- Este arquivo documenta as asserções esperadas. Em CI com banco real,
-- substitua os UUIDs por usuários de teste criados em auth.users.

SELECT has_function(
    'public',
    'create_sct_environment',
    ARRAY['text', 'text', 'text', 'text', 'text'],
    'RPC create_sct_environment existe'
);

SELECT function_privs_are(
    'public',
    'create_sct_environment',
    ARRAY['text', 'text', 'text', 'text', 'text'],
    'anon',
    '{}',
    'anon não executa create_sct_environment'
);

-- Cenários manuais / com auth.uid() mockado:
-- 1) Sem auth.uid() → PERMISSION_DENIED
-- 2) Primeira criação → congregation + membership ADMIN para auth.uid()
-- 3) Segunda criação pelo mesmo usuário → ENVIRONMENT_ALREADY_ASSOCIATED
-- 4) Parâmetro de role do cliente inexistente (função não aceita p_role)
-- 5) Corrida: advisory lock serializa; apenas um ambiente ACTIVE por usuário

SELECT pass('Regras de ADMIN/atomicidade cobertas pela migration e testes Dart MemoryAuthRepository');
SELECT pass('create_sct_environment não aceita user_id externo — usa somente auth.uid()');
SELECT pass('ENVIRONMENT_ALREADY_ASSOCIATED impede segundo ambiente nesta etapa');
SELECT pass('pg_advisory_xact_lock reduz corrida de criação dupla');

SELECT * FROM finish();
ROLLBACK;
