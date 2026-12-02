-- =====================================================================
-- SISTEMA DE GESTÃO LOGÍSTICA DE TRANSPORTE PARA ASSEMBLEIAS E CONGRESSOS
-- MIGRATION 20261201120000_fase1_enum_colo_and_checkin_outcome.sql
-- FASE 1 (Parte 1/2): Evolução de enums (COLO + check_in_outcome)
--
-- Separada da migration 20261201120100 intencionalmente: no PostgreSQL 17,
-- ALTER TYPE ... ADD VALUE não pode ser referenciado como literal na mesma
-- transação (erro 55P04: unsafe use of new value of enum type).
--
-- NÃO aplicar remotamente sem autorização expressa.
-- =====================================================================

-- 1. Adicionar categoria COLO ao enum passenger_category.
--    EXEMPT permanece exclusivamente como valor legado para leitura/auditoria
--    de registros históricos (depreciado para novos cadastros; nunca mapeado
--    automaticamente para COLO).
ALTER TYPE public.passenger_category ADD VALUE IF NOT EXISTS 'COLO';

COMMENT ON TYPE public.passenger_category IS
'Categorias de passageiro do SCT: ADULT, STUDENT, MINOR (pagantes e ocupam assento), '
'COLO (não ocupa assento; só é isento quando idade na data inicial do evento < minimum_paying_age) '
'e EXEMPT (LEGADO DEPRECIADO — preservado apenas para interpretação explícita de registros antigos; '
'nunca converter automaticamente para COLO).';

-- 2. Tipo e coluna de desfecho de check-in (comparecimento vs ausência),
--    preservando independência de IDA/VOLTA e CHECK-IN/CHECK-OUT.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_type t
        JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
        WHERE n.nspname = 'public'
          AND t.typname = 'check_in_outcome'
    ) THEN
        CREATE TYPE public.check_in_outcome AS ENUM ('ATTENDED', 'ABSENT');
    END IF;
END;
$$;

ALTER TABLE public.check_ins
    ADD COLUMN IF NOT EXISTS outcome public.check_in_outcome NOT NULL DEFAULT 'ATTENDED';

COMMENT ON COLUMN public.check_ins.outcome IS
'Desfecho do trecho (OUTBOUND ou RETURN): ATTENDED (embarcou/retornou) ou ABSENT (não embarcou/não retornou). '
'Ausência de linha em public.check_ins representa estado pendente.';
