import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";

const MergeInput = z.object({
  sourceId: z.string().uuid(),
  targetId: z.string().uuid(),
}).refine(({ sourceId, targetId }) => sourceId.toLowerCase() !== targetId.toLowerCase(), {
  message: "Selecione dois clientes diferentes.",
  path: ["targetId"],
});

export const mergeClientsServer = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .validator((i) => MergeInput.parse(i))
  .handler(async ({ data, context }) => {
    const { supabaseAdmin } = await import("@/integrations/supabase/client.server");
    const { error } = await supabaseAdmin.rpc("merge_company_clients", {
      p_actor: context.userId,
      p_source: data.sourceId,
      p_target: data.targetId,
    });
    if (error?.code === "23505") {
      throw new Error("Os cadastros têm registros conflitantes. Resolva-os antes de mesclar.");
    }
    if (error) throw new Error(error.message);
    return { success: true };
  });
