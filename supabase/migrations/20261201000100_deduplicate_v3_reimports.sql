CREATE FUNCTION public.v3_statement_row_key(p_row jsonb)
RETURNS text
LANGUAGE sql IMMUTABLE STRICT
SET search_path = ''
AS $$
  SELECT CASE
    WHEN nullif(p_row->>'transaction_date', '') IS NULL
      OR jsonb_typeof(p_row->'amount') IS DISTINCT FROM 'number'
      OR nullif(btrim(p_row->>'description'), '') IS NULL THEN NULL
    ELSE encode(sha256(convert_to(jsonb_build_array(
      p_row->>'transaction_date',
      trim_scale((p_row->>'amount')::numeric),
      lower(btrim(regexp_replace(p_row->>'description', '[[:space:]]+', ' ', 'g'))),
      nullif(lower(btrim(p_row->>'document_number')), ''),
      nullif(lower(btrim(regexp_replace(p_row->>'client_name', '[[:space:]]+', ' ', 'g'))), ''),
      CASE WHEN jsonb_typeof(p_row->'balance') = 'number'
        THEN trim_scale((p_row->>'balance')::numeric) END
    )::text, 'UTF8')), 'hex')
  END;
$$;

ALTER TABLE public.v3_import_rows ADD COLUMN statement_row_key text
  GENERATED ALWAYS AS (public.v3_statement_row_key(canonical)) STORED;

CREATE INDEX v3_import_rows_statement_rank_idx ON public.v3_import_rows
  (company_id, import_id, statement_row_key, row_index);

ALTER TABLE public.v3_financial_transactions
  ADD COLUMN statement_row_key text,
  ADD COLUMN statement_occurrence integer;

-- Keep previous records intact, including any duplicates already posted.
WITH ranked AS (
  SELECT id, company_id, statement_row_key,
    row_number() OVER (PARTITION BY company_id, import_id, statement_row_key ORDER BY row_index) AS occurrence
  FROM public.v3_import_rows
  WHERE statement_row_key IS NOT NULL AND status <> 'LINE_FAILED'
)
UPDATE public.v3_financial_transactions tx
SET statement_row_key = ranked.statement_row_key, statement_occurrence = ranked.occurrence
FROM ranked
WHERE tx.v3_row_id = ranked.id AND tx.company_id = ranked.company_id;

CREATE INDEX v3_transactions_statement_occurrence_idx ON public.v3_financial_transactions
  (company_id, statement_row_key, statement_occurrence)
  WHERE statement_row_key IS NOT NULL;

CREATE FUNCTION public.flag_v3_reimported_rows(p_import_id uuid)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer;
BEGIN
  WITH ranked AS (
    SELECT id, company_id, statement_row_key,
      row_number() OVER (PARTITION BY company_id, statement_row_key ORDER BY row_index) AS occurrence
    FROM public.v3_import_rows
    WHERE import_id = p_import_id AND statement_row_key IS NOT NULL AND status <> 'LINE_FAILED'
  )
  UPDATE public.v3_import_rows r
  SET status = 'skipped',
      possible_duplicate = true,
      applied_result = jsonb_build_object('duplicate_reimport', true)
  FROM ranked
  WHERE r.id = ranked.id AND r.status IN ('OK', 'LINE_REVIEW')
    AND EXISTS (
      SELECT 1 FROM public.v3_financial_transactions tx
      WHERE tx.company_id = ranked.company_id AND tx.statement_row_key = ranked.statement_row_key
        AND tx.statement_occurrence = ranked.occurrence
        AND tx.v3_row_id IS DISTINCT FROM r.id
    );
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.flag_v3_reimported_rows(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.flag_v3_reimported_rows(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.apply_v3_financial_row(p_row_id uuid, p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_row public.v3_import_rows;
  v_transaction uuid;
  v_created boolean := false;
  v_occurrence integer;
  v_client uuid := (p_payload->>'client_id')::uuid;
BEGIN
  SELECT * INTO v_row FROM public.v3_import_rows WHERE id = p_row_id FOR UPDATE;
  IF NOT FOUND OR v_row.status = 'LINE_FAILED' THEN
    RAISE EXCEPTION 'Linha indisponível para aplicação.';
  END IF;

  SELECT id INTO v_transaction FROM public.v3_financial_transactions
  WHERE company_id = v_row.company_id AND v3_row_id = v_row.id
  ORDER BY (id::text = coalesce(v_row.applied_result->>'transaction_id', '')) DESC, created_at, id
  LIMIT 1;

  IF v_transaction IS NULL THEN
    IF v_row.status = 'skipped' AND v_row.applied_result->>'duplicate_reimport' = 'true' THEN
      RETURN jsonb_build_object('duplicate', true, 'created', false);
    END IF;
    IF v_row.statement_row_key IS NOT NULL THEN
      -- Serialize applications of matching statement rows, including uploads in parallel.
      PERFORM pg_advisory_xact_lock(hashtextextended(v_row.company_id::text || ':' || v_row.statement_row_key, 0));
      SELECT count(*) INTO v_occurrence
      FROM public.v3_import_rows earlier
      WHERE earlier.company_id = v_row.company_id AND earlier.import_id = v_row.import_id
        AND earlier.statement_row_key = v_row.statement_row_key AND earlier.row_index <= v_row.row_index
        AND earlier.status <> 'LINE_FAILED';

      IF EXISTS (SELECT 1 FROM public.v3_financial_transactions tx
        WHERE tx.company_id = v_row.company_id AND tx.statement_row_key = v_row.statement_row_key
          AND tx.statement_occurrence = v_occurrence) THEN
        UPDATE public.v3_import_rows SET status = 'skipped', possible_duplicate = true,
          applied_result = jsonb_build_object('duplicate_reimport', true)
        WHERE id = v_row.id;
        RETURN jsonb_build_object('duplicate', true, 'created', false);
      END IF;
    END IF;
    v_created := true;
    IF v_client IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.clients WHERE id = v_client AND company_id = v_row.company_id
    ) THEN
      RAISE EXCEPTION 'Cliente fora da empresa da importação.';
    END IF;
    INSERT INTO public.v3_financial_transactions (
      company_id, v3_row_id, type, category, description, amount,
      transaction_date, client_id, service_id, is_personal, revenue_type, notes,
      statement_row_key, statement_occurrence
    ) VALUES (
      v_row.company_id, v_row.id, p_payload->>'type', p_payload->>'category',
      p_payload->>'description', (p_payload->>'amount')::numeric,
      (p_payload->>'transaction_date')::date, v_client, v_row.resolved_service_id,
      (p_payload->>'is_personal')::boolean, p_payload->>'revenue_type', p_payload->>'notes',
      v_row.statement_row_key, v_occurrence
    ) RETURNING id INTO v_transaction;

    UPDATE public.v3_import_rows SET status = 'applied', resolved_client_id = v_client,
      applied_result = jsonb_build_object('transaction_id', v_transaction,
        'provider_id', p_payload->'provider_id', 'applied_at', now(), 'tracked_origin', true)
    WHERE id = v_row.id;
  ELSIF v_row.status IS DISTINCT FROM 'applied'
      OR v_row.applied_result->>'transaction_id' IS DISTINCT FROM v_transaction::text THEN
    UPDATE public.v3_import_rows SET status = 'applied',
      applied_result = coalesce(v_row.applied_result, '{}'::jsonb)
        || jsonb_build_object('transaction_id', v_transaction, 'applied_at', now())
    WHERE id = v_row.id;
  END IF;
  RETURN jsonb_build_object('transaction_id', v_transaction, 'created', v_created);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.apply_v3_financial_row(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.apply_v3_financial_row(uuid, jsonb) TO authenticated, service_role;
