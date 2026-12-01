CREATE FUNCTION public.create_onboarding_company(
  p_user_id uuid, p_name text, p_phone text, p_owner_name text, p_email text, p_vertical text
)
RETURNS TABLE (company_id uuid, already_existed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_company_id uuid;
BEGIN
  -- Serialize duplicate onboarding requests even when the profile does not exist yet.
  PERFORM 1 FROM auth.users WHERE id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Usuário não encontrado.';
  END IF;

  SELECT profiles.company_id INTO v_company_id
  FROM public.profiles WHERE id = p_user_id FOR UPDATE;
  IF v_company_id IS NOT NULL THEN
    RETURN QUERY SELECT v_company_id, true;
    RETURN;
  END IF;

  INSERT INTO public.companies (name, phone, email, plan, vertical)
  VALUES (p_name, p_phone, p_email, 'starter', p_vertical::public.business_vertical)
  RETURNING id INTO v_company_id;

  INSERT INTO public.profiles (id, company_id, name, email)
  VALUES (p_user_id, v_company_id, p_owner_name, p_email)
  ON CONFLICT (id) DO UPDATE SET
    company_id = EXCLUDED.company_id, name = EXCLUDED.name, email = EXCLUDED.email;

  INSERT INTO public.user_roles (user_id, company_id, role)
  VALUES (p_user_id, v_company_id, 'owner');

  RETURN QUERY SELECT v_company_id, false;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.create_onboarding_company(uuid, text, text, text, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_onboarding_company(uuid, text, text, text, text, text)
  TO service_role;
