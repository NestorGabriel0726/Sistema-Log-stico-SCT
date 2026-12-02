-- =====================================================================
-- ETAPA F: durabilidade do marcador has_entered_access_assignment_model
-- NÃO aplicar remotamente sem autorização expressa.
--
-- Achados:
-- - revoke_event_access → UPDATE revoked_at (preserva histórico). ✓
-- - set_access_assignment_permission / vehicles / flags → não DELETE pai. ✓
-- - RLS DELETE USING (false) bloqueia cliente. ✓
-- - FK: congregation_id/user_id ON DELETE CASCADE e DELETE manual
--   poderiam apagar o último registro e reativar legado.
--
-- Correção inicial (GUC). SUPERSEDED por 20261130160000:
-- GUC de sessão NÃO é autorização segura (qualquer papel pode SET/set_config).
-- 160000 bloqueia DELETE físico de forma permanente, sem GUC.
-- =====================================================================

CREATE OR REPLACE FUNCTION public.trg_preserve_access_assignment_history()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF current_setting('sct.allow_assignment_hard_delete', true)
       IS DISTINCT FROM 'on' THEN
        RAISE EXCEPTION
            'ACCESS_ASSIGNMENT_HARD_DELETE_FORBIDDEN: use revoke_event_access (revoked_at). '
            'Purge físico (ambiente/conta) requer SET LOCAL sct.allow_assignment_hard_delete = ''on'' '
            'na mesma transação.';
    END IF;
    RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS trg_preserve_access_assignment_history
    ON public.access_assignments;

CREATE TRIGGER trg_preserve_access_assignment_history
    BEFORE DELETE ON public.access_assignments
    FOR EACH ROW
    EXECUTE FUNCTION public.trg_preserve_access_assignment_history();

COMMENT ON FUNCTION public.trg_preserve_access_assignment_history() IS
'Etapa F: impede DELETE físico de access_assignments sem GUC explícito, '
'preservando o histórico usado por has_entered_access_assignment_model.';

-- Reafirma o marcador e a precedência (idempotente com 140000).
CREATE OR REPLACE FUNCTION public.has_entered_access_assignment_model(
    p_congregation_id UUID
) RETURNS BOOLEAN AS $$
BEGIN
    IF auth.uid() IS NULL OR p_congregation_id IS NULL THEN
        RETURN false;
    END IF;
    RETURN EXISTS (
        SELECT 1
        FROM public.access_assignments a
        WHERE a.congregation_id = p_congregation_id
          AND a.user_id = auth.uid()
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

CREATE OR REPLACE FUNCTION public.has_active_access_assignments(
    p_congregation_id UUID
) RETURNS BOOLEAN AS $$
BEGIN
    IF auth.uid() IS NULL OR p_congregation_id IS NULL THEN
        RETURN false;
    END IF;
    RETURN EXISTS (
        SELECT 1
        FROM public.access_assignments a
        WHERE a.congregation_id = p_congregation_id
          AND a.user_id = auth.uid()
          AND a.revoked_at IS NULL
    );
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public;

-- is_event_coordinator / is_event_member / has_event_permission:
-- já reescritas em 140000 com has_entered_access_assignment_model.
-- Aqui só documentamos a precedência canônica.

COMMENT ON FUNCTION public.has_entered_access_assignment_model(UUID) IS
'Marcador de ingresso (auth.uid + congregation_id), inclusive revoked_at. '
'Durabilidade: linhas protegidas contra DELETE sem GUC; revogação = revoked_at.';

COMMENT ON FUNCTION public.has_active_access_assignments(UUID) IS
'Atribuições ativas somente (revoked_at IS NULL). NÃO é o marcador anti-legado.';

REVOKE ALL ON FUNCTION public.trg_preserve_access_assignment_history() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.has_entered_access_assignment_model(UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.has_active_access_assignments(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_entered_access_assignment_model(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.has_active_access_assignments(UUID) TO authenticated;
