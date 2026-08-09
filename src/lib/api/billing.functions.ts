import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";

export const cancelSubscription = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .inputValidator((input) =>
    z
      .object({
        reason: z.string().min(2, "Motivo é obrigatório"),
      })
      .parse(input),
  )
  .handler(async ({ data, context }) => {
    const { supabase, userId } = context;
    const { supabaseAdmin } = await import("@/integrations/supabase/client.server");

    // 1) Verify the current user is owner of the company
    const { data: currentRoleRow } = await supabase
      .from("user_roles")
      .select("role, company_id")
      .eq("user_id", userId)
      .maybeSingle();

    if (!currentRoleRow || currentRoleRow.role !== "owner") {
      throw new Error("Permissão negada. Apenas proprietários podem cancelar a assinatura.");
    }

    const companyId = currentRoleRow.company_id;

    // 2) Mark subscription as canceled (kept for billing history until deletion)
    const { error } = await supabaseAdmin
      .from("subscriptions")
      .update({
        status: "CANCELED",
        canceled_at: new Date().toISOString(),
        cancellation_reason: data.reason,
      })
      .eq("company_id", companyId);

    if (error) {
      throw new Error(`Falha ao cancelar a assinatura: ${error.message}`);
    }

    // 3) Hard delete every piece of company data (dependency order)
    const tablesInOrder = [
      "v3_row_snapshots",
      "v3_audit_log",
      "v3_financial_transactions",
      "v3_import_rows",
      "v3_imports",
      "import_errors",
      "import_matches",
      "import_rows",
      "import_knowledge_base",
      "imports",
      "message_logs",
      "message_queue",
      "campaigns",
      "message_templates",
      "financial_transactions",
      "providers",
      "appointments",
      "return_opportunities",
      "recovery_tasks",
      "recovery_opportunities",
      "client_contacts",
      "client_behavior_profiles",
      "offering_behavior_profiles",
      "payment_behavior_profiles",
      "notifications",
      "audit_logs",
      "jobs",
      "clients",
      "services",
      "professionals",
      "company_features",
      "integrations",
      "invitations",
      "invoices",
      "subscriptions",
    ] as const;

    for (const table of tablesInOrder) {
      const { error: delErr } = await supabaseAdmin
        .from(table as never)
        .delete()
        .eq("company_id", companyId);
      if (delErr) {
        console.error(`[ACCOUNT DELETION] Failed to clear ${table}:`, delErr.message);
      }
    }

    // 4) Remove all members (profiles, roles and auth users)
    const { data: members } = await supabaseAdmin
      .from("profiles")
      .select("id")
      .eq("company_id", companyId);

    const memberIds = (members ?? []).map((m) => m.id);
    // Ensure the requesting user is removed last
    const ordered = [...memberIds.filter((id) => id !== userId), userId];

    for (const id of ordered) {
      await supabaseAdmin.from("user_roles").delete().eq("user_id", id);
      await supabaseAdmin.from("profiles").delete().eq("id", id);
      try {
        await supabaseAdmin.auth.admin.deleteUser(id);
      } catch (e) {
        console.error(`[ACCOUNT DELETION] Failed to delete auth user ${id}:`, e);
      }
    }

    // 5) Finally remove the company itself
    const { error: companyErr } = await supabaseAdmin
      .from("companies")
      .delete()
      .eq("id", companyId);

    if (companyErr) {
      console.error("[ACCOUNT DELETION] Failed to delete company:", companyErr.message);
      // Fallback: at least deactivate it so access is blocked
      await supabaseAdmin.from("companies").update({ active: false }).eq("id", companyId);
    }

    return { ok: true, deleted: true };
  });
