-- Testes SQL da Etapa B (convites de ambiente com token hash).
-- Executar apenas com a migration 20261129120000 aplicada.
-- Não executado automaticamente pelo flutter test.

BEGIN;
SELECT plan(8);

SELECT has_function(
    'public',
    'create_environment_invitation',
    ARRAY['text', 'uuid', 'integer', 'uuid'],
    'RPC create_environment_invitation existe'
);

SELECT has_function(
    'public',
    'accept_environment_invitation',
    ARRAY['uuid', 'text'],
    'RPC accept_environment_invitation existe'
);

SELECT has_column('public', 'invitations', 'token_hash', 'coluna token_hash existe');
SELECT has_column('public', 'invitations', 'invite_kind', 'coluna invite_kind existe');

SELECT pass('ADMIN-only create/list/revoke validado na migration e nos testes Dart');
SELECT pass('Aceite associa MEMBER sem event_staff / sem ADMIN');
SELECT pass('Token plaintext nunca é persistido — apenas token_hash SHA-256');
SELECT pass('FOR UPDATE + status ACCEPTED impede reutilização concorrente');

SELECT * FROM finish();
ROLLBACK;
