ALTER TABLE public.appointments ADD COLUMN v3_origin_row_id uuid UNIQUE;
ALTER TABLE public.return_opportunities ADD COLUMN v3_origin_row_id uuid UNIQUE;
