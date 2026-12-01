CREATE FUNCTION public.financial_daily_totals(p_company uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb)
  FROM (
    SELECT transaction_date, type, is_personal, status, sum(amount) AS amount
    FROM public.financial_transactions
    WHERE company_id = p_company
      AND (p_from IS NULL OR transaction_date >= p_from)
      AND (p_to IS NULL OR transaction_date < p_to)
    GROUP BY transaction_date, type, is_personal, status
  ) t;
$$;
CREATE FUNCTION public.company_history_months(p_company uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'financial', coalesce((SELECT jsonb_agg(DISTINCT to_char(transaction_date, 'YYYY-MM'))
      FROM public.financial_transactions WHERE company_id = p_company), '[]'::jsonb),
    'appointments', coalesce((SELECT jsonb_agg(DISTINCT to_char(start_datetime AT TIME ZONE 'UTC', 'YYYY-MM'))
      FROM public.appointments WHERE company_id = p_company), '[]'::jsonb)
  );
$$;
REVOKE EXECUTE ON FUNCTION public.financial_daily_totals(uuid, date, date) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.company_history_months(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.financial_daily_totals(uuid, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.company_history_months(uuid) TO authenticated;
