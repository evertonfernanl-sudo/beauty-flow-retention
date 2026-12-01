import { collectPages } from "@/lib/paginate";
import { createFileRoute, Link } from "@tanstack/react-router";
import { useMemo, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useCurrentProfile } from "@/lib/hooks/use-current-profile";
import { Card } from "@/components/ui/card";
import { Skeleton } from "@/components/ui/skeleton";
import { Tabs, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  AlertCircle,
  ArrowDownRight,
  ArrowUpRight,
  Calendar,
  DollarSign,
  RefreshCw,
  Receipt,
  TrendingDown,
  TrendingUp,
  Users,
} from "lucide-react";
import { formatBRL } from "@/lib/format";
import {
  Area,
  AreaChart,
  Bar,
  BarChart,
  CartesianGrid,
  Cell,
  Pie,
  PieChart,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from "recharts";

export const Route = createFileRoute("/_authenticated/app/")({
  head: () => ({ meta: [{ title: "Visão Geral · BeautyFlow" }] }),
  component: VisaoGeral,
});

type Period = "today" | "week" | "month" | "year";
const PERIOD_LABEL: Record<Period, string> = {
  today: "Hoje",
  week: "Últimos 7 dias",
  month: "Este mês",
  year: "Este ano",
};
const PIE = [
  "var(--color-primary)",
  "color-mix(in oklab, var(--color-primary) 70%, var(--color-accent))",
  "color-mix(in oklab, var(--color-primary) 45%, var(--color-secondary))",
  "color-mix(in oklab, var(--color-primary) 30%, var(--color-muted))",
  "var(--color-muted-foreground)",
];

function greeting() {
  const h = new Date().getHours();
  if (h < 12) return "Bom dia";
  if (h < 18) return "Boa tarde";
  return "Boa noite";
}

function VisaoGeral() {
  const { data: profile } = useCurrentProfile();
  const companyId = profile?.company?.id;
  const firstName = profile?.profile?.name?.split(" ")[0];
  
  const [retiradaDialogOpen, setRetiradaDialogOpen] = useState(false);

  const [period, setPeriodState] = useState<string>(() => {
    const currentYM = new Date().toISOString().slice(0, 7);
    if (typeof window !== "undefined") {
      const stored = localStorage.getItem("beautyflow-selected-period");
      if (stored === "month") return currentYM;
      return stored || currentYM;
    }
    return currentYM;
  });

  const setPeriod = (v: string) => {
    setPeriodState(v);
    if (typeof window !== "undefined") {
      localStorage.setItem("beautyflow-selected-period", v);
    }
  };

  // Query distinct months with transactions
  const monthsWithTransactions = useQuery({
    enabled: !!companyId,
    queryKey: ["months-with-transactions", companyId],
    queryFn: async () => {
      const { data, error } = await supabase.rpc("company_history_months", { p_company: companyId! });
      if (error) throw error;
      const uniqueMonths = new Set([new Date().toISOString().slice(0, 7), ...(data?.financial ?? [])]);

      const sortedMonths = Array.from(uniqueMonths).sort((a, b) => b.localeCompare(a));

      return sortedMonths.map((ym) => {
        const [year, month] = ym.split("-").map(Number);
        const date = new Date(year, month - 1, 1);
        const label = date.toLocaleDateString("pt-BR", { month: "long", year: "numeric" });
        return {
          value: ym,
          label: label.charAt(0).toUpperCase() + label.slice(1),
        };
      });
    },
  });

  const range = useMemo(() => {
    const end = new Date();
    if (period.includes("-")) {
      // Specific month, e.g. "2026-03"
      const [year, month] = period.split("-").map(Number);
      const start = new Date(year, month - 1, 1, 0, 0, 0, 0);
      const endMonth = new Date(year, month, 0, 23, 59, 59, 999);
      const prevStart = new Date(year, month - 2, 1, 0, 0, 0, 0);
      const prevEnd = new Date(year, month - 1, 0, 23, 59, 59, 999);
      return { start, end: endMonth, prevStart, prevEnd };
    } else {
      const start = new Date();
      start.setHours(0, 0, 0, 0);
      
      if (period === "today") {
        const prevStart = new Date(start);
        prevStart.setDate(prevStart.getDate() - 1);
        const prevEnd = new Date(end);
        prevEnd.setDate(prevEnd.getDate() - 1);
        return { start, end, prevStart, prevEnd };
      } else if (period === "week") {
        start.setDate(start.getDate() - 6);
        const prevStart = new Date(start);
        prevStart.setDate(prevStart.getDate() - 7);
        const prevEnd = new Date(start);
        prevEnd.setMilliseconds(prevEnd.getMilliseconds() - 1);
        return { start, end, prevStart, prevEnd };
      } else if (period === "year") {
        start.setMonth(0, 1);
        const prevStart = new Date(start);
        prevStart.setFullYear(prevStart.getFullYear() - 1);
        const prevEnd = new Date(start);
        prevEnd.setMilliseconds(prevEnd.getMilliseconds() - 1);
        return { start, end, prevStart, prevEnd };
      } else {
        // "month" (default fallback)
        start.setDate(1);
        const prevStart = new Date(start);
        prevStart.setMonth(prevStart.getMonth() - 1);
        const prevEnd = new Date(start);
        prevEnd.setMilliseconds(prevEnd.getMilliseconds() - 1);
        return { start, end, prevStart, prevEnd };
      }
    }
  }, [period]);

  const periodText = useMemo(() => {
    if (period.includes("-")) {
      const [year, month] = period.split("-").map(Number);
      const date = new Date(year, month - 1, 1);
      const label = date.toLocaleDateString("pt-BR", { month: "long", year: "numeric" });
      return label.charAt(0).toUpperCase() + label.slice(1);
    }
    return PERIOD_LABEL[period as Period] || period;
  }, [period]);

  const stats = useQuery({
    enabled: !!companyId,
    queryKey: ["visao-geral", companyId, period],
    queryFn: async () => {
      const now = new Date();
      const start6mo = new Date(now.getFullYear(), now.getMonth() - 5, 1);

      const [tx, appointmentRows, clientsAll, returnsLate, services] = await Promise.all([
        supabase.rpc("financial_daily_totals", { p_company: companyId! }),
        collectPages((from, to) => supabase.from("appointments")
          .select("id, price, status, start_datetime, service_id")
          .eq("company_id", companyId!)
          .gte("start_datetime", range.prevStart.toISOString())
          .lte("start_datetime", range.end.toISOString())
          .order("id").range(from, to)),
        supabase.from("clients").select("id", { count: "exact", head: true })
          .eq("company_id", companyId!).eq("status", "ACTIVE"),
        supabase
          .from("recovery_opportunities")
          .select("id", { count: "exact", head: true })
          .eq("company_id", companyId!)
          .in("status", ["OPEN", "IN_CONTACT"]),
        supabase
          .from("service_metrics")
          .select("name, total_completed, total_revenue")
          .eq("company_id", companyId!)
          .order("total_revenue", { ascending: false })
          .limit(5),
      ]);

      if (tx.error) throw tx.error;
      if (clientsAll.error) throw clientsAll.error;
      const txList = tx.data ?? [];
      const startKey = range.start.toISOString().slice(0, 10);
      const endKey = range.end.toISOString().slice(0, 10);
      const prevStartKey = range.prevStart.toISOString().slice(0, 10);
      const prevEndKey = range.prevEnd.toISOString().slice(0, 10);

      // Financial — period vs prev
      let revenue = 0,
        expense = 0,
        expenseCompany = 0,
        expensePersonalPeriod = 0,
        revenuePrev = 0,
        expensePrev = 0,
        expenseCompanyPrev = 0,
        expensePersonalPeriodPrev = 0;

      for (const r of txList) {
        const d = r.transaction_date;
        if (!d) continue;
        const amt = Number(r.amount);
        if (d >= startKey && d <= endKey) {
          if (r.type === "INCOME") revenue += amt;
          else {
            expense += amt;
            if (r.is_personal) {
              expensePersonalPeriod += amt;
            } else {
              expenseCompany += amt;
            }
          }
        } else if (d >= prevStartKey && d <= prevEndKey) {
          if (r.type === "INCOME") revenuePrev += amt;
          else {
            expensePrev += amt;
            if (r.is_personal) {
              expensePersonalPeriodPrev += amt;
            } else {
              expenseCompanyPrev += amt;
            }
          }
        }
      }
      const profit = revenue - expense;
      const profitPrev = revenuePrev - expensePrev;

      // --- CÁLCULO CUMULATIVO PARA SALÁRIO E RETIRADAS ---
      let startYM = new Date().toISOString().slice(0, 7);
      for (const t of txList) {
        if (t.transaction_date && t.transaction_date.slice(0, 7) < startYM) {
          startYM = t.transaction_date.slice(0, 7);
        }
      }

      const selectedYM = period.includes("-") ? period : new Date().toISOString().slice(0, 7);
      const [selYear, selMonth] = selectedYM.split("-").map(Number);
      const dateLimit = new Date(selYear, selMonth - 4, 1);
      const limitYM = dateLimit.toISOString().slice(0, 7);
      if (limitYM < startYM) {
        startYM = limitYM;
      }

      const ymList: string[] = [];
      let currentYear = Number(startYM.split("-")[0]);
      let currentMonth = Number(startYM.split("-")[1]);

      while (currentYear < selYear || (currentYear === selYear && currentMonth <= selMonth)) {
        ymList.push(`${currentYear}-${String(currentMonth).padStart(2, "0")}`);
        currentMonth++;
        if (currentMonth > 12) {
          currentMonth = 1;
          currentYear++;
        }
      }

      interface MonthlyStats {
        revenueRealized: number;
        expenseRealized: number;
        expensePersonal: number;
        expensePending: number;
        lucroEmpresa: number;
      }

      const monthlyData: Record<string, MonthlyStats> = {};
      for (const ym of ymList) {
        monthlyData[ym] = {
          revenueRealized: 0,
          expenseRealized: 0,
          expensePersonal: 0,
          expensePending: 0,
          lucroEmpresa: 0
        };
      }

      for (const t of txList) {
        if (!t.transaction_date) continue;
        const ym = t.transaction_date.slice(0, 7);
        if (!monthlyData[ym]) continue;

        const amt = Number(t.amount);
        if (t.type === "INCOME") {
          if (t.status === "PAID") {
            monthlyData[ym].revenueRealized += amt;
          }
        } else if (t.type === "EXPENSE") {
          if (t.is_personal) {
            if (t.status === "PAID") {
              monthlyData[ym].expensePersonal += amt;
            }
          } else {
            if (t.status === "PAID") {
              monthlyData[ym].expenseRealized += amt;
            } else {
              monthlyData[ym].expensePending += amt;
            }
          }
        }
      }

      for (const ym of ymList) {
        monthlyData[ym].lucroEmpresa = monthlyData[ym].revenueRealized - monthlyData[ym].expenseRealized;
      }

      interface FinancialFlow {
        salarioCalculado: number;
        lucroEmpresa: number;
        retiradasEfetuadas: number;
        salarioNaoRecebido: number;
        retiradaLucroNaoRealizada: number;
        retiradaPermitida: number;
      }

      const flowData: Record<string, FinancialFlow> = {};
      let prevSalarioNaoRecebido = 0;
      let prevRetiradaLucroNaoRealizada = 0;
      let prevLucro = 0;

      for (let idx = 0; idx < ymList.length; idx++) {
        const ym = ymList[idx];
        const mData = monthlyData[ym];

        let sumPersonal = mData.expensePersonal;
        let countPersonal = 1;
        if (idx >= 1) {
          sumPersonal += monthlyData[ymList[idx - 1]].expensePersonal;
          countPersonal++;
        }
        if (idx >= 2) {
          sumPersonal += monthlyData[ymList[idx - 2]].expensePersonal;
          countPersonal++;
        }
        const salarioCalculado = sumPersonal / countPersonal;

        const lucro30Prev = 0.30 * prevLucro;
        const retiradaPermitida = prevSalarioNaoRecebido + lucro30Prev + prevRetiradaLucroNaoRealizada;

        const retiradasEfetuadas = mData.expensePersonal;
        const direitoTotal = retiradaPermitida + salarioCalculado;

        let salarioNaoRecebido = 0;
        let retiradaLucroNaoRealizada = 0;

        if (retiradasEfetuadas < salarioCalculado) {
          salarioNaoRecebido = salarioCalculado - retiradasEfetuadas;
          retiradaLucroNaoRealizada = retiradaPermitida;
        } else {
          salarioNaoRecebido = 0;
          retiradaLucroNaoRealizada = Math.max(0, direitoTotal - retiradasEfetuadas);
        }

        flowData[ym] = {
          salarioCalculado,
          lucroEmpresa: mData.lucroEmpresa,
          retiradasEfetuadas,
          salarioNaoRecebido,
          retiradaLucroNaoRealizada,
          retiradaPermitida
        };

        prevSalarioNaoRecebido = salarioNaoRecebido;
        prevRetiradaLucroNaoRealizada = retiradaLucroNaoRealizada;
        prevLucro = mData.lucroEmpresa;
      }

      const currentFlow = flowData[selectedYM] || {
        salarioCalculado: 0,
        lucroEmpresa: 0,
        retiradasEfetuadas: 0,
        salarioNaoRecebido: 0,
        retiradaLucroNaoRealizada: 0,
        retiradaPermitida: 0
      };

      const selIdx = ymList.indexOf(selectedYM);
      const prevYM = selIdx > 0 ? ymList[selIdx - 1] : null;
      const prevFlow = prevYM ? flowData[prevYM] : null;

      const prevSalarioNaoRecebidoVal = prevFlow ? prevFlow.salarioNaoRecebido : 0;
      const prevLucro30Val = prevFlow ? 0.30 * prevFlow.lucroEmpresa : 0;
      const prevLucroTotalVal = prevFlow ? prevFlow.lucroEmpresa : 0;
      const prevRetiradaLucroNaoRealizadaVal = prevFlow ? prevFlow.retiradaLucroNaoRealizada : 0;
      const prevSalarioCalculadoVal = prevFlow ? prevFlow.salarioCalculado : 0;
      const prevRetiradasEfetuadasVal = prevFlow ? prevFlow.retiradasEfetuadas : 0;

      // Appointments — period vs prev
      const apptsAll = appointmentRows;
      const inPeriod = apptsAll.filter((a) => {
        const d = new Date(a.start_datetime);
        return d >= range.start && d <= range.end;
      });
      const inPrev = apptsAll.filter((a) => {
        const d = new Date(a.start_datetime);
        return d >= range.prevStart && d <= range.prevEnd;
      });
      const completed = inPeriod.filter((a) => a.status === "COMPLETED");
      const completedPrev = inPrev.filter((a) => a.status === "COMPLETED");
      const ticket = completed.length
        ? completed.reduce((s, a) => s + Number(a.price ?? 0), 0) / completed.length
        : 0;
      const ticketPrev = completedPrev.length
        ? completedPrev.reduce((s, a) => s + Number(a.price ?? 0), 0) / completedPrev.length
        : 0;

      // Receita e Despesa Estimada (Card Estimativas)
      const apptsScheduled = inPeriod.filter((a) => a.status === "SCHEDULED" || a.status === "CONFIRMED");
      const revenueAgendada = apptsScheduled.reduce((s, a) => s + Number(a.price ?? 0), 0);
      const receitaEstimada = revenue + revenueAgendada;

      const despesasPendentes = monthlyData[selectedYM]?.expensePending || 0;
      const despesaEstimada = expenseCompany + despesasPendentes;

      // Active clients
      const activeClients = clientsAll.count ?? 0;

      // 6-month revenue series
      const months: { label: string; receita: number }[] = [];
      for (let i = 5; i >= 0; i--) {
        const d = new Date(now.getFullYear(), now.getMonth() - i, 1);
        months.push({
          label: d.toLocaleDateString("pt-BR", { month: "short" }).replace(".", ""),
          receita: 0,
        });
      }
      for (const r of txList) {
        if (r.type !== "INCOME") continue;
        if (!r.transaction_date) continue;
        const d = new Date(r.transaction_date + "T00:00:00");
        const diff = (now.getFullYear() - d.getFullYear()) * 12 + (now.getMonth() - d.getMonth());
        const idx = 5 - diff;
        if (idx >= 0 && idx <= 5) months[idx].receita += Number(r.amount);
      }

      // Appointments per day
      const days: { label: string; count: number }[] = [];
      const dayMap = new Map<string, number>();
      let totalDays = 30;
      let startDay = new Date(range.start);

      if (period.includes("-")) {
        const [year, month] = period.split("-").map(Number);
        totalDays = new Date(year, month, 0).getDate();
      } else if (period === "today") {
        totalDays = 1;
        startDay = new Date(range.start);
      } else if (period === "week") {
        totalDays = 7;
        startDay = new Date(range.start);
      } else if (period === "year") {
        totalDays = 60;
        startDay = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 59);
      } else {
        const daysInMonth = new Date(now.getFullYear(), now.getMonth() + 1, 0).getDate();
        totalDays = daysInMonth;
        startDay = new Date(range.start);
      }

      for (let i = 0; i < totalDays; i++) {
        const d = new Date(startDay);
        d.setDate(startDay.getDate() + i);
        const key = d.toISOString().slice(0, 10);
        dayMap.set(key, 0);
        days.push({
          label:
            totalDays > 30
              ? d.toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit" })
              : d.getDate().toString().padStart(2, "0"),
          count: 0,
        });
      }

      for (const a of inPeriod) {
        const key = a.start_datetime.slice(0, 10);
        if (dayMap.has(key)) dayMap.set(key, (dayMap.get(key) ?? 0) + 1);
      }
      let i = 0;
      for (const v of dayMap.values()) {
        days[i].count = v;
        i++;
      }

      // Top services
      const topServices = (services.data ?? [])
        .filter((s) => Number(s.total_revenue ?? 0) > 0)
        .map((s) => ({ name: s.name ?? "—", value: Number(s.total_revenue ?? 0) }));

      return {
        revenue,
        expense,
        profit,
        revenuePrev,
        expensePrev,
        profitPrev,
        appointments: inPeriod.length,
        appointmentsPrev: inPrev.length,
        ticket,
        ticketPrev,
        activeClients,
        lateReturns: returnsLate.count ?? 0,
        months,
        days,
        topServices,

        // Novos indicadores
        receitaEstimada,
        despesaEstimada,
        expensePersonalPeriod,
        salarioCalculado: currentFlow.salarioCalculado,
        retiradaPermitida: currentFlow.retiradaPermitida,

        // Memória de cálculo
        prevSalarioNaoRecebidoVal,
        prevLucro30Val,
        prevLucroTotalVal,
        prevRetiradaLucroNaoRealizadaVal,
        prevSalarioCalculadoVal,
        prevRetiradasEfetuadasVal,
        prevYMName: prevYM ? new Date(Number(prevYM.split("-")[0]), Number(prevYM.split("-")[1]) - 1, 1).toLocaleDateString("pt-BR", { month: "long", year: "numeric" }) : "mês anterior"
      };
    },
  });

  const data = stats.data;
  const loading = stats.isLoading;

  return (
    <div className="space-y-6 lg:space-y-8 pb-12">
      <section className="space-y-6 lg:space-y-8" aria-labelledby="dashboard-heading">
        <header className="app-section-header bg-background py-2 flex flex-wrap items-end justify-between gap-3">
          <div>
            <h1 id="dashboard-heading" className="text-2xl lg:text-3xl font-semibold tracking-tight">
              {greeting()}, {firstName ?? "tudo bem"}
              <span className="text-primary"> 👋</span>
            </h1>
            <p className="text-sm text-muted-foreground mt-1">
              Sua operação em um relance — {periodText ? periodText.toLowerCase() : ""}.
            </p>
          </div>
          <Tabs
            value={["today", "week", "year"].includes(period) ? period : ""}
            onValueChange={(v) => {
              setPeriod(v);
            }}
            className="w-auto"
          >
            <TabsList>
              <TabsTrigger value="today">Hoje</TabsTrigger>
              <TabsTrigger value="week">Semana</TabsTrigger>
              <Select
                value={period.includes("-") ? period : ""}
                onValueChange={(v) => setPeriod(v)}
              >
                <SelectTrigger
                  className={`h-7 border-0 bg-transparent shadow-none px-3 py-1 text-sm font-medium ring-offset-background transition-all focus:ring-0 focus:ring-offset-0 focus-visible:ring-0 focus-visible:ring-offset-0 ${
                    period.includes("-")
                      ? "bg-background text-foreground shadow-sm font-semibold"
                      : "text-muted-foreground hover:text-foreground"
                  }`}
                >
                  <SelectValue placeholder="Mês" />
                </SelectTrigger>
                <SelectContent>
                  {monthsWithTransactions.data?.map((m) => (
                    <SelectItem key={m.value} value={m.value}>
                      {m.label}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
              <TabsTrigger value="year">Ano</TabsTrigger>
            </TabsList>
          </Tabs>
        </header>

        {/* KPI grid */}
        <section className="grid gap-3 sm:gap-4 grid-cols-2 md:grid-cols-3 lg:grid-cols-4 xl:grid-cols-7">
          <Kpi
            icon={DollarSign}
            label="Receita"
            value={loading ? null : formatBRL(data?.revenue ?? 0)}
            delta={pct(data?.revenue, data?.revenuePrev)}
            accent
            to="/app/agenda"
          />
          <Kpi
            icon={TrendingDown}
            label="Despesa"
            value={loading ? null : formatBRL(data?.expense ?? 0)}
            delta={pct(data?.expense, data?.expensePrev)}
            tone="warn"
            invertDelta
            to="/app/agenda"
          />
          <Kpi
            icon={TrendingUp}
            label="Lucro"
            value={loading ? null : formatBRL(data?.profit ?? 0)}
            delta={pct(data?.profit, data?.profitPrev)}
            tone={data && data.profit >= 0 ? "default" : "warn"}
            to="/app/agenda"
          />
          <Kpi
            icon={Calendar}
            label="Atendimentos"
            value={loading ? null : String(data?.appointments ?? 0)}
            delta={pct(data?.appointments, data?.appointmentsPrev)}
            to="/app/agenda"
          />
          <Kpi
            icon={Receipt}
            label="Ticket médio"
            value={loading ? null : formatBRL(data?.ticket ?? 0)}
            delta={pct(data?.ticket, data?.ticketPrev)}
            to="/app/agenda"
          />
          <Kpi
            icon={Users}
            label="Clientes ativos"
            value={loading ? null : String(data?.activeClients ?? 0)}
            to="/app/clients"
            search={{ filter: "ACTIVE" }}
          />
          <Kpi
            icon={AlertCircle}
            label="Clientes p/ retorno"
            value={loading ? null : String(data?.lateReturns ?? 0)}
            tone={data && data.lateReturns > 0 ? "warn" : "default"}
            to="/app/clients"
            search={{ tab: "cadastro", filter: "RETURN" }}
          />
        </section>

        {/* Métricas de Planejamento Financeiro */}
        <section className="grid gap-4 md:grid-cols-3">
          {/* Card Estimativas */}
          <Card className="p-5 shadow-soft border border-primary/10 bg-gradient-to-br from-card to-accent/10">
            <div className="flex items-center justify-between mb-4">
              <h3 className="text-xs font-semibold uppercase tracking-wider text-muted-foreground">
                Estimativas ({periodText})
              </h3>
              <div className="bg-primary/10 text-primary p-1.5 rounded-lg">
                <TrendingUp className="h-4 w-4" />
              </div>
            </div>
            <div className="space-y-4">
              <div className="flex items-center justify-between">
                <div className="flex items-center gap-2">
                  <div className="bg-success/15 text-success p-1 rounded-full">
                    <ArrowUpRight className="h-4 w-4" />
                  </div>
                  <span className="text-xs text-muted-foreground font-medium">Receita Estimada:</span>
                </div>
                <span className="text-sm font-bold tabular-nums text-success">
                  {loading ? <Skeleton className="h-4 w-16 inline-block" /> : formatBRL(data?.receitaEstimada ?? 0)}
                </span>
              </div>
              <div className="flex items-center justify-between">
                <div className="flex items-center gap-2">
                  <div className="bg-warning/15 text-warning p-1 rounded-full">
                    <ArrowDownRight className="h-4 w-4" />
                  </div>
                  <span className="text-xs text-muted-foreground font-medium">Despesa Estimada:</span>
                </div>
                <span className="text-sm font-bold tabular-nums text-warning">
                  {loading ? <Skeleton className="h-4 w-16 inline-block" /> : formatBRL(data?.despesaEstimada ?? 0)}
                </span>
              </div>
            </div>
          </Card>

          {/* Card Seu Salário */}
          <Card className="p-5 shadow-soft border border-primary/10 bg-gradient-to-br from-card to-accent/10">
            <div className="flex items-center justify-between mb-4">
              <h3 className="text-xs font-semibold uppercase tracking-wider text-muted-foreground">
                Seu Salário
              </h3>
              <div className="bg-primary/10 text-primary p-1.5 rounded-lg">
                <DollarSign className="h-4 w-4" />
              </div>
            </div>
            <div className="space-y-3">
              <div>
                <span className="text-[10px] text-muted-foreground font-medium uppercase tracking-wider">Média Calculada</span>
                <p className="text-2xl font-extrabold tracking-tight tabular-nums mt-0.5">
                  {loading ? <Skeleton className="h-8 w-32" /> : formatBRL(data?.salarioCalculado ?? 0)}
                </p>
              </div>

              <div className="border-t pt-2 flex items-center justify-between">
                <span className="text-xs text-muted-foreground font-medium">Suas despesas no período:</span>
                <span className="text-xs font-bold tabular-nums text-foreground">
                  {loading ? <Skeleton className="h-4 w-16 inline-block" /> : formatBRL(data?.expensePersonalPeriod ?? 0)}
                </span>
              </div>

              <p className="text-[11px] text-muted-foreground leading-relaxed pt-1">
                Média das despesas pessoais dos últimos 3 meses ({periodText} e 2 anteriores).
              </p>
            </div>
          </Card>

          {/* Card Retirada */}
          <Card
            className="p-5 shadow-soft border border-primary/15 bg-gradient-to-br from-card to-primary/5 cursor-pointer hover:border-primary/40 transition-all duration-200"
            onClick={() => setRetiradaDialogOpen(true)}
          >
            <div className="flex items-center justify-between mb-4">
              <h3 className="text-xs font-semibold uppercase tracking-wider text-primary">
                Retirada Disponível ({periodText})
              </h3>
              <div className="bg-primary/15 text-primary p-1.5 rounded-lg">
                <ArrowUpRight className="h-4 w-4" />
              </div>
            </div>
            <div>
              <p className="text-2xl font-extrabold tracking-tight text-primary tabular-nums">
                {loading ? <Skeleton className="h-8 w-32" /> : formatBRL(data?.retiradaPermitida ?? 0)}
              </p>
              <p className="text-[11px] text-muted-foreground mt-2 leading-relaxed">
                Composto por sobras do salário e lucro anterior. **Clique para ver o detalhamento.**
              </p>
            </div>
          </Card>
        </section>
      </section>

{/* Charts */}
      <section className="grid gap-4 lg:gap-6 lg:grid-cols-3">
        {/* Receita */}
        <Card className="p-5 shadow-soft lg:col-span-2">
          <div className="app-section-header bg-card -mt-5 pt-5 pb-4 flex items-center justify-between">
            <div>
              <h2 className="font-semibold text-[15px]">Receita · últimos 6 meses</h2>
              <p className="text-xs text-muted-foreground mt-0.5">
                Entradas registradas no financeiro
              </p>
            </div>
            <div className="inline-flex items-center gap-1.5 text-[11px] text-muted-foreground">
              <RefreshCw className="h-3 w-3" /> atualizado agora
            </div>
          </div>
          <div className="h-64">
            {loading ? (
              <Skeleton className="h-full w-full" />
            ) : (
              <ResponsiveContainer width="100%" height="100%">
                <AreaChart
                  data={data?.months ?? []}
                  margin={{ top: 8, right: 8, left: -16, bottom: 0 }}
                >
                  <defs>
                    <linearGradient id="vgIncomeFill" x1="0" y1="0" x2="0" y2="1">
                      <stop offset="0%" stopColor="var(--color-primary)" stopOpacity={0.4} />
                      <stop offset="100%" stopColor="var(--color-primary)" stopOpacity={0} />
                    </linearGradient>
                  </defs>
                  <CartesianGrid
                    strokeDasharray="3 3"
                    stroke="var(--color-border)"
                    vertical={false}
                  />
                  <XAxis
                    dataKey="label"
                    stroke="var(--color-muted-foreground)"
                    fontSize={11}
                    tickLine={false}
                    axisLine={false}
                  />
                  <YAxis
                    stroke="var(--color-muted-foreground)"
                    fontSize={11}
                    tickLine={false}
                    axisLine={false}
                    tickFormatter={(v) => (v >= 1000 ? `R$${Math.round(v / 1000)}k` : `R$${v}`)}
                  />
                  <Tooltip
                    contentStyle={{
                      background: "var(--color-card)",
                      border: "1px solid var(--color-border)",
                      borderRadius: 12,
                      fontSize: 12,
                    }}
                    formatter={(v: any) => [formatBRL(Number(v)), "Receita"]}
                  />
                  <Area
                    type="monotone"
                    dataKey="receita"
                    stroke="var(--color-primary)"
                    strokeWidth={2.5}
                    fill="url(#vgIncomeFill)"
                  />
                </AreaChart>
              </ResponsiveContainer>
            )}
          </div>
        </Card>

        {/* Top serviços */}
        <Card className="p-5 shadow-soft">
          <div className="app-section-header bg-card -mt-5 pt-5 pb-4">
            <h2 className="font-semibold text-[15px]">Top serviços</h2>
            <p className="text-xs text-muted-foreground mt-0.5">Por receita histórica</p>
          </div>
          <div className="h-64">
            {loading ? (
              <Skeleton className="h-full w-full" />
            ) : (data?.topServices.length ?? 0) === 0 ? (
              <div className="h-full grid place-items-center text-xs text-muted-foreground">
                Nenhum serviço com receita registrada
              </div>
            ) : (
              <ResponsiveContainer width="100%" height="100%">
                <PieChart>
                  <Pie
                    data={data?.topServices ?? []}
                    dataKey="value"
                    nameKey="name"
                    innerRadius={48}
                    outerRadius={86}
                    paddingAngle={2}
                    stroke="var(--color-card)"
                    strokeWidth={2}
                  >
                    {(data?.topServices ?? []).map((_, idx) => (
                      <Cell key={idx} fill={PIE[idx % PIE.length]} />
                    ))}
                  </Pie>
                  <Tooltip
                    contentStyle={{
                      background: "var(--color-card)",
                      border: "1px solid var(--color-border)",
                      borderRadius: 12,
                      fontSize: 12,
                    }}
                    formatter={(v: any, n: any) => [formatBRL(Number(v)), n]}
                  />
                </PieChart>
              </ResponsiveContainer>
            )}
          </div>
          {!loading && (data?.topServices.length ?? 0) > 0 && (
            <ul className="mt-3 space-y-1.5">
              {data!.topServices.map((s, idx) => (
                <li key={s.name} className="flex items-center gap-2 text-xs">
                  <span
                    className="h-2.5 w-2.5 rounded-full shrink-0"
                    style={{ background: PIE[idx % PIE.length] }}
                  />
                  <span className="truncate flex-1">{s.name}</span>
                  <span className="text-muted-foreground tabular-nums">{formatBRL(s.value)}</span>
                </li>
              ))}
            </ul>
          )}
        </Card>

        {/* Atendimentos por dia */}
        <Card className="p-5 shadow-soft lg:col-span-3">
          <div className="app-section-header bg-card -mt-5 pt-5 pb-4">
            <h2 className="font-semibold text-[15px]">Atendimentos por dia</h2>
            <p className="text-xs text-muted-foreground mt-0.5">{periodText}</p>
          </div>
          <div className="h-56">
            {loading ? (
              <Skeleton className="h-full w-full" />
            ) : (
              <ResponsiveContainer width="100%" height="100%">
                <BarChart
                  data={data?.days ?? []}
                  margin={{ top: 8, right: 8, left: -24, bottom: 0 }}
                >
                  <CartesianGrid
                    strokeDasharray="3 3"
                    stroke="var(--color-border)"
                    vertical={false}
                  />
                  <XAxis
                    dataKey="label"
                    stroke="var(--color-muted-foreground)"
                    fontSize={10}
                    tickLine={false}
                    axisLine={false}
                    interval={(data?.days.length ?? 0) > 30 ? 6 : 3}
                  />
                  <YAxis
                    stroke="var(--color-muted-foreground)"
                    fontSize={10}
                    tickLine={false}
                    axisLine={false}
                    allowDecimals={false}
                  />
                  <Tooltip
                    contentStyle={{
                      background: "var(--color-card)",
                      border: "1px solid var(--color-border)",
                      borderRadius: 12,
                      fontSize: 12,
                    }}
                    formatter={(v: any) => [v, "Atendimentos"]}
                  />
                  <Bar dataKey="count" fill="var(--color-primary)" radius={[6, 6, 0, 0]} />
                </BarChart>
              </ResponsiveContainer>
            )}
          </div>
        </Card>
      </section>

      {/* Dialog Detalhamento da Retirada */}
      <Dialog open={retiradaDialogOpen} onOpenChange={setRetiradaDialogOpen}>
        <DialogContent className="max-w-md">
          <DialogHeader>
            <DialogTitle>Detalhamento da Retirada — {periodText}</DialogTitle>
          </DialogHeader>
          <div className="space-y-4 py-2 text-sm leading-relaxed">
            <p className="text-muted-foreground text-xs leading-relaxed">
              A retirada disponível para o mês de **{periodText}** é calculada a partir do desempenho e saldos do mês anterior (**{data?.prevYMName}**):
            </p>

            <div className="divide-y divide-border border rounded-lg bg-card overflow-hidden">
              <div className="p-3 flex justify-between items-center gap-2">
                <div>
                  <p className="font-medium text-foreground text-xs">1. Salário não recebido (mês anterior)</p>
                  <p className="text-[10px] text-muted-foreground leading-normal mt-0.5">
                    Salário devido no mês anterior (R$ {data?.prevSalarioCalculadoVal.toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}) menos as despesas pessoais pagas no mesmo mês (R$ {data?.prevRetiradasEfetuadasVal.toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}).
                  </p>
                </div>
                <span className="font-semibold text-foreground text-xs tabular-nums whitespace-nowrap shrink-0">
                  {formatBRL(data?.prevSalarioNaoRecebidoVal ?? 0)}
                </span>
              </div>

              <div className="p-3 flex justify-between items-center gap-2">
                <div>
                  <p className="font-medium text-foreground text-xs">2. 30% do lucro da empresa (mês anterior)</p>
                  <p className="text-[10px] text-muted-foreground leading-normal mt-0.5">
                    Com base no lucro operacional comercial do mês anterior (R$ {data?.prevLucroTotalVal.toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}).
                  </p>
                </div>
                <span className="font-semibold text-foreground text-xs tabular-nums whitespace-nowrap shrink-0">
                  {formatBRL(data?.prevLucro30Val ?? 0)}
                </span>
              </div>

              <div className="p-3 flex justify-between items-center gap-2">
                <div>
                  <p className="font-medium text-foreground text-xs">3. Saldos de retiradas acumuladas</p>
                  <p className="text-[10px] text-muted-foreground leading-normal mt-0.5">
                    Direito de lucro acumulado de períodos anteriores a {data?.prevYMName} e ainda não retirado.
                  </p>
                </div>
                <span className="font-semibold text-foreground text-xs tabular-nums whitespace-nowrap shrink-0">
                  {formatBRL(data?.prevRetiradaLucroNaoRealizadaVal ?? 0)}
                </span>
              </div>

              <div className="p-3 bg-primary/5 flex justify-between items-center gap-2 border-t font-bold">
                <span className="text-primary text-xs">Total Disponível para Retirada</span>
                <span className="text-primary text-sm tabular-nums whitespace-nowrap shrink-0">
                  {formatBRL(data?.retiradaPermitida ?? 0)}
                </span>
              </div>
            </div>
            
            <p className="text-[10px] text-muted-foreground italic leading-normal">
              * Nota: Valores retirados para despesas pessoais no mês atual serão deduzidos do saldo disponível que acumulará para o próximo mês.
            </p>
          </div>
          <DialogFooter>
            <Button onClick={() => setRetiradaDialogOpen(false)}>Fechar</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}

function pct(current?: number, prev?: number): number | null {
  if (current === undefined || prev === undefined) return null;
  if (prev === 0) return current > 0 ? 100 : null;
  return ((current - prev) / Math.abs(prev)) * 100;
}

function Kpi({
  icon: Icon,
  label,
  value,
  delta,
  tone = "default",
  accent,
  invertDelta = false,
  to,
  search,
}: {
  icon: any;
  label: string;
  value: string | null;
  delta?: number | null;
  tone?: "default" | "warn";
  accent?: boolean;
  invertDelta?: boolean;
  to?: string;
  search?: any;
}) {
  const positive = (delta ?? 0) >= 0;
  const isGood = invertDelta ? !positive : positive;
  const content = (
    <Card
      className={`p-4 xl:p-2.5 2xl:p-4 shadow-soft transition-all hover:shadow-md min-w-0 overflow-hidden ${
        accent ? "border-primary/30 bg-gradient-to-br from-card to-accent/30" : ""
      } ${to ? "hover:border-primary/40 cursor-pointer" : ""}`}
    >
      <div className="flex items-start justify-between mb-3 min-w-0 gap-1">
        <p className="text-[11px] xl:text-[10px] 2xl:text-[11px] font-medium uppercase tracking-wider text-muted-foreground whitespace-normal break-words flex-1 min-w-0" title={label}>
          {label}
        </p>
        <div
          className={`grid h-7 w-7 place-items-center rounded-lg shrink-0 ${
            tone === "warn" ? "bg-warning/15 text-warning" : "bg-primary/10 text-primary"
          }`}
        >
          <Icon className="h-3.5 w-3.5" />
        </div>
      </div>
      {value === null ? (
        <Skeleton className="h-7 w-24" />
      ) : (
        <p className="text-base sm:text-lg lg:text-base xl:text-sm 2xl:text-base font-semibold tracking-tight tabular-nums truncate" title={value}>
          {value}
        </p>
      )}
      {delta !== null && delta !== undefined && (
        <div
          className={`mt-2 flex items-center gap-1 text-[11px] xl:text-[10px] 2xl:text-[11px] font-medium ${
            isGood ? "text-success" : "text-destructive"
          }`}
        >
          {positive ? <ArrowUpRight className="h-3 w-3 shrink-0" /> : <ArrowDownRight className="h-3 w-3 shrink-0" />}
          <span className="tabular-nums font-semibold shrink-0">{Math.abs(Math.round(delta))}%</span>
          <span className="text-muted-foreground font-normal truncate">vs. ant</span>
        </div>
      )}
    </Card>
  );

  if (to) {
    return (
      <Link to={to} search={search} className="block no-underline">
        {content}
      </Link>
    );
  }

  return content;
}
