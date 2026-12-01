import { createServerFn } from "@tanstack/react-start";
import { z } from "zod";
import { requireSupabaseAuth } from "@/integrations/supabase/auth-middleware";

async function resetDigest(companyId: string, userId: string, code: string) {
  const { createHmac } = await import("node:crypto");
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!key) throw new Error("Serviço de reset indisponível.");
  return createHmac("sha256", key)
    .update(JSON.stringify(["system-reset", companyId, userId, code]))
    .digest("hex");
}

export const requestSystemResetCode = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .handler(async ({ context }) => {
    const { supabase, userId } = context;
    const { supabaseAdmin } = await import("@/integrations/supabase/client.server");

    // 1) Verify the current user is owner or admin of the company
    const { data: currentRoleRow } = await supabase
      .from("user_roles")
      .select("role, company_id")
      .eq("user_id", userId)
      .maybeSingle();

    if (!currentRoleRow || (currentRoleRow.role !== "owner" && currentRoleRow.role !== "admin")) {
      throw new Error(
        "Permissão negada. Apenas administradores e proprietários podem solicitar o reset do sistema.",
      );
    }

    const companyId = currentRoleRow.company_id;

    const { data: account, error: accountError } = await supabaseAdmin.auth.admin.getUserById(userId);
    const userEmail = account?.user?.email;
    if (accountError || !userEmail || !account.user.email_confirmed_at) {
      throw new Error("E-mail confirmado do usuário indisponível.");
    }

    const { randomInt } = await import("node:crypto");
    const code = randomInt(100000, 1000000).toString();
    const digest = await resetDigest(companyId, userId, code);

    const LOVABLE_API_KEY = process.env.LOVABLE_API_KEY;
    const RESEND_API_KEY = process.env.RESEND_API_KEY;

    if (!LOVABLE_API_KEY) {
      throw new Error(
        "LOVABLE_API_KEY não configurada no servidor. É necessária para envio de e-mails via gateway.",
      );
    }

    if (!RESEND_API_KEY) {
      throw new Error(
        "Chave de API do Resend (RESEND_API_KEY) não configurada no servidor. Conecte o connector Resend no projeto para habilitar o envio de e-mails de segurança.",
      );
    }

    try {
      const res = await fetch("https://connector-gateway.lovable.dev/resend/emails", {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${LOVABLE_API_KEY}`,
          "X-Connection-Api-Key": RESEND_API_KEY,
        },
        body: JSON.stringify({
          from: "BeautyFlow <onboarding@resend.dev>",
          to: userEmail,
          subject: "Código de Segurança - Zerar Sistema BeautyFlow",
          html: `
            <div style="font-family: sans-serif; max-width: 600px; margin: 0 auto; padding: 20px; border: 1px solid #e2e8f0; border-radius: 8px;">
              <h2 style="color: #ec4899; text-align: center;">Zerar Sistema BeautyFlow</h2>
              <p>Olá.</p>
              <p>Você solicitou a exclusão definitiva e o reset de todos os dados do seu sistema BeautyFlow.</p>
              <p>Para confirmar esta ação, insira o código de segurança de 6 dígitos abaixo no sistema:</p>
              <div style="background-color: #f8fafc; padding: 15px; border-radius: 6px; text-align: center; margin: 20px 0;">
                <span style="font-size: 32px; font-weight: bold; letter-spacing: 4px; font-family: monospace; color: #1e293b;">${code}</span>
              </div>
              <p style="color: #64748b; font-size: 14px;">Este código é válido por <strong>15 minutos</strong>.</p>
              <p style="color: #ef4444; font-size: 14px; font-weight: bold; margin-top: 20px;">Atenção: Esta ação é irreversível e apagará todos os clientes, agendamentos, serviços, profissionais, lançamentos financeiros e outros dados.</p>
              <p style="color: #64748b; font-size: 12px; margin-top: 30px; border-top: 1px solid #e2e8f0; padding-top: 15px;">Se você não solicitou este reset, ignore este e-mail e altere sua senha de acesso imediatamente.</p>
            </div>
          `,
        }),
      });

      if (!res.ok) throw new Error("Falha no serviço Resend.");
    } catch {
      throw new Error("Erro ao enviar e-mail via Resend.");
    }

    const { error } = await supabaseAdmin.from("system_reset_challenges").upsert({
      company_id: companyId,
      user_id: userId,
      digest,
      expires_at: new Date(Date.now() + 15 * 60 * 1000).toISOString(),
      attempts: 0,
    });
    if (error) throw new Error("Falha ao salvar código de segurança.");

    return {
      ok: true,
    };
  });

export const verifyAndResetSystem = createServerFn({ method: "POST" })
  .middleware([requireSupabaseAuth])
  .validator((input) =>
    z
      .object({
        code: z.string().trim().regex(/^\d{6}$/),
      })
      .parse(input),
  )
  .handler(async ({ data, context }) => {
    const { supabase, userId } = context;
    const { supabaseAdmin } = await import("@/integrations/supabase/client.server");

    // 1) Verify the current user is owner or admin of the company
    const { data: currentRoleRow } = await supabase
      .from("user_roles")
      .select("role, company_id")
      .eq("user_id", userId)
      .maybeSingle();

    if (!currentRoleRow || (currentRoleRow.role !== "owner" && currentRoleRow.role !== "admin")) {
      throw new Error(
        "Permissão negada. Apenas administradores e proprietários podem zerar o sistema.",
      );
    }

    const companyId = currentRoleRow.company_id;

    const { data: completed, error } = await supabaseAdmin.rpc("reset_company_data", {
      p_company_id: companyId,
      p_user_id: userId,
      p_digest: await resetDigest(companyId, userId, data.code),
    });
    if (error) {
      console.error("[SYSTEM RESET] Falha ao limpar dados da empresa:", error.code);
      throw new Error("Falha ao limpar os dados da empresa. Nenhuma alteração foi confirmada.");
    }
    if (!completed) {
      throw new Error("Código inválido, expirado ou já utilizado. Solicite um novo código.");
    }

    return { ok: true, cleanupMayContinue: true };
  });
