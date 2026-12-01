ALTER TABLE public.campaigns ADD COLUMN open_attempt_count integer
  CHECK (open_attempt_count >= 0);
