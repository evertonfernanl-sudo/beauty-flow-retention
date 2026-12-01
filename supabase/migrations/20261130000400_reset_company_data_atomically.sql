CREATE FUNCTION public.reset_company_data(p_company_id uuid, p_user_id uuid, p_digest text)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_cleanup jsonb;
BEGIN
  IF NOT public.consume_system_reset_challenge(p_company_id, p_user_id, p_digest) THEN
    RETURN false;
  END IF;

  SELECT jsonb_build_object(
    'actor', p_user_id,
    'paths', coalesce((SELECT jsonb_agg(DISTINCT storage_path) FROM public.imports
      WHERE company_id = p_company_id
        AND split_part(storage_path, '/', 1) = p_company_id::text
        AND NOT EXISTS (SELECT 1 FROM public.v3_imports v
          WHERE v.company_id = p_company_id AND v.storage_path = imports.storage_path)), '[]'::jsonb),
    'users', coalesce((SELECT jsonb_agg(id) FROM public.profiles
      WHERE company_id = p_company_id AND id <> p_user_id), '[]'::jsonb)
  ) INTO v_cleanup;

  IF v_cleanup->'paths' <> '[]'::jsonb OR v_cleanup->'users' <> '[]'::jsonb THEN
    INSERT INTO public.jobs (company_id, type, payload, max_attempts)
    VALUES (p_company_id, 'reset.cleanup', v_cleanup, 8);
  END IF;

  DELETE FROM public.financial_transactions WHERE company_id = p_company_id;
  DELETE FROM public.appointments WHERE company_id = p_company_id;
  DELETE FROM public.return_opportunities WHERE company_id = p_company_id;
  DELETE FROM public.recovery_tasks WHERE company_id = p_company_id;
  DELETE FROM public.recovery_opportunities WHERE company_id = p_company_id;
  DELETE FROM public.client_contacts WHERE company_id = p_company_id;
  DELETE FROM public.client_behavior_profiles WHERE company_id = p_company_id;
  DELETE FROM public.offering_behavior_profiles WHERE company_id = p_company_id;
  DELETE FROM public.payment_behavior_profiles WHERE company_id = p_company_id;
  DELETE FROM public.import_errors WHERE company_id = p_company_id;
  DELETE FROM public.import_matches WHERE company_id = p_company_id;
  DELETE FROM public.import_rows WHERE company_id = p_company_id;
  DELETE FROM public.import_knowledge_base WHERE company_id = p_company_id;
  DELETE FROM public.imports WHERE company_id = p_company_id;
  DELETE FROM public.campaigns WHERE company_id = p_company_id;
  DELETE FROM public.message_queue WHERE company_id = p_company_id;
  DELETE FROM public.message_logs WHERE company_id = p_company_id;
  DELETE FROM public.message_templates WHERE company_id = p_company_id;
  DELETE FROM public.notifications WHERE company_id = p_company_id;
  DELETE FROM public.audit_logs WHERE company_id = p_company_id;
  DELETE FROM public.clients WHERE company_id = p_company_id;
  DELETE FROM public.services WHERE company_id = p_company_id;
  DELETE FROM public.professionals WHERE company_id = p_company_id;

  INSERT INTO public.message_templates (
    company_id, name, type, channel, body, variables, is_default, active, cadence_offsets, category
  ) VALUES (
    p_company_id, 'Retorno padrão', 'RETURN', 'WHATSAPP',
    'Olá {{primeiro_nome}}! Já está chegando o momento ideal para você voltar à {{empresa}}. Clique para escolher seu horário: {{link_agendamento}}',
    ARRAY['primeiro_nome', 'empresa', 'link_agendamento'], true, true, ARRAY[-7, -3, 0, 7], 'retorno'
  ), (
    p_company_id, 'Reativação 90 dias', 'REACTIVATION', 'WHATSAPP',
    'Olá {{primeiro_nome}}! Sentimos sua falta na {{empresa}}. Que tal voltar com uma condição especial? {{link_agendamento}}',
    ARRAY['primeiro_nome', 'empresa', 'link_agendamento'], true, true, ARRAY[0, 7, 15], 'reativacao'
  );
  RETURN true;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.reset_company_data(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reset_company_data(uuid, uuid, text)
  TO service_role;
