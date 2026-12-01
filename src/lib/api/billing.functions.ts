import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";

export const cancelSubscription = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .validator((input) =>
    z
      .object({
        reason: z.string().min(2, "Motivo é obrigatório"),
      })
      .parse(input),
  )
  .handler(async ({ data, context }) => {
    const { supabaseAdmin } = await import("@/integrations/supabase/client.server");
    const { error } = await supabaseAdmin.rpc("cancel_company_preserving_billing", {
      p_actor: context.userId, p_reason: data.reason,
    });
    if (error) throw new Error(error.message);

    return { ok: true, cleanupPending: true };
  });
