-- =====================================================================
-- Corrige revoke_invitation legado que ficou fora do endurecimento
-- da Etapa F.
--
-- 20261130170000 e 20261130180000 só aplicavam ALTER/REVOKE quando
-- pg_get_function_identity_arguments era exatamente 'uuid'. A assinatura
-- real é 'p_invitation_id uuid', então o bloco não executou:
-- a função permaneceu SECURITY DEFINER com search_path=public e
-- EXECUTE para PUBLIC, anon e authenticated.
--
-- Esta migration não muda a regra de negócio. Apenas aplica o que a
-- Etapa F já pretendia: search_path vazio e função fora do app.
-- service_role conserva EXECUTE.
-- =====================================================================

ALTER FUNCTION public.revoke_invitation(UUID)
    SET search_path = '';

REVOKE ALL ON FUNCTION public.revoke_invitation(UUID)
    FROM PUBLIC, anon, authenticated;

-- Funções SECURITY DEFINER que permaneceram com EXECUTE padrão de PUBLIC/anon.
-- Não são o preview de convite: ou exigem sessão, ou são trigger interno.
REVOKE ALL ON FUNCTION public.ensure_profile_exists() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_my_congregations() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_my_pending_invitations() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.mark_passenger_desisted(UUID, TEXT) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.record_payment(UUID, INTEGER, public.payment_method, TEXT)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.ensure_profile_exists() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_congregations() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_pending_invitations() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mark_passenger_desisted(UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.record_payment(UUID, INTEGER, public.payment_method, TEXT)
    TO authenticated, service_role;

-- peek_environment_invitation permanece executável por anon de propósito:
-- a página de convite ainda não tem sessão, o token é conferido por hash e
-- o e-mail volta mascarado. Nenhuma outra SECURITY DEFINER fica com anon.
