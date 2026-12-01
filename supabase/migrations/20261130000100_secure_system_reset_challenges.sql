CREATE TABLE public.system_reset_challenges (
  company_id uuid PRIMARY KEY REFERENCES public.companies(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  digest text NOT NULL,
  expires_at timestamptz NOT NULL,
  attempts integer NOT NULL DEFAULT 0
);

ALTER TABLE public.system_reset_challenges ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.system_reset_challenges FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.system_reset_challenges TO service_role;

UPDATE public.company_features SET config = '{}'::jsonb WHERE feature = 'system_reset';

CREATE FUNCTION public.consume_system_reset_challenge(
  p_company_id uuid, p_user_id uuid, p_digest text
)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  DELETE FROM public.system_reset_challenges
  WHERE company_id = p_company_id AND user_id = p_user_id
    AND expires_at > now() AND attempts < 5 AND digest = p_digest;
  IF FOUND THEN
    RETURN true;
  END IF;

  UPDATE public.system_reset_challenges
  SET attempts = attempts + 1
  WHERE company_id = p_company_id AND user_id = p_user_id
    AND expires_at > now() AND attempts < 5;
  RETURN false;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.consume_system_reset_challenge(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_system_reset_challenge(uuid, uuid, text)
  TO service_role;
