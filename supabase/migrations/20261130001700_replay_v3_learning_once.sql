CREATE FUNCTION public.project_v3_behavior_and_learning(p_row_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_row public.v3_import_rows;
  v_method text;
  v_description text;
  v_amount numeric;
BEGIN
  SELECT * INTO v_row FROM public.v3_import_rows WHERE id = p_row_id FOR UPDATE;
  IF NOT FOUND OR v_actor IS NULL OR NOT public.session_meets_mfa_requirement()
    OR NOT public.has_any_role(v_actor, v_row.company_id, 'owner'::public.app_role,
      'admin'::public.app_role, 'employee'::public.app_role) THEN
    RAISE EXCEPTION 'Projeção indisponível.';
  END IF;
  IF v_row.status <> 'applied'
     OR v_row.applied_result->>'tracked_origin' IS DISTINCT FROM 'true'
     OR v_row.applied_result->>'behavior_learning_completed' = 'true' THEN
    RETURN;
  END IF;

  v_method := nullif(trim(v_row.canonical->>'movement_type'), '');
  v_description := nullif(trim(v_row.canonical->>'description'), '');
  v_amount := abs((v_row.canonical->>'amount')::numeric);

  IF v_method IS NOT NULL THEN
    IF public.has_any_role(v_actor, v_row.company_id, 'owner'::public.app_role, 'admin'::public.app_role) THEN
      INSERT INTO public.payment_behavior_profiles (company_id, payment_method, hits)
      VALUES (v_row.company_id, v_method, 1)
      ON CONFLICT (company_id, payment_method) DO UPDATE
      SET hits = payment_behavior_profiles.hits + 1;
    END IF;
    PERFORM public.learn_pattern(v_row.company_id, 'bank_description', v_method);
  END IF;

  IF EXISTS (SELECT 1 FROM public.services
    WHERE id = v_row.resolved_service_id AND company_id = v_row.company_id) THEN
    IF v_amount > 0 THEN
      PERFORM public.learn_pattern(v_row.company_id, 'amount', to_char(v_amount, 'FM999999999990.00'),
        'service', v_row.resolved_service_id);
    END IF;
    IF v_description IS NOT NULL THEN
      PERFORM public.learn_pattern(v_row.company_id, 'description', v_description,
        'service', v_row.resolved_service_id);
    END IF;
  END IF;

  IF EXISTS (SELECT 1 FROM public.clients
    WHERE id = v_row.resolved_client_id AND company_id = v_row.company_id) THEN
    PERFORM public.refresh_client_behavior_profile(v_row.resolved_client_id);
  END IF;

  UPDATE public.v3_import_rows SET applied_result = applied_result
    || '{"behavior_learning_completed":true}'::jsonb
  WHERE id = v_row.id;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.project_v3_behavior_and_learning(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.project_v3_behavior_and_learning(uuid) TO authenticated;
