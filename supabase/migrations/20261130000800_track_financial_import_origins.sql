ALTER TABLE public.financial_transactions
  ADD COLUMN v3_origin_row_id uuid UNIQUE,
  ADD COLUMN legacy_origin_import_id uuid,
  ADD COLUMN legacy_origin_row_index integer,
  ADD CONSTRAINT financial_legacy_origin_unique UNIQUE (legacy_origin_import_id, legacy_origin_row_index);
