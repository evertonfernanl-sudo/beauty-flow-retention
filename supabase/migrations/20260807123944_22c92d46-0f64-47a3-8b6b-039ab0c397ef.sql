-- Remove client-facing SELECT exposure of invitations (including the token column)
DROP POLICY IF EXISTS "invitations select owner admin" ON public.invitations;
DROP POLICY IF EXISTS "invitations manage owner/admin" ON public.invitations;

REVOKE ALL ON public.invitations FROM anon, authenticated;
GRANT ALL ON public.invitations TO service_role;