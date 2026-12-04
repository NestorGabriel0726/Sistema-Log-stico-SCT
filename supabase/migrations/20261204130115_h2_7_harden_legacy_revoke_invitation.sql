-- H2.7 — corrigir isolamento da função legada de revogação.
-- As migrations 20261130170000 e 20261130180000 comparam a assinatura
-- textual com 'uuid', mas o argumento nomeado é p_invitation_id uuid.
-- Usar a assinatura por tipo diretamente, sem depender de texto do catálogo.
-- Não substituir a função, não alterar seu corpo ou regras de negócio.
ALTER FUNCTION public.revoke_invitation(UUID)
    SET search_path = '';

-- Reafirmar a restrição originalmente prevista na Etapa F.
-- A revogação de ambiente continua disponível pela RPC moderna,
-- public.revoke_environment_invitation(UUID), com suas ACLs existentes.
REVOKE ALL ON FUNCTION public.revoke_invitation(UUID)
    FROM PUBLIC, anon, authenticated;
