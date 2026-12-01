import { useState, type ReactElement } from "react";
import { useForm } from "react-hook-form";
import { zodResolver } from "@hookform/resolvers/zod";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { z } from "zod";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { Dialog, DialogContent, DialogFooter, DialogHeader, DialogTitle, DialogTrigger } from "@/components/ui/dialog";
import { AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription, AlertDialogFooter, AlertDialogHeader, AlertDialogTitle } from "@/components/ui/alert-dialog";

const clientSchema = z.object({
  name: z.string().trim().min(2, "Nome muito curto").max(120),
  phone: z.string().trim().max(40).optional().or(z.literal("")),
  phone2: z.string().trim().max(40).optional().or(z.literal("")),
  email: z.string().trim().email("E-mail inválido").max(255).optional().or(z.literal("")),
  birthday: z.string().optional().or(z.literal("")),
  instagram: z.string().trim().max(60).optional().or(z.literal("")),
  profession: z.string().trim().max(80).optional().or(z.literal("")),
  notes: z.string().max(1000).optional().or(z.literal("")),
});

export { clientSchema };

export function NewClientDialog({ companyId, open, onOpenChange: setOpen, onUseExisting, children }: {
  companyId?: string;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onUseExisting?: (id: string) => void;
  children: ReactElement;
}) {
  const queryClient = useQueryClient();
  type DupMatch = {
    id: string;
    name: string;
    phone: string | null;
    confidence: number;
    reason: string;
  };
  const [duplicate, setDuplicate] = useState<{
    match: DupMatch;
    values: z.infer<typeof clientSchema>;
  } | null>(null);

  const form = useForm<z.infer<typeof clientSchema>>({
    resolver: zodResolver(clientSchema),
    defaultValues: {
      name: "",
      phone: "",
      phone2: "",
      email: "",
      birthday: "",
      instagram: "",
      profession: "",
      notes: "",
    },
  });

  async function onCreate(values: z.infer<typeof clientSchema>) {
    if (!companyId) return;
    // Anti-duplicação: telefone exato OU nome similar (>=70%)
    if (values.phone || values.name) {
      const { data: dup } = await supabase.rpc("find_duplicate_client", {
        _company_id: companyId,
        _name: values.name,
        _phone: values.phone || "",
        _threshold: 0.7,
      });
      const match =
        Array.isArray(dup) && dup.length
          ? (dup[0] as {
              id: string;
              name: string;
              phone: string | null;
              confidence: number;
              reason: string;
            })
          : null;
      if (match) {
        setDuplicate({ match: { ...match, phone: match.phone ?? null }, values });
        return;
      }
    }
    await persistClient(values);
  }

  async function persistClient(values: z.infer<typeof clientSchema>) {
    if (!companyId) return;
    const { error } = await supabase.from("clients").insert({
      company_id: companyId,
      name: values.name,
      phone: values.phone || null,
      phone2: values.phone2 || null,
      email: values.email || null,
      birthday: values.birthday || null,
      instagram: values.instagram || null,
      profession: values.profession || null,
      notes: values.notes || null,
    });
    if (error) {
      if (error.code === "23505") toast.error("Já existe uma cliente com esse telefone.");
      else toast.error(error.message);
      return;
    }
    toast.success("Cliente cadastrada!");
    form.reset();
    setOpen(false);
    setDuplicate(null);
    queryClient.invalidateQueries({ queryKey: ["clients", companyId] });
    queryClient.invalidateQueries({ queryKey: ["clients-options", companyId] });
  }

  return (
    <>
      <Dialog open={open} onOpenChange={setOpen}>
        <DialogTrigger asChild>{children}</DialogTrigger>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Nova cliente</DialogTitle>
          </DialogHeader>
          <form onSubmit={form.handleSubmit(onCreate)} className="space-y-4">
            <div className="space-y-2">
              <Label htmlFor="name">Nome *</Label>
              <Input id="name" {...form.register("name")} autoFocus />
              {form.formState.errors.name && (
                <p className="text-xs text-destructive">{form.formState.errors.name.message}</p>
              )}
            </div>
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-2">
                <Label htmlFor="phone">WhatsApp *</Label>
                <Input id="phone" placeholder="(11) 99999-9999" {...form.register("phone")} />
              </div>
              <div className="space-y-2">
                <Label htmlFor="phone2">Telefone 2</Label>
                <Input id="phone2" placeholder="(11) 99999-9999" {...form.register("phone2")} />
              </div>
            </div>
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-2">
                <Label htmlFor="birthday">Aniversário</Label>
                <Input id="birthday" type="date" {...form.register("birthday")} />
              </div>
              <div className="space-y-2">
                <Label htmlFor="instagram">Instagram</Label>
                <Input id="instagram" placeholder="@usuario" {...form.register("instagram")} />
              </div>
            </div>
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-2">
                <Label htmlFor="profession">Profissão</Label>
                <Input id="profession" {...form.register("profession")} />
              </div>
              <div className="space-y-2">
                <Label htmlFor="email">E-mail</Label>
                <Input id="email" type="email" {...form.register("email")} />
              </div>
            </div>
            <div className="space-y-2">
              <Label htmlFor="notes">Observações</Label>
              <Textarea id="notes" rows={3} {...form.register("notes")} />
            </div>
            <DialogFooter>
              <Button type="submit" disabled={form.formState.isSubmitting}>
                Salvar
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>
      <AlertDialog
        open={!!duplicate}
        onOpenChange={(o) => {
          if (!o) setDuplicate(null);
        }}
      >
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Cliente já existe?</AlertDialogTitle>
            <AlertDialogDescription asChild>
              <div className="space-y-2">
                <p>
                  Encontramos um cadastro parecido por{" "}
                  <strong>{duplicate?.match.reason === "phone" ? "telefone" : "nome"}</strong>
                  {duplicate ? ` (${duplicate.match.confidence}% de confiança)` : ""}:
                </p>
                <div className="rounded-md border bg-muted/40 p-3 text-sm">
                  <div className="font-medium text-foreground">{duplicate?.match.name}</div>
                  {duplicate?.match.phone && (
                    <div className="text-muted-foreground">{duplicate.match.phone}</div>
                  )}
                </div>
                <p className="text-xs text-muted-foreground">
                  Use o cadastro existente para evitar histórico duplicado.
                </p>
              </div>
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter className="gap-2">
            <AlertDialogCancel onClick={() => setDuplicate(null)}>Cancelar</AlertDialogCancel>
            <Button
              variant="secondary"
              onClick={() => duplicate && persistClient(duplicate.values)}
            >
              Criar mesmo assim
            </Button>
            <AlertDialogAction
              onClick={() => {
                if (!duplicate) return;
                const id = duplicate.match.id;
                setDuplicate(null);
                setOpen(false);
                onUseExisting?.(id);
              }}
            >
              Usar cadastro existente
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>

    </>
  );
}
