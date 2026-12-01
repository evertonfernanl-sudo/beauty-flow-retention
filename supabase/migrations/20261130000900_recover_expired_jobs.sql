CREATE FUNCTION public.recover_expired_jobs()
RETURNS void
LANGUAGE sql
SET search_path = ''
AS $$
  -- Repair the acknowledgement for import work already committed by the application.
  UPDATE public.jobs j
  SET status = 'DONE', finished_at = now(), last_error = NULL,
      result = jsonb_build_object('recovered', true)
  WHERE j.status = 'RUNNING' AND coalesce(j.started_at, j.updated_at) < now() - interval '30 minutes'
    AND (
      (j.type = 'import.parse' AND EXISTS (
        SELECT 1 FROM public.imports i WHERE i.company_id = j.company_id
          AND i.id::text = j.payload->>'import_id' AND i.status = 'completed'
      )) OR
      (j.type = 'import.apply_row' AND EXISTS (
        SELECT 1 FROM public.import_rows r WHERE r.company_id = j.company_id
          AND r.id::text = j.payload->>'row_id' AND r.status = 'applied'
      ))
    );

  UPDATE public.jobs
  SET status = CASE WHEN (
        type IN ('noop', 'recovery.refresh', 'returns.refresh', 'reset.cleanup', 'cancel.cleanup')
        OR (type = 'campaign.record' AND payload->>'record_once' = 'true')
      ) AND attempts < max_attempts THEN 'PENDING' ELSE 'FAILED' END,
      finished_at = CASE WHEN (
        type IN ('noop', 'recovery.refresh', 'returns.refresh', 'reset.cleanup', 'cancel.cleanup')
        OR (type = 'campaign.record' AND payload->>'record_once' = 'true')
      ) AND attempts < max_attempts THEN NULL ELSE now() END,
      last_error = 'Prazo de execução expirado. Confira os efeitos antes de reprocessar uma falha.'
  WHERE status = 'RUNNING' AND coalesce(started_at, updated_at) < now() - interval '30 minutes';
$$;

CREATE FUNCTION public.finish_claimed_job(
  p_id uuid, p_attempt integer, p_ok boolean, p_result jsonb DEFAULT NULL, p_error text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE public.jobs
  SET status = CASE WHEN p_ok THEN 'DONE' WHEN attempts >= max_attempts THEN 'FAILED' ELSE 'PENDING' END,
      finished_at = CASE WHEN p_ok OR attempts >= max_attempts THEN now() ELSE NULL END,
      scheduled_at = CASE WHEN NOT p_ok AND attempts < max_attempts
                          THEN now() + (attempts * interval '30 seconds') ELSE scheduled_at END,
      result = CASE WHEN p_ok THEN p_result ELSE result END,
      last_error = CASE WHEN p_ok THEN NULL ELSE p_error END
  WHERE id = p_id AND status = 'RUNNING' AND attempts = p_attempt;
  RETURN FOUND;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.recover_expired_jobs() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.recover_expired_jobs() TO service_role;
REVOKE EXECUTE ON FUNCTION public.finish_claimed_job(uuid, integer, boolean, jsonb, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finish_claimed_job(uuid, integer, boolean, jsonb, text) TO service_role;
