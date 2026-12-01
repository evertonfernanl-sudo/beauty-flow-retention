import { useEffect, useState } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { supabase } from "@/integrations/supabase/client";
import { toast } from "sonner";

export function TotpSecurity({ challenge = false, onVerified }: {
  challenge?: boolean;
  onVerified?: () => void;
}) {
  const [verified, setVerified] = useState<{ id: string; friendly_name?: string }[]>([]);
  const [enrollment, setEnrollment] = useState<{ id: string; qr_code: string; secret: string }>();
  const [selectedFactor, setSelectedFactor] = useState("");
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);

  async function refresh() {
    const { data, error } = await supabase.auth.mfa.listFactors();
    if (error) throw error;
    setVerified(data.totp);
  }

  useEffect(() => { void refresh().catch((error: Error) => toast.error(error.message)); }, []);

  async function perform(action: () => Promise<void>) {
    setBusy(true);
    try { await action(); }
    catch (error) { toast.error(error instanceof Error ? error.message : "Falha na autenticação."); }
    finally { setBusy(false); }
  }

  const factorId = enrollment?.id ?? (selectedFactor || verified[0]?.id);
  return (
    <div className="space-y-3">
      {!challenge && verified.length > 0 && <p>Autenticação por aplicativo ativa.</p>}
      {!challenge && !enrollment && (
        <Button size="sm" disabled={busy} onClick={() => perform(async () => {
          const { data, error } = await supabase.auth.mfa.enroll({ factorType: "totp" });
          if (error) throw error;
          setEnrollment({ id: data.id, ...data.totp });
        })}>Adicionar autenticador</Button>
      )}
      {enrollment && (
        <div className="space-y-2">
          <p>Escaneie o código com seu aplicativo autenticador.</p>
          <img src={enrollment.qr_code} alt="Código QR do aplicativo autenticador" width={160} height={160} />
          <p className="break-all text-sm">Chave manual: <code>{enrollment.secret}</code></p>
        </div>
      )}
      {challenge && verified.length > 1 && (
        <label className="block">
          Aplicativo autenticador
          <select className="ml-2 rounded border bg-background p-2"
            value={factorId} onChange={(event) => setSelectedFactor(event.target.value)}>
            {verified.map((factor, index) => (
              <option key={factor.id} value={factor.id}>{factor.friendly_name || `Autenticador ${index + 1}`}</option>
            ))}
          </select>
        </label>
      )}
      {!challenge && verified.map((factor, index) => (
        <div key={factor.id} className="flex items-center justify-between gap-2">
          <span>{factor.friendly_name || `Autenticador ${index + 1}`}</span>
          <Button type="button" size="sm" variant="outline" disabled={busy} onClick={() => {
            if (!window.confirm("Remover este autenticador?")) return;
            void perform(async () => {
              const { error } = await supabase.auth.mfa.unenroll({ factorId: factor.id });
              if (error) throw error;
              await refresh();
            });
          }}>Remover</Button>
        </div>
      ))}
      {(challenge || enrollment) && (
        <form className="space-y-2" onSubmit={(event) => {
          event.preventDefault();
          if (!factorId) return;
          void perform(async () => {
            const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId, code });
            if (error) throw error;
            setCode("");
            setEnrollment(undefined);
            if (challenge) onVerified?.();
            else { await refresh(); toast.success("Autenticador ativado."); }
          });
        }}>
          <label htmlFor="totp-code">Código do aplicativo</label>
          <Input id="totp-code" inputMode="numeric" autoComplete="one-time-code"
            value={code} maxLength={6} onChange={(event) => setCode(event.target.value.replace(/\D/g, ""))} />
          <Button disabled={busy || !factorId || code.length !== 6}>Verificar</Button>
        </form>
      )}
    </div>
  );
}
