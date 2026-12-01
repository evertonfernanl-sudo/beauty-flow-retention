import { createFileRoute, Outlet, redirect, useRouter } from "@tanstack/react-router";
import { supabase } from "@/integrations/supabase/client";

import { TotpSecurity } from "@/components/TotpSecurity";

export const Route = createFileRoute("/_authenticated")({
  ssr: false,
  beforeLoad: async ({ location }) => {
    const { data, error } = await supabase.auth.getUser();
    if (error || !data.user) throw redirect({ to: "/auth" });

    // Check if password reset is required
    const isResetRequired = data.user.user_metadata?.password_reset_required === true;
    if (isResetRequired && location.pathname !== "/reset-password") {
      throw redirect({ to: "/reset-password" });
    }

    const { data: assurance, error: assuranceError } = await supabase.auth.mfa.getAuthenticatorAssuranceLevel();
    if (assuranceError) throw assuranceError;
    return { user: data.user, needsMfa: assurance.nextLevel === "aal2" && assurance.currentLevel !== "aal2" };
  },
  component: AuthenticatedContent,
});


function AuthenticatedContent() {
  const { needsMfa } = Route.useRouteContext();
  const router = useRouter();
  if (!needsMfa) return <Outlet />;
  return (
    <main className="mx-auto max-w-sm space-y-4 p-6">
      <h1 className="text-xl font-semibold">Autenticação em dois fatores</h1>
      <TotpSecurity challenge onVerified={() => void router.invalidate()} />
      <button type="button" onClick={async () => {
        await supabase.auth.signOut();
        await router.navigate({ to: "/auth" });
      }}>Trocar de conta</button>
    </main>
  );
}
