-- Keep tenant isolation and preserve explicitly granted reporting access.
ALTER POLICY "tx_select_own_company" ON public.financial_transactions
  USING (
    company_id = public.get_user_company(auth.uid())
    AND (
      public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
      OR EXISTS (
        SELECT 1
        FROM public.user_roles AS role_grant
        WHERE role_grant.user_id = auth.uid()
          AND role_grant.company_id = financial_transactions.company_id
          AND role_grant.role = 'employee'
          AND (
            role_grant.permissions @> '{"view_financial": true}'::jsonb
            OR role_grant.permissions @> '{"view_dashboard": true}'::jsonb
          )
      )
    )
  );

-- Older installations have more than one permissive policy for providers.
CREATE POLICY "providers_require_company_admin" ON public.providers
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner', 'admin'))
  WITH CHECK (public.has_any_role(auth.uid(), company_id, 'owner', 'admin'));

ALTER POLICY "company members update appointments" ON public.appointments
  USING (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  )
  WITH CHECK (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  );

ALTER POLICY "company members insert appointments" ON public.appointments
  WITH CHECK (
    company_id = public.get_user_company(auth.uid())
    AND (
      status = 'SCHEDULED'
      OR public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
    )
  );
