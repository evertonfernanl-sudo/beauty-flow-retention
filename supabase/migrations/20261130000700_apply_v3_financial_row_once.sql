CREATE FUNCTION public.apply_v3_financial_row(p_row_id uuid, p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_row public.v3_import_rows;
  v_transaction uuid;
  v_created boolean := false;
  v_client uuid := (p_payload->>'client_id')::uuid;
BEGIN
  SELECT * INTO v_row FROM public.v3_import_rows WHERE id = p_row_id FOR UPDATE;
  IF NOT FOUND OR v_row.status = 'LINE_FAILED' THEN
    RAISE EXCEPTION 'Linha indisponível para aplicação.';
  END IF;

  SELECT id INTO v_transaction FROM public.v3_financial_transactions
  WHERE company_id = v_row.company_id AND v3_row_id = v_row.id
  ORDER BY (id::text = coalesce(v_row.applied_result->>'transaction_id', '')) DESC, created_at, id
  LIMIT 1;

  IF v_transaction IS NULL THEN
    v_created := true;
    IF v_client IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.clients WHERE id = v_client AND company_id = v_row.company_id
    ) THEN
      RAISE EXCEPTION 'Cliente fora da empresa da importação.';
    END IF;
    INSERT INTO public.v3_financial_transactions (
      company_id, v3_row_id, type, category, description, amount,
      transaction_date, client_id, service_id, is_personal, revenue_type, notes
    ) VALUES (
      v_row.company_id, v_row.id, p_payload->>'type', p_payload->>'category',
      p_payload->>'description', (p_payload->>'amount')::numeric,
      (p_payload->>'transaction_date')::date, v_client, v_row.resolved_service_id,
      (p_payload->>'is_personal')::boolean, p_payload->>'revenue_type', p_payload->>'notes'
    ) RETURNING id INTO v_transaction;

    UPDATE public.v3_import_rows SET status = 'applied', resolved_client_id = v_client,
      applied_result = jsonb_build_object('transaction_id', v_transaction,
        'provider_id', p_payload->'provider_id', 'applied_at', now(), 'tracked_origin', true)
    WHERE id = v_row.id;
  ELSIF v_row.status IS DISTINCT FROM 'applied'
      OR v_row.applied_result->>'transaction_id' IS DISTINCT FROM v_transaction::text THEN
    UPDATE public.v3_import_rows SET status = 'applied',
      applied_result = coalesce(v_row.applied_result, '{}'::jsonb)
        || jsonb_build_object('transaction_id', v_transaction, 'applied_at', now())
    WHERE id = v_row.id;
  END IF;
  RETURN jsonb_build_object('transaction_id', v_transaction, 'created', v_created);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.apply_v3_financial_row(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.apply_v3_financial_row(uuid, jsonb) TO authenticated, service_role;
