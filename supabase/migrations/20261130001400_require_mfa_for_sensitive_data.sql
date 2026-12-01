CREATE FUNCTION public.session_meets_mfa_requirement()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(auth.jwt()->>'aal' = 'aal2', false)
    OR NOT EXISTS (
      SELECT 1 FROM auth.mfa_factors
      WHERE user_id = auth.uid() AND status = 'verified'
    );
$$;
REVOKE EXECUTE ON FUNCTION public.session_meets_mfa_requirement() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.session_meets_mfa_requirement() TO authenticated;

DO $$
DECLARE
  table_name text;
BEGIN
  FOREACH table_name IN ARRAY ARRAY[
    'clients', 'client_contacts', 'appointments', 'financial_transactions',
    'v3_financial_transactions', 'v3_imports', 'v3_import_rows', 'imports',
    'import_rows', 'subscriptions', 'invoices', 'user_roles'
  ] LOOP
    EXECUTE format(
      'CREATE POLICY require_verified_session ON public.%I AS RESTRICTIVE FOR ALL TO authenticated
         USING ((SELECT public.session_meets_mfa_requirement()))
         WITH CHECK ((SELECT public.session_meets_mfa_requirement()))',
      table_name
    );
  END LOOP;
END;
$$;
