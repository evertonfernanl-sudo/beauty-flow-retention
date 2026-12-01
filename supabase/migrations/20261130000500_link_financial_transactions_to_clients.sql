ALTER TABLE public.financial_transactions
  ADD COLUMN IF NOT EXISTS client_id uuid,
  ADD COLUMN IF NOT EXISTS client_name text;

CREATE UNIQUE INDEX IF NOT EXISTS clients_company_id_id_uidx ON public.clients (company_id, id);

ALTER TABLE public.financial_transactions
  ADD CONSTRAINT financial_transactions_company_client_fkey
  FOREIGN KEY (company_id, client_id)
  REFERENCES public.clients (company_id, id)
  ON DELETE SET NULL (client_id)
  NOT VALID;

CREATE INDEX IF NOT EXISTS financial_transactions_company_client_idx
  ON public.financial_transactions (company_id, client_id);
