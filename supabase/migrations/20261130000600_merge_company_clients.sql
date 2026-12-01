CREATE FUNCTION public.merge_company_clients(p_actor uuid, p_source uuid, p_target uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_company uuid;
BEGIN
  SELECT company_id INTO v_company FROM public.profiles WHERE id = p_actor;
  IF v_company IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles
    WHERE user_id = p_actor AND company_id = v_company AND role IN ('owner', 'admin')
  ) THEN
    RAISE EXCEPTION 'Somente administradores e proprietários podem mesclar clientes.';
  END IF;
  IF p_source IS NULL OR p_target IS NULL OR p_source = p_target THEN
    RAISE EXCEPTION 'Selecione dois clientes diferentes.';
  END IF;
  PERFORM id FROM public.clients
  WHERE id IN (p_source, p_target) AND company_id = v_company
  ORDER BY id FOR UPDATE;
  IF (SELECT count(*) FROM public.clients
      WHERE id IN (p_source, p_target) AND company_id = v_company) <> 2 THEN
    RAISE EXCEPTION 'Os dois clientes devem pertencer à sua empresa.';
  END IF;

  -- The destination behavior profile, when present, is the current aggregate.
  DELETE FROM public.client_behavior_profiles
  WHERE company_id = v_company AND client_id = p_source
    AND EXISTS (SELECT 1 FROM public.client_behavior_profiles
      WHERE company_id = v_company AND client_id = p_target);
  UPDATE public.appointments SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.message_logs SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.message_queue SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.recovery_opportunities SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.recovery_tasks SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.return_opportunities SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.client_contacts SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.client_behavior_profiles SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.import_rows SET resolved_client_id = p_target
    WHERE company_id = v_company AND resolved_client_id = p_source;
  UPDATE public.providers SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.financial_transactions SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.v3_import_rows SET resolved_client_id = p_target
    WHERE company_id = v_company AND resolved_client_id = p_source;
  UPDATE public.v3_financial_transactions SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;

  DELETE FROM public.clients WHERE company_id = v_company AND id = p_source;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.merge_company_clients(uuid, uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.merge_company_clients(uuid, uuid, uuid) TO service_role;
