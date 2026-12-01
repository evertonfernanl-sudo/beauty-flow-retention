CREATE FUNCTION public.cancel_company_preserving_billing(p_actor uuid, p_reason text)
RETURNS void LANGUAGE plpgsql SET search_path = ''
AS $$
DECLARE
  v_company uuid;
  v_cleanup jsonb;
BEGIN
  SELECT company_id INTO v_company FROM public.profiles WHERE id = p_actor;
  IF NOT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = p_actor
    AND company_id = v_company AND role = 'owner') THEN
    RAISE EXCEPTION 'Apenas proprietários podem cancelar a assinatura.';
  END IF;
  PERFORM id FROM public.companies WHERE id = v_company FOR UPDATE;
  IF EXISTS (SELECT 1 FROM public.jobs WHERE company_id = v_company AND type = 'cancel.cleanup') THEN
    RETURN;
  END IF;

  SELECT jsonb_build_object(
    'paths', coalesce((SELECT jsonb_agg(DISTINCT storage_path) FROM (
      SELECT storage_path FROM public.imports WHERE company_id = v_company
      UNION ALL
      SELECT storage_path FROM public.v3_imports WHERE company_id = v_company
    ) files WHERE split_part(storage_path, '/', 1) = v_company::text), '[]'::jsonb),
    'users', coalesce((SELECT jsonb_agg(id ORDER BY (id = p_actor)) FROM public.profiles
      WHERE company_id = v_company), '[]'::jsonb)
  ) INTO v_cleanup;

  UPDATE public.subscriptions SET status = 'CANCELED', canceled_at = now(),
    cancellation_reason = p_reason WHERE company_id = v_company;
  UPDATE public.companies SET active = false WHERE id = v_company;

  DELETE FROM public.v3_row_snapshots WHERE company_id = v_company;
  DELETE FROM public.v3_audit_log WHERE company_id = v_company;
  DELETE FROM public.v3_financial_transactions WHERE company_id = v_company;
  DELETE FROM public.v3_import_rows WHERE company_id = v_company;
  DELETE FROM public.v3_imports WHERE company_id = v_company;
  DELETE FROM public.import_errors WHERE company_id = v_company;
  DELETE FROM public.import_matches WHERE company_id = v_company;
  DELETE FROM public.import_rows WHERE company_id = v_company;
  DELETE FROM public.import_knowledge_base WHERE company_id = v_company;
  DELETE FROM public.imports WHERE company_id = v_company;
  DELETE FROM public.message_logs WHERE company_id = v_company;
  DELETE FROM public.message_queue WHERE company_id = v_company;
  DELETE FROM public.campaigns WHERE company_id = v_company;
  DELETE FROM public.message_templates WHERE company_id = v_company;
  DELETE FROM public.financial_transactions WHERE company_id = v_company;
  DELETE FROM public.providers WHERE company_id = v_company;
  DELETE FROM public.appointments WHERE company_id = v_company;
  DELETE FROM public.return_opportunities WHERE company_id = v_company;
  DELETE FROM public.recovery_tasks WHERE company_id = v_company;
  DELETE FROM public.recovery_opportunities WHERE company_id = v_company;
  DELETE FROM public.client_contacts WHERE company_id = v_company;
  DELETE FROM public.client_behavior_profiles WHERE company_id = v_company;
  DELETE FROM public.offering_behavior_profiles WHERE company_id = v_company;
  DELETE FROM public.payment_behavior_profiles WHERE company_id = v_company;
  DELETE FROM public.notifications WHERE company_id = v_company;
  DELETE FROM public.audit_logs WHERE company_id = v_company;
  DELETE FROM public.clients WHERE company_id = v_company;
  DELETE FROM public.services WHERE company_id = v_company;
  DELETE FROM public.professionals WHERE company_id = v_company;
  DELETE FROM public.company_features WHERE company_id = v_company;
  DELETE FROM public.integrations WHERE company_id = v_company;
  DELETE FROM public.invitations WHERE company_id = v_company;

  UPDATE public.jobs SET status = 'CANCELLED', finished_at = now()
  WHERE company_id = v_company AND status = 'PENDING';
  INSERT INTO public.jobs (company_id, type, payload, max_attempts)
  VALUES (v_company, 'cancel.cleanup', v_cleanup, 8);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.cancel_company_preserving_billing(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_company_preserving_billing(uuid, text) TO service_role;
