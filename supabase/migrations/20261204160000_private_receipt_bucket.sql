-- G.1: private receipt bucket, provisioned only by versioned migration.
INSERT INTO storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
VALUES('payment-receipts','payment-receipts',false,10485760,
 ARRAY['image/jpeg','image/png','image/webp','application/pdf'])
ON CONFLICT(id) DO UPDATE SET public=false,file_size_limit=excluded.file_size_limit,
 allowed_mime_types=excluded.allowed_mime_types;

-- Tighten path shape without changing the established financial roles.
-- Clients must never address another payment's prefix or nested object path.
CREATE OR REPLACE FUNCTION public.can_access_receipt_storage_path(p_object_name text,p_action text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE v_parts text[]; v_event uuid; v_payment uuid; v_action text; v_status public.payment_status;
BEGIN
 IF auth.uid() IS NULL OR p_object_name IS NULL OR p_object_name LIKE '%..%' OR strpos(p_object_name,chr(92))>0
 THEN RETURN false; END IF;
 v_parts:=string_to_array(p_object_name,'/');
 IF cardinality(v_parts)<>3 OR btrim(v_parts[3])='' THEN RETURN false; END IF;
 v_event:=public.try_parse_uuid(v_parts[1]); v_payment:=public.try_parse_uuid(v_parts[2]);
 IF v_event IS NULL OR v_payment IS NULL THEN RETURN false; END IF;
 SELECT pay.status INTO v_status FROM public.payments pay JOIN public.passages p ON p.id=pay.passage_id
  WHERE pay.id=v_payment AND p.event_id=v_event;
 IF NOT FOUND THEN RETURN false; END IF;
 v_action:=upper(btrim(coalesce(p_action,'')));
 IF v_action='SELECT' THEN
  RETURN public.is_event_coordinator(v_event) OR public.has_event_permission(v_event,'view_receipts')
   OR public.has_event_permission(v_event,'view_financial_data');
 ELSIF v_action='INSERT' THEN
  RETURN v_status='ACTIVE' AND public.is_event_coordinator(v_event);
 ELSIF v_action='DELETE' THEN
  -- Never delete an object through a user token: a concurrent metadata insert
  -- or an ambiguous upload response can make an apparently orphaned object
  -- become a referenced receipt. Administrative reconciliation is separate.
  RETURN false;
 END IF;
 RETURN false;
END;
$$;
REVOKE ALL ON FUNCTION public.can_access_receipt_storage_path(text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_access_receipt_storage_path(text,text) TO authenticated,service_role;

DROP POLICY IF EXISTS "Financial staff can insert receipt metadata" ON public.payment_receipts;
CREATE POLICY "Financial staff can insert receipt metadata" ON public.payment_receipts FOR INSERT TO authenticated
WITH CHECK (uploaded_by=auth.uid() AND mime_type IN ('image/jpeg','image/png','image/webp','application/pdf')
  AND public.can_access_receipt_storage_path(storage_path,'INSERT')
  AND public.try_parse_uuid(split_part(storage_path,'/',2))=payment_id
  AND EXISTS(SELECT 1 FROM storage.objects o WHERE o.bucket_id='payment-receipts' AND o.name=storage_path));

-- No client UPDATE/DELETE of receipt objects, including after a void.
DROP POLICY IF EXISTS "Coordinators can delete payment receipts from storage" ON storage.objects;
