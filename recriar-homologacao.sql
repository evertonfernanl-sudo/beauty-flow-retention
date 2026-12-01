-- BeautyFlow: recriação aprovada exclusivamente no projeto Supabase oafpmziavabckhyrkrms.
-- Confira o identificador na URL do SQL Editor antes de executar.
-- O app publicado usa outro projeto. Esta rotina deve rodar em uma única execução.
BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
DECLARE
  r record;
  populated boolean;
BEGIN
  IF (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public') <> 467
     OR to_regclass('public.companies') IS NULL
     OR to_regclass('public.appointments') IS NULL
     OR to_regclass('public.v3_imports') IS NOT NULL
     OR to_regclass('public.providers') IS NOT NULL
     OR EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations)
     OR EXISTS (SELECT 1 FROM auth.users)
     OR EXISTS (SELECT 1 FROM storage.objects)
     OR EXISTS (SELECT 1 FROM storage.buckets) THEN
    RAISE EXCEPTION 'Esquema diferente do inventário de homologação ou dados existentes. Operação cancelada.';
  END IF;

  FOR r IN SELECT tablename FROM pg_tables
           WHERE schemaname = 'public' AND tablename <> 'plans'
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I)', r.tablename) INTO populated;
    IF populated THEN
      RAISE EXCEPTION 'A tabela % contém registros. Operação cancelada.', r.tablename;
    END IF;
  END LOOP;

  IF EXISTS (SELECT 1 FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace
             WHERE n.nspname = 'public' AND e.extname NOT IN ('pg_trgm', 'btree_gist')) THEN
    RAISE EXCEPTION 'Há extensão adicional no esquema public. Operação cancelada.';
  END IF;
END;
$$;

DROP SCHEMA public CASCADE;
CREATE SCHEMA public;
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
SET LOCAL search_path = public, extensions;


-- 20260616204639_d5d36a8c-7ce3-44d3-a0be-7adaebc93238.sql


-- =========================================================
-- BeautyFlow — Foundation + Retornos
-- =========================================================

-- Enums
CREATE TYPE public.app_role AS ENUM ('owner', 'admin', 'employee');
CREATE TYPE public.company_plan AS ENUM ('starter', 'professional', 'premium');
CREATE TYPE public.client_status AS ENUM ('ACTIVE', 'INACTIVE', 'LOST');
CREATE TYPE public.appointment_status AS ENUM ('SCHEDULED', 'CONFIRMED', 'COMPLETED', 'CANCELLED', 'NO_SHOW');
CREATE TYPE public.return_status AS ENUM ('ON_TIME', 'DUE', 'LATE', 'LOST');

-- Generic updated_at trigger
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

-- =========================================================
-- companies
-- =========================================================
CREATE TABLE public.companies (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL,
  email TEXT,
  phone TEXT,
  logo_url TEXT,
  plan public.company_plan NOT NULL DEFAULT 'starter',
  active BOOLEAN NOT NULL DEFAULT true,
  onboarding_completed BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.companies TO authenticated;
GRANT ALL ON public.companies TO service_role;
ALTER TABLE public.companies ENABLE ROW LEVEL SECURITY;

CREATE TRIGGER trg_companies_updated_at BEFORE UPDATE ON public.companies
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- =========================================================
-- profiles (one per auth user)
-- =========================================================
CREATE TABLE public.profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  company_id UUID REFERENCES public.companies(id) ON DELETE SET NULL,
  name TEXT NOT NULL,
  email TEXT NOT NULL,
  phone TEXT,
  avatar_url TEXT,
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_profiles_company ON public.profiles(company_id);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.profiles TO authenticated;
GRANT ALL ON public.profiles TO service_role;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

CREATE TRIGGER trg_profiles_updated_at BEFORE UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- =========================================================
-- user_roles (separate table to avoid privilege escalation)
-- =========================================================
CREATE TABLE public.user_roles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  role public.app_role NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (user_id, company_id, role)
);
CREATE INDEX idx_user_roles_user ON public.user_roles(user_id);
CREATE INDEX idx_user_roles_company ON public.user_roles(company_id);
GRANT SELECT ON public.user_roles TO authenticated;
GRANT ALL ON public.user_roles TO service_role;
ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;

-- =========================================================
-- Security definer helpers
-- =========================================================
CREATE OR REPLACE FUNCTION public.get_user_company(_user_id UUID)
RETURNS UUID
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT company_id FROM public.profiles WHERE id = _user_id LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.has_role(_user_id UUID, _company_id UUID, _role public.app_role)
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.user_roles
    WHERE user_id = _user_id AND company_id = _company_id AND role = _role
  );
$$;

CREATE OR REPLACE FUNCTION public.has_any_role(_user_id UUID, _company_id UUID, VARIADIC _roles public.app_role[])
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.user_roles
    WHERE user_id = _user_id AND company_id = _company_id AND role = ANY(_roles)
  );
$$;

-- =========================================================
-- clients
-- =========================================================
CREATE TABLE public.clients (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  phone TEXT,
  email TEXT,
  birthday DATE,
  notes TEXT,
  status public.client_status NOT NULL DEFAULT 'ACTIVE',
  last_visit TIMESTAMPTZ,
  next_return DATE,
  total_spent NUMERIC(12,2) NOT NULL DEFAULT 0,
  appointments_count INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_clients_company ON public.clients(company_id);
CREATE INDEX idx_clients_next_return ON public.clients(company_id, next_return);
CREATE INDEX idx_clients_status ON public.clients(company_id, status);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.clients TO authenticated;
GRANT ALL ON public.clients TO service_role;
ALTER TABLE public.clients ENABLE ROW LEVEL SECURITY;

CREATE TRIGGER trg_clients_updated_at BEFORE UPDATE ON public.clients
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- =========================================================
-- services
-- =========================================================
CREATE TABLE public.services (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT,
  duration_minutes INT NOT NULL DEFAULT 60,
  price NUMERIC(12,2) NOT NULL DEFAULT 0,
  return_days INT NOT NULL DEFAULT 30,
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_services_company ON public.services(company_id);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.services TO authenticated;
GRANT ALL ON public.services TO service_role;
ALTER TABLE public.services ENABLE ROW LEVEL SECURITY;

CREATE TRIGGER trg_services_updated_at BEFORE UPDATE ON public.services
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- =========================================================
-- appointments
-- =========================================================
CREATE TABLE public.appointments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  client_id UUID NOT NULL REFERENCES public.clients(id) ON DELETE CASCADE,
  service_id UUID NOT NULL REFERENCES public.services(id) ON DELETE RESTRICT,
  start_datetime TIMESTAMPTZ NOT NULL,
  end_datetime TIMESTAMPTZ NOT NULL,
  status public.appointment_status NOT NULL DEFAULT 'SCHEDULED',
  price NUMERIC(12,2) NOT NULL DEFAULT 0,
  notes TEXT,
  completed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_appointments_company ON public.appointments(company_id);
CREATE INDEX idx_appointments_client ON public.appointments(client_id);
CREATE INDEX idx_appointments_service ON public.appointments(service_id);
CREATE INDEX idx_appointments_start ON public.appointments(company_id, start_datetime);
CREATE INDEX idx_appointments_status ON public.appointments(company_id, status);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.appointments TO authenticated;
GRANT ALL ON public.appointments TO service_role;
ALTER TABLE public.appointments ENABLE ROW LEVEL SECURITY;

CREATE TRIGGER trg_appointments_updated_at BEFORE UPDATE ON public.appointments
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- =========================================================
-- return_opportunities (CORE module)
-- =========================================================
CREATE TABLE public.return_opportunities (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  client_id UUID NOT NULL REFERENCES public.clients(id) ON DELETE CASCADE,
  service_id UUID REFERENCES public.services(id) ON DELETE SET NULL,
  expected_return_date DATE NOT NULL,
  days_late INT NOT NULL DEFAULT 0,
  estimated_value NUMERIC(12,2) NOT NULL DEFAULT 0,
  status public.return_status NOT NULL DEFAULT 'ON_TIME',
  contacted BOOLEAN NOT NULL DEFAULT false,
  contacted_at TIMESTAMPTZ,
  converted BOOLEAN NOT NULL DEFAULT false,
  converted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_returns_company ON public.return_opportunities(company_id);
CREATE INDEX idx_returns_client ON public.return_opportunities(client_id);
CREATE INDEX idx_returns_status ON public.return_opportunities(company_id, status);
CREATE INDEX idx_returns_expected ON public.return_opportunities(company_id, expected_return_date);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.return_opportunities TO authenticated;
GRANT ALL ON public.return_opportunities TO service_role;
ALTER TABLE public.return_opportunities ENABLE ROW LEVEL SECURITY;

CREATE TRIGGER trg_returns_updated_at BEFORE UPDATE ON public.return_opportunities
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- =========================================================
-- RLS POLICIES
-- =========================================================

-- companies
CREATE POLICY "company members view own company"
  ON public.companies FOR SELECT TO authenticated
  USING (id = public.get_user_company(auth.uid()));

CREATE POLICY "owners update own company"
  ON public.companies FOR UPDATE TO authenticated
  USING (id = public.get_user_company(auth.uid()) AND public.has_role(auth.uid(), id, 'owner'))
  WITH CHECK (id = public.get_user_company(auth.uid()) AND public.has_role(auth.uid(), id, 'owner'));

CREATE POLICY "authenticated users create company"
  ON public.companies FOR INSERT TO authenticated
  WITH CHECK (true);

-- profiles
CREATE POLICY "users view profiles in own company"
  ON public.profiles FOR SELECT TO authenticated
  USING (id = auth.uid() OR company_id = public.get_user_company(auth.uid()));

CREATE POLICY "users insert own profile"
  ON public.profiles FOR INSERT TO authenticated
  WITH CHECK (id = auth.uid());

CREATE POLICY "users update own profile"
  ON public.profiles FOR UPDATE TO authenticated
  USING (id = auth.uid())
  WITH CHECK (id = auth.uid());

-- user_roles
CREATE POLICY "users view roles in own company"
  ON public.user_roles FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR company_id = public.get_user_company(auth.uid()));

-- (insert/update/delete of roles done via service_role / server functions only)

-- clients
CREATE POLICY "company members view clients"
  ON public.clients FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "company members insert clients"
  ON public.clients FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "company members update clients"
  ON public.clients FOR UPDATE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()))
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "owners and admins delete clients"
  ON public.clients FOR DELETE TO authenticated
  USING (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  );

-- services
CREATE POLICY "company members view services"
  ON public.services FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "admins manage services insert"
  ON public.services FOR INSERT TO authenticated
  WITH CHECK (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  );

CREATE POLICY "admins manage services update"
  ON public.services FOR UPDATE TO authenticated
  USING (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  )
  WITH CHECK (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  );

CREATE POLICY "admins delete services"
  ON public.services FOR DELETE TO authenticated
  USING (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  );

-- appointments
CREATE POLICY "company members view appointments"
  ON public.appointments FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "company members insert appointments"
  ON public.appointments FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "company members update appointments"
  ON public.appointments FOR UPDATE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()))
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "admins delete appointments"
  ON public.appointments FOR DELETE TO authenticated
  USING (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  );

-- return_opportunities
CREATE POLICY "company members view returns"
  ON public.return_opportunities FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "company members insert returns"
  ON public.return_opportunities FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "company members update returns"
  ON public.return_opportunities FOR UPDATE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()))
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "admins delete returns"
  ON public.return_opportunities FOR DELETE TO authenticated
  USING (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  );

-- =========================================================
-- TRIGGER: when appointment is COMPLETED, update client + create return
-- =========================================================
CREATE OR REPLACE FUNCTION public.handle_appointment_completed()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_return_days INT;
  v_service_price NUMERIC(12,2);
  v_expected_date DATE;
BEGIN
  IF NEW.status = 'COMPLETED' AND (OLD.status IS DISTINCT FROM 'COMPLETED') THEN
    SELECT return_days, price INTO v_return_days, v_service_price
    FROM public.services WHERE id = NEW.service_id;

    v_expected_date := (NEW.start_datetime::date + COALESCE(v_return_days, 30));

    -- update client metrics
    UPDATE public.clients
    SET last_visit = NEW.start_datetime,
        next_return = v_expected_date,
        total_spent = total_spent + COALESCE(NEW.price, 0),
        appointments_count = appointments_count + 1,
        status = 'ACTIVE'
    WHERE id = NEW.client_id;

    -- mark previous open opportunities as converted
    UPDATE public.return_opportunities
    SET converted = true, converted_at = now(), status = 'ON_TIME'
    WHERE client_id = NEW.client_id AND converted = false;

    -- create next opportunity
    INSERT INTO public.return_opportunities (
      company_id, client_id, service_id,
      expected_return_date, estimated_value, status
    ) VALUES (
      NEW.company_id, NEW.client_id, NEW.service_id,
      v_expected_date, COALESCE(v_service_price, NEW.price, 0), 'ON_TIME'
    );

    IF NEW.completed_at IS NULL THEN
      NEW.completed_at := now();
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_appointment_completed
BEFORE UPDATE ON public.appointments
FOR EACH ROW EXECUTE FUNCTION public.handle_appointment_completed();

-- =========================================================
-- FUNCTION: refresh return opportunity statuses (cron-friendly)
-- =========================================================
CREATE OR REPLACE FUNCTION public.refresh_return_opportunities()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.return_opportunities
  SET
    days_late = GREATEST(0, (CURRENT_DATE - expected_return_date)),
    status = CASE
      WHEN converted THEN status
      WHEN CURRENT_DATE < expected_return_date THEN 'ON_TIME'
      WHEN CURRENT_DATE = expected_return_date THEN 'DUE'
      WHEN (CURRENT_DATE - expected_return_date) BETWEEN 1 AND 60 THEN 'LATE'
      ELSE 'LOST'
    END
  WHERE converted = false;

  -- mark clients as LOST if 90+ days without return
  UPDATE public.clients c
  SET status = 'LOST'
  WHERE c.last_visit IS NOT NULL
    AND c.last_visit < (now() - interval '90 days')
    AND c.status <> 'LOST';
END;
$$;


-- 20260616205703_2c1cb8db-3800-473f-85e7-772b79ce1b05.sql


-- ============ FINANCIAL TRANSACTIONS ============
CREATE TYPE public.transaction_type AS ENUM ('INCOME', 'EXPENSE');

CREATE TABLE public.financial_transactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  type public.transaction_type NOT NULL,
  category TEXT NOT NULL,
  description TEXT,
  amount NUMERIC(12,2) NOT NULL CHECK (amount >= 0),
  payment_method TEXT,
  transaction_date DATE NOT NULL DEFAULT CURRENT_DATE,
  appointment_id UUID REFERENCES public.appointments(id) ON DELETE SET NULL,
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.financial_transactions TO authenticated;
GRANT ALL ON public.financial_transactions TO service_role;

ALTER TABLE public.financial_transactions ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tx_select_own_company" ON public.financial_transactions
  FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "tx_insert_own_company" ON public.financial_transactions
  FOR INSERT TO authenticated
  WITH CHECK (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  );

CREATE POLICY "tx_update_own_company" ON public.financial_transactions
  FOR UPDATE TO authenticated
  USING (company_id = public.get_user_company(auth.uid())
         AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin'));

CREATE POLICY "tx_delete_owner" ON public.financial_transactions
  FOR DELETE TO authenticated
  USING (company_id = public.get_user_company(auth.uid())
         AND public.has_role(auth.uid(), company_id, 'owner'));

CREATE INDEX idx_tx_company_date ON public.financial_transactions(company_id, transaction_date DESC);
CREATE INDEX idx_tx_company_type ON public.financial_transactions(company_id, type);

CREATE TRIGGER trg_tx_updated_at BEFORE UPDATE ON public.financial_transactions
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============ NOTIFICATIONS ============
CREATE TABLE public.notifications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  message TEXT NOT NULL,
  type TEXT NOT NULL DEFAULT 'INFO',
  read BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.notifications TO authenticated;
GRANT ALL ON public.notifications TO service_role;

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

CREATE POLICY "notif_select_own" ON public.notifications
  FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid())
         AND (user_id IS NULL OR user_id = auth.uid()));

CREATE POLICY "notif_update_own" ON public.notifications
  FOR UPDATE TO authenticated
  USING (company_id = public.get_user_company(auth.uid())
         AND (user_id IS NULL OR user_id = auth.uid()));

CREATE POLICY "notif_insert_own_company" ON public.notifications
  FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE INDEX idx_notif_company_user ON public.notifications(company_id, user_id, read);

-- ============ AUDIT LOGS ============
CREATE TABLE public.audit_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  action TEXT NOT NULL,
  entity TEXT NOT NULL,
  entity_id UUID,
  old_data JSONB,
  new_data JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT ON public.audit_logs TO authenticated;
GRANT ALL ON public.audit_logs TO service_role;

ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

CREATE POLICY "audit_select_admin" ON public.audit_logs
  FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid())
         AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin'));

CREATE POLICY "audit_insert_own" ON public.audit_logs
  FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid())
              AND user_id = auth.uid());

CREATE INDEX idx_audit_company_date ON public.audit_logs(company_id, created_at DESC);
CREATE INDEX idx_audit_entity ON public.audit_logs(company_id, entity, entity_id);

-- ============ AUTO-CREATE INCOME ON COMPLETED APPOINTMENT ============
CREATE OR REPLACE FUNCTION public.handle_appointment_income()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.status = 'COMPLETED' AND (OLD.status IS DISTINCT FROM 'COMPLETED') AND COALESCE(NEW.price, 0) > 0 THEN
    INSERT INTO public.financial_transactions (
      company_id, type, category, description, amount, transaction_date, appointment_id
    ) VALUES (
      NEW.company_id, 'INCOME', 'Atendimento',
      'Atendimento concluído', NEW.price, NEW.start_datetime::date, NEW.id
    );
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trg_appointment_completed_returns
  BEFORE UPDATE ON public.appointments
  FOR EACH ROW EXECUTE FUNCTION public.handle_appointment_completed();

CREATE TRIGGER trg_appointment_completed_income
  AFTER UPDATE ON public.appointments
  FOR EACH ROW EXECUTE FUNCTION public.handle_appointment_income();

-- ============ VIEWS ============
CREATE OR REPLACE VIEW public.dashboard_metrics
WITH (security_invoker = true)
AS
SELECT
  c.id AS company_id,
  COALESCE(SUM(CASE WHEN ft.type = 'INCOME' THEN ft.amount ELSE 0 END), 0) AS total_income,
  COALESCE(SUM(CASE WHEN ft.type = 'EXPENSE' THEN ft.amount ELSE 0 END), 0) AS total_expense,
  COALESCE(SUM(CASE WHEN ft.type = 'INCOME' THEN ft.amount ELSE -ft.amount END), 0) AS profit,
  COALESCE(SUM(CASE WHEN ft.type = 'INCOME' AND ft.transaction_date >= date_trunc('month', CURRENT_DATE) THEN ft.amount ELSE 0 END), 0) AS income_month,
  COALESCE(SUM(CASE WHEN ft.type = 'EXPENSE' AND ft.transaction_date >= date_trunc('month', CURRENT_DATE) THEN ft.amount ELSE 0 END), 0) AS expense_month
FROM public.companies c
LEFT JOIN public.financial_transactions ft ON ft.company_id = c.id
GROUP BY c.id;

GRANT SELECT ON public.dashboard_metrics TO authenticated;

CREATE OR REPLACE VIEW public.retention_report
WITH (security_invoker = true)
AS
SELECT
  c.id AS company_id,
  COUNT(*) FILTER (WHERE ro.converted = false AND ro.status IN ('DUE','LATE')) AS pending_returns,
  COUNT(*) FILTER (WHERE ro.converted = true) AS converted_returns,
  COUNT(*) FILTER (WHERE ro.status = 'LOST') AS lost_returns,
  COALESCE(SUM(CASE WHEN ro.converted = false AND ro.status IN ('DUE','LATE') THEN ro.estimated_value ELSE 0 END), 0) AS potential_revenue,
  CASE WHEN COUNT(*) = 0 THEN 0
       ELSE ROUND((COUNT(*) FILTER (WHERE ro.converted = true))::numeric * 100 / COUNT(*), 2)
  END AS conversion_rate
FROM public.companies c
LEFT JOIN public.return_opportunities ro ON ro.company_id = c.id
GROUP BY c.id;

GRANT SELECT ON public.retention_report TO authenticated;

-- ============ DAILY CRON ============
CREATE EXTENSION IF NOT EXISTS pg_cron;

SELECT cron.schedule(
  'beautyflow-daily-refresh',
  '0 3 * * *',
  $$ SELECT public.refresh_return_opportunities(); $$
);


-- 20260616205733_d366fbbf-b487-4911-9e9d-51127cb75677.sql


CREATE POLICY "company_assets_select" ON storage.objects
  FOR SELECT TO authenticated
  USING (
    bucket_id = 'company-assets'
    AND (storage.foldername(name))[1] = public.get_user_company(auth.uid())::text
  );

CREATE POLICY "company_assets_insert" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'company-assets'
    AND (storage.foldername(name))[1] = public.get_user_company(auth.uid())::text
  );

CREATE POLICY "company_assets_update" ON storage.objects
  FOR UPDATE TO authenticated
  USING (
    bucket_id = 'company-assets'
    AND (storage.foldername(name))[1] = public.get_user_company(auth.uid())::text
  );

CREATE POLICY "company_assets_delete" ON storage.objects
  FOR DELETE TO authenticated
  USING (
    bucket_id = 'company-assets'
    AND (storage.foldername(name))[1] = public.get_user_company(auth.uid())::text
    AND public.has_any_role(auth.uid(), public.get_user_company(auth.uid()), 'owner', 'admin')
  );


-- 20260617112249_6251c930-18b0-4152-ae5f-48e62a64f9b1.sql


ALTER TABLE public.clients
  ADD COLUMN IF NOT EXISTS instagram TEXT,
  ADD COLUMN IF NOT EXISTS profession TEXT;

ALTER TABLE public.appointments
  ADD COLUMN IF NOT EXISTS cancellation_reason TEXT;

-- Dedupe: keep oldest, null phone on later duplicates
WITH ranked AS (
  SELECT id, ROW_NUMBER() OVER (PARTITION BY company_id, phone ORDER BY created_at) AS rn
  FROM public.clients
  WHERE phone IS NOT NULL AND phone <> ''
)
UPDATE public.clients c SET phone = NULL
FROM ranked r WHERE c.id = r.id AND r.rn > 1;

CREATE UNIQUE INDEX IF NOT EXISTS clients_company_phone_unique
  ON public.clients (company_id, phone)
  WHERE phone IS NOT NULL AND phone <> '';

DO $$ BEGIN
  CREATE TYPE public.contact_channel AS ENUM ('WHATSAPP','PHONE','INSTAGRAM','IN_PERSON','EMAIL');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.contact_result AS ENUM ('ANSWERED','NO_ANSWER','SCHEDULED','REFUSED');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS public.client_contacts (
  id UUID NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  client_id UUID NOT NULL REFERENCES public.clients(id) ON DELETE CASCADE,
  user_id UUID,
  channel public.contact_channel NOT NULL,
  result public.contact_result,
  notes TEXT,
  contacted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS client_contacts_client_idx ON public.client_contacts(client_id, contacted_at DESC);
CREATE INDEX IF NOT EXISTS client_contacts_company_idx ON public.client_contacts(company_id);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.client_contacts TO authenticated;
GRANT ALL ON public.client_contacts TO service_role;

ALTER TABLE public.client_contacts ENABLE ROW LEVEL SECURITY;

CREATE POLICY "company members read contacts"
  ON public.client_contacts FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "company members insert contacts"
  ON public.client_contacts FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "company members update contacts"
  ON public.client_contacts FOR UPDATE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()))
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "company members delete contacts"
  ON public.client_contacts FOR DELETE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));


-- 20260617120547_fd05c201-e784-42a2-b333-3f42ac6b7339.sql


-- =========================================
-- 1. SECURITY FIXES
-- =========================================

-- Block users from changing privileged columns on profiles
CREATE OR REPLACE FUNCTION public.guard_profile_immutable_fields()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.id IS DISTINCT FROM OLD.id THEN
    RAISE EXCEPTION 'profiles.id is immutable';
  END IF;
  IF NEW.company_id IS DISTINCT FROM OLD.company_id THEN
    RAISE EXCEPTION 'profiles.company_id cannot be changed by the user';
  END IF;
  IF NEW.email IS DISTINCT FROM OLD.email THEN
    RAISE EXCEPTION 'profiles.email cannot be changed here';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.guard_profile_immutable_fields() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_profiles_guard ON public.profiles;
CREATE TRIGGER trg_profiles_guard
BEFORE UPDATE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.guard_profile_immutable_fields();

-- user_roles: lock down INSERT/UPDATE/DELETE to OWNERs only
DROP POLICY IF EXISTS "user_roles_owner_insert" ON public.user_roles;
DROP POLICY IF EXISTS "user_roles_owner_update" ON public.user_roles;
DROP POLICY IF EXISTS "user_roles_owner_delete" ON public.user_roles;

CREATE POLICY "user_roles_owner_insert" ON public.user_roles
FOR INSERT TO authenticated
WITH CHECK (
  company_id = public.get_user_company(auth.uid())
  AND public.has_role(auth.uid(), company_id, 'owner'::app_role)
);

CREATE POLICY "user_roles_owner_update" ON public.user_roles
FOR UPDATE TO authenticated
USING (
  company_id = public.get_user_company(auth.uid())
  AND public.has_role(auth.uid(), company_id, 'owner'::app_role)
)
WITH CHECK (
  company_id = public.get_user_company(auth.uid())
  AND public.has_role(auth.uid(), company_id, 'owner'::app_role)
);

CREATE POLICY "user_roles_owner_delete" ON public.user_roles
FOR DELETE TO authenticated
USING (
  company_id = public.get_user_company(auth.uid())
  AND public.has_role(auth.uid(), company_id, 'owner'::app_role)
);

-- notifications: allow user to delete own
DROP POLICY IF EXISTS "notif_delete_own" ON public.notifications;
CREATE POLICY "notif_delete_own" ON public.notifications
FOR DELETE TO authenticated
USING (
  company_id = public.get_user_company(auth.uid())
  AND (user_id IS NULL OR user_id = auth.uid())
);

-- Lock down SECURITY DEFINER helpers (only callable from inside policies/triggers)
REVOKE EXECUTE ON FUNCTION public.refresh_return_opportunities() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.refresh_return_opportunities() TO authenticated;

-- =========================================
-- 2. RECOVERY OPPORTUNITIES
-- =========================================
DO $$ BEGIN
  CREATE TYPE public.recovery_status AS ENUM ('OPEN','IN_CONTACT','CONVERTED','LOST');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.return_class AS ENUM ('ON_TIME','ATTENTION','LATE','AT_RISK','LOST');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS public.recovery_opportunities (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  client_id uuid NOT NULL REFERENCES public.clients(id) ON DELETE CASCADE,
  service_id uuid REFERENCES public.services(id) ON DELETE SET NULL,
  expected_return_date date NOT NULL,
  potential_value numeric(12,2) NOT NULL DEFAULT 0,
  score int NOT NULL DEFAULT 50,
  classification public.return_class NOT NULL DEFAULT 'ON_TIME',
  days_late int NOT NULL DEFAULT 0,
  status public.recovery_status NOT NULL DEFAULT 'OPEN',
  assigned_to uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  recovered_value numeric(12,2),
  converted_at timestamptz,
  appointment_id uuid REFERENCES public.appointments(id) ON DELETE SET NULL,
  last_contact_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (company_id, client_id, expected_return_date)
);

CREATE INDEX IF NOT EXISTS idx_recovery_company_status ON public.recovery_opportunities(company_id, status);
CREATE INDEX IF NOT EXISTS idx_recovery_priority ON public.recovery_opportunities(company_id, ((potential_value * score / 100.0) + (days_late * 10)) DESC);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.recovery_opportunities TO authenticated;
GRANT ALL ON public.recovery_opportunities TO service_role;
ALTER TABLE public.recovery_opportunities ENABLE ROW LEVEL SECURITY;

CREATE POLICY "recovery_select" ON public.recovery_opportunities
FOR SELECT TO authenticated USING (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "recovery_insert" ON public.recovery_opportunities
FOR INSERT TO authenticated WITH CHECK (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "recovery_update" ON public.recovery_opportunities
FOR UPDATE TO authenticated
USING (company_id = public.get_user_company(auth.uid()))
WITH CHECK (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "recovery_delete" ON public.recovery_opportunities
FOR DELETE TO authenticated
USING (
  company_id = public.get_user_company(auth.uid())
  AND public.has_any_role(auth.uid(), company_id, 'owner'::app_role, 'admin'::app_role)
);

DROP TRIGGER IF EXISTS trg_recovery_updated_at ON public.recovery_opportunities;
CREATE TRIGGER trg_recovery_updated_at
BEFORE UPDATE ON public.recovery_opportunities
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- =========================================
-- 3. RECOVERY TASKS
-- =========================================
DO $$ BEGIN
  CREATE TYPE public.task_status AS ENUM ('OPEN','DONE','CANCELED');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS public.recovery_tasks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  client_id uuid REFERENCES public.clients(id) ON DELETE CASCADE,
  opportunity_id uuid REFERENCES public.recovery_opportunities(id) ON DELETE CASCADE,
  description text NOT NULL,
  due_date date,
  assigned_to uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  status public.task_status NOT NULL DEFAULT 'OPEN',
  completed_at timestamptz,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_tasks_company_status ON public.recovery_tasks(company_id, status, due_date);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.recovery_tasks TO authenticated;
GRANT ALL ON public.recovery_tasks TO service_role;
ALTER TABLE public.recovery_tasks ENABLE ROW LEVEL SECURITY;

CREATE POLICY "tasks_select" ON public.recovery_tasks
FOR SELECT TO authenticated USING (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "tasks_insert" ON public.recovery_tasks
FOR INSERT TO authenticated WITH CHECK (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "tasks_update" ON public.recovery_tasks
FOR UPDATE TO authenticated
USING (company_id = public.get_user_company(auth.uid()))
WITH CHECK (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "tasks_delete" ON public.recovery_tasks
FOR DELETE TO authenticated USING (company_id = public.get_user_company(auth.uid()));

DROP TRIGGER IF EXISTS trg_tasks_updated_at ON public.recovery_tasks;
CREATE TRIGGER trg_tasks_updated_at
BEFORE UPDATE ON public.recovery_tasks
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- =========================================
-- 4. WHATSAPP TEMPLATE on companies
-- =========================================
ALTER TABLE public.companies
  ADD COLUMN IF NOT EXISTS whatsapp_template text
  DEFAULT 'Olá {{nome}}! Percebemos que já faz algum tempo desde seu último atendimento. Gostaria de agendar um novo horário? Será um prazer atendê-la novamente. 💕';

-- =========================================
-- 5. SCORING & CLASSIFICATION
-- =========================================
CREATE OR REPLACE FUNCTION public.classify_return(_expected date, _last_visit timestamptz)
RETURNS public.return_class
LANGUAGE sql IMMUTABLE
SET search_path = public
AS $$
  SELECT CASE
    WHEN _last_visit IS NOT NULL AND (CURRENT_DATE - _last_visit::date) >= 90 THEN 'LOST'::public.return_class
    WHEN _last_visit IS NOT NULL AND (CURRENT_DATE - _last_visit::date) >= 30 AND CURRENT_DATE > _expected THEN 'AT_RISK'::public.return_class
    WHEN CURRENT_DATE > _expected THEN 'LATE'::public.return_class
    WHEN (_expected - CURRENT_DATE) <= 7 THEN 'ATTENTION'::public.return_class
    ELSE 'ON_TIME'::public.return_class
  END;
$$;

CREATE OR REPLACE FUNCTION public.calc_recovery_score(_client_id uuid)
RETURNS int
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_last timestamptz; v_count int; v_spent numeric;
  v_days int;
  v_recency int; v_freq int; v_value int; v_visits int;
BEGIN
  SELECT last_visit, appointments_count, total_spent
    INTO v_last, v_count, v_spent
  FROM public.clients WHERE id = _client_id;
  IF v_last IS NULL THEN v_days := 365; ELSE v_days := CURRENT_DATE - v_last::date; END IF;

  -- Recency (40): closer = higher
  v_recency := GREATEST(0, 40 - (v_days::int * 40 / 90));
  -- Frequency (25)
  v_freq    := LEAST(25, COALESCE(v_count,0) * 5);
  -- Value (20)
  v_value   := LEAST(20, (COALESCE(v_spent,0) / 100)::int);
  -- Visits bonus (15)
  v_visits  := LEAST(15, COALESCE(v_count,0) * 3);
  RETURN GREATEST(0, LEAST(100, v_recency + v_freq + v_value + v_visits));
END;
$$;
REVOKE EXECUTE ON FUNCTION public.calc_recovery_score(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.calc_recovery_score(uuid) TO authenticated;

-- =========================================
-- 6. REFRESH RECOVERY OPPORTUNITIES (run from cron + on-demand)
-- =========================================
CREATE OR REPLACE FUNCTION public.refresh_recovery_opportunities(_company uuid DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Pull open return_opportunities into recovery_opportunities
  INSERT INTO public.recovery_opportunities
    (company_id, client_id, service_id, expected_return_date, potential_value, score, classification, days_late, status)
  SELECT ro.company_id, ro.client_id, ro.service_id, ro.expected_return_date,
         COALESCE(ro.estimated_value,0),
         public.calc_recovery_score(ro.client_id),
         public.classify_return(ro.expected_return_date, c.last_visit),
         GREATEST(0, CURRENT_DATE - ro.expected_return_date),
         'OPEN'
  FROM public.return_opportunities ro
  JOIN public.clients c ON c.id = ro.client_id
  WHERE ro.converted = false
    AND (_company IS NULL OR ro.company_id = _company)
  ON CONFLICT (company_id, client_id, expected_return_date) DO UPDATE SET
    potential_value = EXCLUDED.potential_value,
    score = EXCLUDED.score,
    classification = EXCLUDED.classification,
    days_late = EXCLUDED.days_late
  WHERE public.recovery_opportunities.status IN ('OPEN','IN_CONTACT');

  -- Refresh metrics on currently open rows
  UPDATE public.recovery_opportunities r
  SET days_late = GREATEST(0, CURRENT_DATE - r.expected_return_date),
      classification = public.classify_return(r.expected_return_date, c.last_visit),
      score = public.calc_recovery_score(r.client_id)
  FROM public.clients c
  WHERE c.id = r.client_id
    AND r.status IN ('OPEN','IN_CONTACT')
    AND (_company IS NULL OR r.company_id = _company);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.refresh_recovery_opportunities(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.refresh_recovery_opportunities(uuid) TO authenticated;

-- =========================================
-- 7. CONVERSION TRIGGER on appointments
-- =========================================
CREATE OR REPLACE FUNCTION public.handle_recovery_conversion()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.status = 'COMPLETED' AND (OLD.status IS DISTINCT FROM 'COMPLETED') THEN
    UPDATE public.recovery_opportunities
    SET status = 'CONVERTED',
        converted_at = now(),
        recovered_value = COALESCE(NEW.price, potential_value),
        appointment_id = NEW.id
    WHERE client_id = NEW.client_id
      AND company_id = NEW.company_id
      AND status IN ('OPEN','IN_CONTACT');
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_appointment_recovery ON public.appointments;
CREATE TRIGGER trg_appointment_recovery
AFTER UPDATE ON public.appointments
FOR EACH ROW EXECUTE FUNCTION public.handle_recovery_conversion();

-- =========================================
-- 8. VIEWS
-- =========================================
CREATE OR REPLACE VIEW public.recovery_dashboard
WITH (security_invoker = true) AS
SELECT
  r.company_id,
  COUNT(*) FILTER (WHERE r.status IN ('OPEN','IN_CONTACT'))                                AS pending_count,
  COUNT(*) FILTER (WHERE r.status IN ('OPEN','IN_CONTACT') AND r.classification = 'AT_RISK') AS at_risk_count,
  COUNT(*) FILTER (WHERE r.status IN ('OPEN','IN_CONTACT') AND r.classification = 'LOST')    AS lost_count,
  COALESCE(SUM(r.potential_value) FILTER (WHERE r.status IN ('OPEN','IN_CONTACT')), 0)       AS potential_revenue,
  COUNT(*) FILTER (WHERE r.status='CONVERTED' AND r.converted_at >= date_trunc('month', now())) AS recovered_count_month,
  COALESCE(SUM(r.recovered_value) FILTER (WHERE r.status='CONVERTED' AND r.converted_at >= date_trunc('month', now())), 0) AS recovered_value_month,
  CASE WHEN COUNT(*) FILTER (WHERE r.status IN ('CONVERTED','LOST')) = 0 THEN 0
       ELSE ROUND(100.0 * COUNT(*) FILTER (WHERE r.status='CONVERTED')
                       / NULLIF(COUNT(*) FILTER (WHERE r.status IN ('CONVERTED','LOST')),0), 1)
  END AS recovery_rate,
  COALESCE(AVG(EXTRACT(EPOCH FROM (r.converted_at - r.created_at))/86400)
           FILTER (WHERE r.status='CONVERTED'), 0) AS avg_days_to_recover,
  COALESCE(AVG(r.recovered_value) FILTER (WHERE r.status='CONVERTED'), 0) AS avg_recovered_ticket
FROM public.recovery_opportunities r
GROUP BY r.company_id;

GRANT SELECT ON public.recovery_dashboard TO authenticated;

CREATE OR REPLACE VIEW public.vip_clients
WITH (security_invoker = true) AS
WITH ranked AS (
  SELECT id, company_id, name, total_spent,
         NTILE(5) OVER (PARTITION BY company_id ORDER BY total_spent DESC) AS bucket
  FROM public.clients
  WHERE total_spent > 0
)
SELECT id, company_id, name, total_spent FROM ranked WHERE bucket = 1;
GRANT SELECT ON public.vip_clients TO authenticated;

CREATE OR REPLACE VIEW public.birthday_clients
WITH (security_invoker = true) AS
SELECT id, company_id, name, phone, birthday
FROM public.clients
WHERE birthday IS NOT NULL
  AND EXTRACT(MONTH FROM birthday) = EXTRACT(MONTH FROM CURRENT_DATE);
GRANT SELECT ON public.birthday_clients TO authenticated;

-- =========================================
-- 9. SEED existing return_opportunities into recovery_opportunities
-- =========================================
SELECT public.refresh_recovery_opportunities(NULL);


-- 20260617120947_f365a4e5-97d9-4129-a241-843b32e58068.sql


ALTER TABLE public.services
  ADD COLUMN IF NOT EXISTS category text,
  ADD COLUMN IF NOT EXISTS color text;

ALTER TABLE public.companies
  ADD COLUMN IF NOT EXISTS monthly_revenue_goal numeric(12,2) NOT NULL DEFAULT 0;

-- Service rankings view (per company)
CREATE OR REPLACE VIEW public.service_metrics
WITH (security_invoker = true) AS
SELECT
  s.id,
  s.company_id,
  s.name,
  s.category,
  s.color,
  s.price,
  s.return_days,
  COUNT(a.id) FILTER (WHERE a.status = 'COMPLETED')                               AS total_completed,
  COALESCE(SUM(a.price) FILTER (WHERE a.status = 'COMPLETED'), 0)                 AS total_revenue,
  COUNT(DISTINCT a.client_id) FILTER (WHERE a.status = 'COMPLETED')               AS unique_clients,
  CASE WHEN COUNT(DISTINCT a.client_id) FILTER (WHERE a.status = 'COMPLETED') = 0 THEN 0
       ELSE ROUND(
         COUNT(a.id) FILTER (WHERE a.status = 'COMPLETED')::numeric
         / NULLIF(COUNT(DISTINCT a.client_id) FILTER (WHERE a.status = 'COMPLETED'),0)
       , 2)
  END AS recurrence_ratio
FROM public.services s
LEFT JOIN public.appointments a ON a.service_id = s.id
GROUP BY s.id;
GRANT SELECT ON public.service_metrics TO authenticated;

-- Top clients view
CREATE OR REPLACE VIEW public.top_clients
WITH (security_invoker = true) AS
SELECT id, company_id, name, phone, total_spent, appointments_count, last_visit
FROM public.clients
WHERE total_spent > 0;
GRANT SELECT ON public.top_clients TO authenticated;


-- 20260617123032_7de34c0b-6a68-48fe-945a-93e91e7a65e9.sql


ALTER TABLE public.companies
  ADD COLUMN IF NOT EXISTS instagram TEXT,
  ADD COLUMN IF NOT EXISTS whatsapp TEXT,
  ADD COLUMN IF NOT EXISTS address TEXT,
  ADD COLUMN IF NOT EXISTS city TEXT,
  ADD COLUMN IF NOT EXISTS state TEXT,
  ADD COLUMN IF NOT EXISTS business_hours JSONB NOT NULL DEFAULT '{"mon":{"open":"09:00","close":"18:00","closed":false},"tue":{"open":"09:00","close":"18:00","closed":false},"wed":{"open":"09:00","close":"18:00","closed":false},"thu":{"open":"09:00","close":"18:00","closed":false},"fri":{"open":"09:00","close":"18:00","closed":false},"sat":{"open":"09:00","close":"14:00","closed":false},"sun":{"open":"09:00","close":"18:00","closed":true}}'::jsonb,
  ADD COLUMN IF NOT EXISTS preferences JSONB NOT NULL DEFAULT '{"language":"pt-BR","timezone":"America/Sao_Paulo","currency":"BRL","date_format":"DD/MM/YYYY"}'::jsonb,
  ADD COLUMN IF NOT EXISTS trial_ends_at TIMESTAMPTZ DEFAULT (now() + interval '14 days');

CREATE TABLE IF NOT EXISTS public.plans (
  id TEXT PRIMARY KEY, name TEXT NOT NULL, description TEXT,
  monthly_price NUMERIC(12,2) NOT NULL DEFAULT 0,
  yearly_price  NUMERIC(12,2) NOT NULL DEFAULT 0,
  max_clients INT, max_users INT,
  features JSONB NOT NULL DEFAULT '{}'::jsonb,
  active BOOLEAN NOT NULL DEFAULT true,
  sort_order INT NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT ON public.plans TO anon, authenticated;
GRANT ALL ON public.plans TO service_role;
ALTER TABLE public.plans ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  CREATE POLICY "plans readable to all" ON public.plans FOR SELECT USING (true);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

INSERT INTO public.plans (id, name, description, monthly_price, yearly_price, max_clients, max_users, features, sort_order) VALUES
  ('starter',      'Starter',      'Para profissionais começando.', 49.90,  479.00,  500,  1,    '{"clients":true,"agenda":true,"returns":true,"financial":true,"reports":true,"users":false,"ai":false,"integrations":false}'::jsonb, 1),
  ('professional', 'Professional', 'Para salões em crescimento.',   99.90,  959.00,  3000, 5,    '{"clients":true,"agenda":true,"returns":true,"financial":true,"reports":true,"users":true,"ai":false,"integrations":true}'::jsonb, 2),
  ('premium',      'Premium',      'Para grandes operações.',       199.90, 1919.00, NULL, NULL, '{"clients":true,"agenda":true,"returns":true,"financial":true,"reports":true,"users":true,"ai":true,"integrations":true}'::jsonb, 3)
ON CONFLICT (id) DO UPDATE SET
  name = EXCLUDED.name, description = EXCLUDED.description,
  monthly_price = EXCLUDED.monthly_price, yearly_price = EXCLUDED.yearly_price,
  max_clients = EXCLUDED.max_clients, max_users = EXCLUDED.max_users,
  features = EXCLUDED.features, sort_order = EXCLUDED.sort_order, updated_at = now();

DO $$ BEGIN CREATE TYPE public.subscription_status AS ENUM ('TRIAL','ACTIVE','PAST_DUE','CANCELED','PENDING');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS public.subscriptions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  plan_id TEXT NOT NULL REFERENCES public.plans(id),
  status public.subscription_status NOT NULL DEFAULT 'TRIAL',
  billing_cycle TEXT NOT NULL DEFAULT 'monthly',
  amount NUMERIC(12,2) NOT NULL DEFAULT 0,
  current_period_start TIMESTAMPTZ NOT NULL DEFAULT now(),
  current_period_end   TIMESTAMPTZ NOT NULL DEFAULT (now() + interval '14 days'),
  trial_ends_at TIMESTAMPTZ,
  gateway TEXT, gateway_subscription_id TEXT,
  canceled_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (company_id)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.subscriptions TO authenticated;
GRANT ALL ON public.subscriptions TO service_role;
ALTER TABLE public.subscriptions ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  CREATE POLICY "subs select own company" ON public.subscriptions FOR SELECT TO authenticated
    USING (company_id = public.get_user_company(auth.uid()));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE POLICY "subs owner manage" ON public.subscriptions FOR ALL TO authenticated
    USING (company_id = public.get_user_company(auth.uid()) AND public.has_role(auth.uid(), company_id, 'owner'))
    WITH CHECK (company_id = public.get_user_company(auth.uid()) AND public.has_role(auth.uid(), company_id, 'owner'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DROP TRIGGER IF EXISTS trg_subs_updated ON public.subscriptions;
CREATE TRIGGER trg_subs_updated BEFORE UPDATE ON public.subscriptions FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

DO $$ BEGIN CREATE TYPE public.invoice_status AS ENUM ('OPEN','PAID','PAST_DUE','CANCELED','REFUNDED');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS public.invoices (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  subscription_id UUID REFERENCES public.subscriptions(id) ON DELETE SET NULL,
  number TEXT NOT NULL,
  amount NUMERIC(12,2) NOT NULL DEFAULT 0,
  status public.invoice_status NOT NULL DEFAULT 'OPEN',
  due_date DATE NOT NULL DEFAULT (CURRENT_DATE + 7),
  paid_at TIMESTAMPTZ,
  gateway TEXT, gateway_invoice_id TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.invoices TO authenticated;
GRANT ALL ON public.invoices TO service_role;
ALTER TABLE public.invoices ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  CREATE POLICY "inv select own" ON public.invoices FOR SELECT TO authenticated
    USING (company_id = public.get_user_company(auth.uid()));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE POLICY "inv owner manage" ON public.invoices FOR ALL TO authenticated
    USING (company_id = public.get_user_company(auth.uid()) AND public.has_role(auth.uid(), company_id, 'owner'))
    WITH CHECK (company_id = public.get_user_company(auth.uid()) AND public.has_role(auth.uid(), company_id, 'owner'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DROP TRIGGER IF EXISTS trg_inv_updated ON public.invoices;
CREATE TRIGGER trg_inv_updated BEFORE UPDATE ON public.invoices FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE INDEX IF NOT EXISTS idx_invoices_company ON public.invoices (company_id, created_at DESC);

DO $$ BEGIN CREATE TYPE public.invitation_status AS ENUM ('PENDING','ACCEPTED','EXPIRED','CANCELED');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS public.invitations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  email TEXT NOT NULL,
  role public.app_role NOT NULL DEFAULT 'employee',
  status public.invitation_status NOT NULL DEFAULT 'PENDING',
  token TEXT NOT NULL DEFAULT encode(gen_random_bytes(24), 'hex'),
  invited_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  expires_at TIMESTAMPTZ NOT NULL DEFAULT (now() + interval '7 days'),
  accepted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (token)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.invitations TO authenticated;
GRANT ALL ON public.invitations TO service_role;
ALTER TABLE public.invitations ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  CREATE POLICY "invitations select same company" ON public.invitations FOR SELECT TO authenticated
    USING (company_id = public.get_user_company(auth.uid()));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE POLICY "invitations manage owner/admin" ON public.invitations FOR ALL TO authenticated
    USING (company_id = public.get_user_company(auth.uid()) AND public.has_any_role(auth.uid(), company_id, VARIADIC ARRAY['owner','admin']::app_role[]))
    WITH CHECK (company_id = public.get_user_company(auth.uid()) AND public.has_any_role(auth.uid(), company_id, VARIADIC ARRAY['owner','admin']::app_role[]));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DROP TRIGGER IF EXISTS trg_invitations_updated ON public.invitations;
CREATE TRIGGER trg_invitations_updated BEFORE UPDATE ON public.invitations FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
CREATE INDEX IF NOT EXISTS idx_invitations_company ON public.invitations (company_id, status);

CREATE TABLE IF NOT EXISTS public.integrations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  provider TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'DISCONNECTED',
  config JSONB NOT NULL DEFAULT '{}'::jsonb,
  connected_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (company_id, provider)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.integrations TO authenticated;
GRANT ALL ON public.integrations TO service_role;
ALTER TABLE public.integrations ENABLE ROW LEVEL SECURITY;
DO $$ BEGIN
  CREATE POLICY "integ select" ON public.integrations FOR SELECT TO authenticated
    USING (company_id = public.get_user_company(auth.uid()));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE POLICY "integ manage owner/admin" ON public.integrations FOR ALL TO authenticated
    USING (company_id = public.get_user_company(auth.uid()) AND public.has_any_role(auth.uid(), company_id, VARIADIC ARRAY['owner','admin']::app_role[]))
    WITH CHECK (company_id = public.get_user_company(auth.uid()) AND public.has_any_role(auth.uid(), company_id, VARIADIC ARRAY['owner','admin']::app_role[]));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DROP TRIGGER IF EXISTS trg_integrations_updated ON public.integrations;
CREATE TRIGGER trg_integrations_updated BEFORE UPDATE ON public.integrations FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE OR REPLACE FUNCTION public.handle_company_trial()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO public.subscriptions (company_id, plan_id, status, amount, trial_ends_at, current_period_end)
  VALUES (NEW.id, COALESCE(NEW.plan::text, 'starter'), 'TRIAL', 0, NEW.trial_ends_at, NEW.trial_ends_at)
  ON CONFLICT (company_id) DO NOTHING;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_company_trial ON public.companies;
CREATE TRIGGER trg_company_trial AFTER INSERT ON public.companies FOR EACH ROW EXECUTE FUNCTION public.handle_company_trial();

INSERT INTO public.subscriptions (company_id, plan_id, status, amount, trial_ends_at, current_period_end)
SELECT c.id, COALESCE(c.plan::text, 'starter'), 'TRIAL', 0,
       COALESCE(c.trial_ends_at, now() + interval '14 days'),
       COALESCE(c.trial_ends_at, now() + interval '14 days')
FROM public.companies c
ON CONFLICT (company_id) DO NOTHING;

DO $$ BEGIN
  CREATE POLICY "company assets read own" ON storage.objects FOR SELECT TO authenticated
    USING (bucket_id = 'company-assets' AND (storage.foldername(name))[1] = public.get_user_company(auth.uid())::text);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE POLICY "company assets write owner/admin" ON storage.objects FOR INSERT TO authenticated
    WITH CHECK (bucket_id = 'company-assets'
      AND (storage.foldername(name))[1] = public.get_user_company(auth.uid())::text
      AND public.has_any_role(auth.uid(), public.get_user_company(auth.uid()), VARIADIC ARRAY['owner','admin']::app_role[]));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE POLICY "company assets update owner/admin" ON storage.objects FOR UPDATE TO authenticated
    USING (bucket_id = 'company-assets' AND (storage.foldername(name))[1] = public.get_user_company(auth.uid())::text
      AND public.has_any_role(auth.uid(), public.get_user_company(auth.uid()), VARIADIC ARRAY['owner','admin']::app_role[]));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  CREATE POLICY "company assets delete owner/admin" ON storage.objects FOR DELETE TO authenticated
    USING (bucket_id = 'company-assets' AND (storage.foldername(name))[1] = public.get_user_company(auth.uid())::text
      AND public.has_any_role(auth.uid(), public.get_user_company(auth.uid()), VARIADIC ARRAY['owner','admin']::app_role[]));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;


-- 20260617131657_7268e613-34ed-445c-96da-973dcbe88231.sql

-- Generic audit trigger: capture INSERT/UPDATE/DELETE on sensitive tables.
CREATE OR REPLACE FUNCTION public.fn_audit_row()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_company UUID;
  v_user UUID := auth.uid();
  v_entity_id UUID;
  v_old JSONB;
  v_new JSONB;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_company := (OLD).company_id;
    v_entity_id := (OLD).id;
    v_old := to_jsonb(OLD);
    v_new := NULL;
  ELSIF TG_OP = 'UPDATE' THEN
    v_company := (NEW).company_id;
    v_entity_id := (NEW).id;
    v_old := to_jsonb(OLD);
    v_new := to_jsonb(NEW);
  ELSE
    v_company := (NEW).company_id;
    v_entity_id := (NEW).id;
    v_old := NULL;
    v_new := to_jsonb(NEW);
  END IF;

  -- only log if we have a company and a user (skip system writes from triggers)
  IF v_company IS NOT NULL AND v_user IS NOT NULL THEN
    INSERT INTO public.audit_logs (company_id, user_id, action, entity, entity_id, old_data, new_data)
    VALUES (v_company, v_user, lower(TG_OP), TG_TABLE_NAME, v_entity_id, v_old, v_new);
  END IF;

  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;

-- Attach to sensitive tables (drop & recreate to be idempotent).
DROP TRIGGER IF EXISTS trg_audit_clients ON public.clients;
CREATE TRIGGER trg_audit_clients
AFTER INSERT OR UPDATE OR DELETE ON public.clients
FOR EACH ROW EXECUTE FUNCTION public.fn_audit_row();

DROP TRIGGER IF EXISTS trg_audit_appointments ON public.appointments;
CREATE TRIGGER trg_audit_appointments
AFTER INSERT OR UPDATE OR DELETE ON public.appointments
FOR EACH ROW EXECUTE FUNCTION public.fn_audit_row();

DROP TRIGGER IF EXISTS trg_audit_financial ON public.financial_transactions;
CREATE TRIGGER trg_audit_financial
AFTER INSERT OR UPDATE OR DELETE ON public.financial_transactions
FOR EACH ROW EXECUTE FUNCTION public.fn_audit_row();

DROP TRIGGER IF EXISTS trg_audit_services ON public.services;
CREATE TRIGGER trg_audit_services
AFTER INSERT OR UPDATE OR DELETE ON public.services
FOR EACH ROW EXECUTE FUNCTION public.fn_audit_row();

DROP TRIGGER IF EXISTS trg_audit_user_roles ON public.user_roles;
CREATE TRIGGER trg_audit_user_roles
AFTER INSERT OR UPDATE OR DELETE ON public.user_roles
FOR EACH ROW EXECUTE FUNCTION public.fn_audit_row();

-- 20260617132209_0f83cebc-c354-42da-a05d-3e3226e0011f.sql

-- 1) PROFILES: prevent users from updating their own company_id / id at policy level (defense in depth on top of existing trigger)
DROP POLICY IF EXISTS "users update own profile" ON public.profiles;
CREATE POLICY "users update own profile" ON public.profiles
  FOR UPDATE TO authenticated
  USING (id = auth.uid())
  WITH CHECK (
    id = auth.uid()
    AND company_id IS NOT DISTINCT FROM (SELECT p.company_id FROM public.profiles p WHERE p.id = auth.uid())
  );

-- 2) INTEGRATIONS: restrict SELECT to owner/admin (drop permissive employee-readable policy; "integ manage owner/admin" FOR ALL still grants read to those roles)
DROP POLICY IF EXISTS "integ select" ON public.integrations;

-- 3) STORAGE: drop duplicate permissive policies that bypass the role check via OR-combination
DROP POLICY IF EXISTS "company_assets_insert" ON storage.objects;
DROP POLICY IF EXISTS "company_assets_update" ON storage.objects;
DROP POLICY IF EXISTS "company_assets_delete" ON storage.objects;
DROP POLICY IF EXISTS "company_assets_select" ON storage.objects;
-- Keep "company assets read own" (any company member can read) and the owner/admin write/update/delete policies already in place

-- 4) Lock down SECURITY DEFINER helper functions
-- Internal-only functions (triggers / cron-style refresh): revoke all
REVOKE ALL ON FUNCTION public.set_updated_at()                              FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.guard_profile_immutable_fields()              FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.handle_appointment_income()                   FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.handle_appointment_completed()                FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.handle_recovery_conversion()                  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.handle_company_trial()                        FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_audit_row()                                FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.refresh_return_opportunities()                FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.refresh_recovery_opportunities(uuid)          FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.calc_recovery_score(uuid)                     FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.classify_return(date, timestamptz)            FROM PUBLIC, anon, authenticated;

-- Helpers used inside RLS expressions: revoke from PUBLIC/anon, keep authenticated
REVOKE ALL ON FUNCTION public.get_user_company(uuid)                        FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.has_role(uuid, uuid, public.app_role)         FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.has_any_role(uuid, uuid, VARIADIC public.app_role[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_user_company(uuid)                     TO authenticated;
GRANT EXECUTE ON FUNCTION public.has_role(uuid, uuid, public.app_role)      TO authenticated;
GRANT EXECUTE ON FUNCTION public.has_any_role(uuid, uuid, VARIADIC public.app_role[]) TO authenticated;

-- 20260617133229_cfe814c6-785f-4e6e-82a6-39cfc40606a5.sql


-- Lock subscriptions to server-side only for writes (billing must come from a verified server flow)
DROP POLICY IF EXISTS "subs owner manage" ON public.subscriptions;
-- SELECT for company members already exists ("subs select own company"); keep it.
-- No INSERT/UPDATE/DELETE policies => only service_role (which bypasses RLS) can mutate.

-- Guard companies.plan against client-side changes; only service_role bypasses RLS triggers run regardless,
-- so allow change only when current role is service_role.
CREATE OR REPLACE FUNCTION public.guard_company_billing_fields()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF current_setting('role', true) = 'service_role' THEN
    RETURN NEW;
  END IF;
  IF NEW.plan IS DISTINCT FROM OLD.plan THEN
    RAISE EXCEPTION 'companies.plan can only be changed by the billing system';
  END IF;
  IF NEW.trial_ends_at IS DISTINCT FROM OLD.trial_ends_at THEN
    RAISE EXCEPTION 'companies.trial_ends_at can only be changed by the billing system';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_company_billing_fields ON public.companies;
CREATE TRIGGER trg_guard_company_billing_fields
  BEFORE UPDATE ON public.companies
  FOR EACH ROW EXECUTE FUNCTION public.guard_company_billing_fields();

REVOKE EXECUTE ON FUNCTION public.guard_company_billing_fields() FROM PUBLIC, anon, authenticated;


-- 20260617183352_d9fdf51d-0e6c-449e-986f-b83001f2bccf.sql

-- ============================================
-- BEAUTYFLOW V2 — FASE 1
-- Verticais, kind de ofertas, profissionais
-- ============================================

-- 1) Vertical enum
CREATE TYPE public.business_vertical AS ENUM ('BEAUTY', 'SALES', 'GYM');

ALTER TABLE public.companies
  ADD COLUMN IF NOT EXISTS vertical public.business_vertical NOT NULL DEFAULT 'BEAUTY';

-- 2) services.kind (SERVICE | PRODUCT | PLAN)
CREATE TYPE public.offering_kind AS ENUM ('SERVICE', 'PRODUCT', 'PLAN');

ALTER TABLE public.services
  ADD COLUMN IF NOT EXISTS kind public.offering_kind NOT NULL DEFAULT 'SERVICE',
  ADD COLUMN IF NOT EXISTS billing_cycle_days INT;
-- billing_cycle_days only used when kind = PLAN

-- 3) professionals table
CREATE TABLE public.professionals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  name TEXT NOT NULL,
  phone TEXT,
  email TEXT,
  specialty TEXT,
  color TEXT NOT NULL DEFAULT '#a78bfa',
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_professionals_company ON public.professionals(company_id);
CREATE INDEX idx_professionals_user ON public.professionals(user_id);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.professionals TO authenticated;
GRANT ALL ON public.professionals TO service_role;

ALTER TABLE public.professionals ENABLE ROW LEVEL SECURITY;

CREATE POLICY "professionals_select_company" ON public.professionals
  FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "professionals_manage_admin" ON public.professionals
  FOR ALL TO authenticated
  USING (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  )
  WITH CHECK (
    company_id = public.get_user_company(auth.uid())
    AND public.has_any_role(auth.uid(), company_id, 'owner', 'admin')
  );

CREATE TRIGGER trg_professionals_updated_at BEFORE UPDATE ON public.professionals
FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- 4) appointments.professional_id (optional link)
ALTER TABLE public.appointments
  ADD COLUMN IF NOT EXISTS professional_id UUID REFERENCES public.professionals(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_appointments_professional ON public.appointments(professional_id);


-- 20260617190728_6f3acf9d-d454-4c79-a5aa-71049d5599ce.sql


-- Slug for companies
ALTER TABLE public.companies ADD COLUMN IF NOT EXISTS slug text UNIQUE;

CREATE OR REPLACE FUNCTION public.slugify(_input text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT trim(both '-' FROM regexp_replace(
    lower(translate(_input,
      'áàâãäåéèêëíìîïóòôõöúùûüçÁÀÂÃÄÅÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ',
      'aaaaaaeeeeiiiiooooouuuucAAAAAAEEEEIIIIOOOOOUUUUC')),
    '[^a-z0-9]+', '-', 'g'));
$$;

-- Backfill slugs
DO $$
DECLARE r record; base text; candidate text; n int;
BEGIN
  FOR r IN SELECT id, name FROM public.companies WHERE slug IS NULL LOOP
    base := COALESCE(NULLIF(public.slugify(r.name), ''), 'empresa');
    candidate := base; n := 1;
    WHILE EXISTS (SELECT 1 FROM public.companies WHERE slug = candidate) LOOP
      n := n + 1; candidate := base || '-' || n;
    END LOOP;
    UPDATE public.companies SET slug = candidate WHERE id = r.id;
  END LOOP;
END $$;

-- Source for appointments
DO $$ BEGIN
  CREATE TYPE public.appointment_source AS ENUM ('ADMIN','ONLINE');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

ALTER TABLE public.appointments
  ADD COLUMN IF NOT EXISTS source public.appointment_source NOT NULL DEFAULT 'ADMIN';

-- Public read policies for booking (anon)
GRANT SELECT ON public.companies TO anon;
GRANT SELECT ON public.services TO anon;
GRANT SELECT ON public.professionals TO anon;
GRANT SELECT ON public.appointments TO anon;
GRANT INSERT ON public.appointments TO anon;
GRANT INSERT ON public.clients TO anon;
GRANT SELECT ON public.clients TO anon;

DROP POLICY IF EXISTS "public can view active companies" ON public.companies;
CREATE POLICY "public can view active companies" ON public.companies
  FOR SELECT TO anon USING (active = true AND onboarding_completed = true);

DROP POLICY IF EXISTS "public can view active services" ON public.services;
CREATE POLICY "public can view active services" ON public.services
  FOR SELECT TO anon USING (active = true AND kind = 'SERVICE');

DROP POLICY IF EXISTS "public can view active professionals" ON public.professionals;
CREATE POLICY "public can view active professionals" ON public.professionals
  FOR SELECT TO anon USING (active = true);

-- Anon can read appointment time-slots (only start/end/professional/company exposed via select column grants is hard; we filter via view)
CREATE OR REPLACE VIEW public.v_public_busy_slots
WITH (security_invoker = true) AS
SELECT company_id, professional_id, start_datetime, end_datetime
FROM public.appointments
WHERE status IN ('SCHEDULED','CONFIRMED','COMPLETED');

GRANT SELECT ON public.v_public_busy_slots TO anon, authenticated;

DROP POLICY IF EXISTS "public can read appointment slots" ON public.appointments;
CREATE POLICY "public can read appointment slots" ON public.appointments
  FOR SELECT TO anon USING (status IN ('SCHEDULED','CONFIRMED','COMPLETED'));

DROP POLICY IF EXISTS "public can create online appointments" ON public.appointments;
CREATE POLICY "public can create online appointments" ON public.appointments
  FOR INSERT TO anon WITH CHECK (source = 'ONLINE');

DROP POLICY IF EXISTS "public can create clients via booking" ON public.clients;
CREATE POLICY "public can create clients via booking" ON public.clients
  FOR INSERT TO anon WITH CHECK (true);

DROP POLICY IF EXISTS "public can read clients (booking lookup)" ON public.clients;
CREATE POLICY "public can read clients (booking lookup)" ON public.clients
  FOR SELECT TO anon USING (true);


-- 20260617190754_e0f00477-47fd-4696-ba55-7b7077fa6224.sql


DROP POLICY IF EXISTS "public can read clients (booking lookup)" ON public.clients;
REVOKE SELECT ON public.clients FROM anon;

DROP POLICY IF EXISTS "public can create clients via booking" ON public.clients;
CREATE POLICY "public can create clients via booking" ON public.clients
  FOR INSERT TO anon
  WITH CHECK (
    length(coalesce(name,'')) >= 2
    AND length(coalesce(phone,'')) >= 8
    AND company_id IS NOT NULL
  );


-- 20260617193705_0083a755-55a5-417c-b691-e2e91fdef7b6.sql


-- Platform admin (SaaS owners) - separate from per-company user_roles
CREATE TABLE public.platform_admins (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now()
);

GRANT SELECT ON public.platform_admins TO authenticated;
GRANT ALL ON public.platform_admins TO service_role;

ALTER TABLE public.platform_admins ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can read own platform admin row"
  ON public.platform_admins FOR SELECT
  TO authenticated
  USING (user_id = auth.uid());

CREATE OR REPLACE FUNCTION public.is_platform_admin(_user_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (SELECT 1 FROM public.platform_admins WHERE user_id = _user_id);
$$;

-- Platform-wide read views/policies for the admin panel
CREATE POLICY "Platform admins can read all companies"
  ON public.companies FOR SELECT
  TO authenticated
  USING (public.is_platform_admin(auth.uid()));

CREATE POLICY "Platform admins can read all subscriptions"
  ON public.subscriptions FOR SELECT
  TO authenticated
  USING (public.is_platform_admin(auth.uid()));

CREATE POLICY "Platform admins can read all profiles"
  ON public.profiles FOR SELECT
  TO authenticated
  USING (public.is_platform_admin(auth.uid()));

CREATE POLICY "Platform admins can read all invoices"
  ON public.invoices FOR SELECT
  TO authenticated
  USING (public.is_platform_admin(auth.uid()));


-- 20260617194332_4d7d35cb-0114-460b-a98e-a630aa2c8660.sql


CREATE TABLE public.message_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  name text NOT NULL,
  category text NOT NULL DEFAULT 'GENERAL',
  body text NOT NULL,
  variables text[] NOT NULL DEFAULT ARRAY[]::text[],
  is_default boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.message_templates TO authenticated;
GRANT ALL ON public.message_templates TO service_role;

ALTER TABLE public.message_templates ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Members read templates"
  ON public.message_templates FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "Members insert templates"
  ON public.message_templates FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "Members update templates"
  ON public.message_templates FOR UPDATE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()))
  WITH CHECK (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "Members delete templates"
  ON public.message_templates FOR DELETE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

CREATE TRIGGER trg_message_templates_updated
  BEFORE UPDATE ON public.message_templates
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


CREATE TABLE public.campaigns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  name text NOT NULL,
  segment text NOT NULL,
  template_id uuid REFERENCES public.message_templates(id) ON DELETE SET NULL,
  message_body text NOT NULL,
  sent_count integer NOT NULL DEFAULT 0,
  last_sent_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.campaigns TO authenticated;
GRANT ALL ON public.campaigns TO service_role;

ALTER TABLE public.campaigns ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Members read campaigns"
  ON public.campaigns FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "Members insert campaigns"
  ON public.campaigns FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "Members update campaigns"
  ON public.campaigns FOR UPDATE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()))
  WITH CHECK (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "Members delete campaigns"
  ON public.campaigns FOR DELETE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

CREATE TRIGGER trg_campaigns_updated
  BEFORE UPDATE ON public.campaigns
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


-- 20260617201851_79e7c8db-7cbf-4932-8519-fe84829f2074.sql


-- =========================================
-- FEATURE FLAGS
-- =========================================
CREATE TABLE public.company_features (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  feature TEXT NOT NULL,
  enabled BOOLEAN NOT NULL DEFAULT true,
  config JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (company_id, feature)
);

GRANT SELECT ON public.company_features TO authenticated;
GRANT ALL ON public.company_features TO service_role;
ALTER TABLE public.company_features ENABLE ROW LEVEL SECURITY;

CREATE POLICY "members read own features"
  ON public.company_features FOR SELECT
  TO authenticated
  USING (company_id = public.get_user_company(auth.uid()) OR public.is_platform_admin(auth.uid()));

CREATE POLICY "platform admin manage features"
  ON public.company_features FOR ALL
  TO authenticated
  USING (public.is_platform_admin(auth.uid()))
  WITH CHECK (public.is_platform_admin(auth.uid()));

CREATE TRIGGER tg_company_features_updated
  BEFORE UPDATE ON public.company_features
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE INDEX idx_company_features_company ON public.company_features(company_id);

-- Default features helper
CREATE OR REPLACE FUNCTION public.has_feature(_company_id UUID, _feature TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT enabled FROM public.company_features
      WHERE company_id = _company_id AND feature = _feature LIMIT 1),
    -- defaults: tudo ligado exceto módulos premium
    CASE _feature
      WHEN 'white_label' THEN false
      WHEN 'public_api' THEN false
      WHEN 'marketplace' THEN false
      WHEN 'whatsapp_api' THEN false
      ELSE true
    END
  );
$$;

-- =========================================
-- JOBS QUEUE
-- =========================================
CREATE TABLE public.jobs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID REFERENCES public.companies(id) ON DELETE CASCADE,
  type TEXT NOT NULL,
  payload JSONB NOT NULL DEFAULT '{}'::jsonb,
  status TEXT NOT NULL DEFAULT 'PENDING'
    CHECK (status IN ('PENDING','RUNNING','DONE','FAILED','CANCELLED')),
  priority INT NOT NULL DEFAULT 5,
  attempts INT NOT NULL DEFAULT 0,
  max_attempts INT NOT NULL DEFAULT 3,
  scheduled_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  started_at TIMESTAMPTZ,
  finished_at TIMESTAMPTZ,
  last_error TEXT,
  result JSONB,
  created_by UUID REFERENCES auth.users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

GRANT SELECT ON public.jobs TO authenticated;
GRANT ALL ON public.jobs TO service_role;
ALTER TABLE public.jobs ENABLE ROW LEVEL SECURITY;

CREATE POLICY "members read own jobs"
  ON public.jobs FOR SELECT
  TO authenticated
  USING (company_id = public.get_user_company(auth.uid()) OR public.is_platform_admin(auth.uid()));

CREATE POLICY "platform admin manage jobs"
  ON public.jobs FOR ALL
  TO authenticated
  USING (public.is_platform_admin(auth.uid()))
  WITH CHECK (public.is_platform_admin(auth.uid()));

CREATE TRIGGER tg_jobs_updated
  BEFORE UPDATE ON public.jobs
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE INDEX idx_jobs_status_scheduled ON public.jobs(status, scheduled_at) WHERE status = 'PENDING';
CREATE INDEX idx_jobs_company ON public.jobs(company_id);
CREATE INDEX idx_jobs_type ON public.jobs(type);

-- Enqueue helper
CREATE OR REPLACE FUNCTION public.enqueue_job(
  _company_id UUID,
  _type TEXT,
  _payload JSONB DEFAULT '{}'::jsonb,
  _priority INT DEFAULT 5,
  _scheduled_at TIMESTAMPTZ DEFAULT now()
) RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id UUID;
BEGIN
  INSERT INTO public.jobs (company_id, type, payload, priority, scheduled_at, created_by)
  VALUES (_company_id, _type, COALESCE(_payload, '{}'::jsonb), _priority, _scheduled_at, auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- Worker claim (picks one pending job atomically)
CREATE OR REPLACE FUNCTION public.claim_next_job()
RETURNS public.jobs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_job public.jobs;
BEGIN
  SELECT * INTO v_job
  FROM public.jobs
  WHERE status = 'PENDING' AND scheduled_at <= now()
  ORDER BY priority ASC, scheduled_at ASC
  FOR UPDATE SKIP LOCKED
  LIMIT 1;

  IF v_job.id IS NULL THEN RETURN NULL; END IF;

  UPDATE public.jobs
  SET status = 'RUNNING',
      started_at = now(),
      attempts = attempts + 1
  WHERE id = v_job.id
  RETURNING * INTO v_job;

  RETURN v_job;
END;
$$;

-- Mark job done/failed
CREATE OR REPLACE FUNCTION public.finish_job(_id UUID, _ok BOOLEAN, _result JSONB DEFAULT NULL, _error TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF _ok THEN
    UPDATE public.jobs
    SET status = 'DONE', finished_at = now(), result = _result, last_error = NULL
    WHERE id = _id;
  ELSE
    UPDATE public.jobs
    SET status = CASE WHEN attempts >= max_attempts THEN 'FAILED' ELSE 'PENDING' END,
        finished_at = CASE WHEN attempts >= max_attempts THEN now() ELSE NULL END,
        scheduled_at = CASE WHEN attempts < max_attempts THEN now() + (attempts * interval '30 seconds') ELSE scheduled_at END,
        last_error = _error
    WHERE id = _id;
  END IF;
END;
$$;


-- 20260617201914_87478ee1-fd22-4e2f-99d0-a34a1dd8e502.sql


REVOKE ALL ON FUNCTION public.claim_next_job() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.finish_job(UUID, BOOLEAN, JSONB, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_next_job() TO service_role;
GRANT EXECUTE ON FUNCTION public.finish_job(UUID, BOOLEAN, JSONB, TEXT) TO service_role;


-- 20260617205916_eb109b70-0d2c-4f18-b2e4-fd8280e0c84b.sql

CREATE EXTENSION IF NOT EXISTS pg_trgm;

ALTER TABLE public.clients
  ADD COLUMN IF NOT EXISTS phone_original TEXT,
  ADD COLUMN IF NOT EXISTS phone_api TEXT,
  ADD COLUMN IF NOT EXISTS normalized_name TEXT;

CREATE OR REPLACE FUNCTION public.normalize_phone(_phone TEXT)
RETURNS TEXT LANGUAGE plpgsql IMMUTABLE SET search_path = public AS $$
DECLARE d TEXT;
BEGIN
  IF _phone IS NULL THEN RETURN NULL; END IF;
  d := regexp_replace(_phone, '\D', '', 'g');
  IF length(d) = 0 THEN RETURN NULL; END IF;
  IF left(d, 2) = '55' AND length(d) IN (12, 13) THEN RETURN d; END IF;
  IF length(d) IN (10, 11) THEN RETURN '55' || d; END IF;
  RETURN d;
END; $$;

CREATE OR REPLACE FUNCTION public.normalize_name(_name TEXT)
RETURNS TEXT LANGUAGE plpgsql IMMUTABLE SET search_path = public AS $$
DECLARE s TEXT;
BEGIN
  IF _name IS NULL THEN RETURN NULL; END IF;
  s := upper(translate(_name,
    'áàâãäåéèêëíìîïóòôõöúùûüçÁÀÂÃÄÅÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ',
    'AAAAAAEEEEIIIIOOOOOUUUUCAAAAAAEEEEIIIIOOOOOUUUUC'));
  s := regexp_replace(s, '[^A-Z0-9 ]', ' ', 'g');
  s := regexp_replace(s, '\s+\m(DA|DE|DO|DAS|DOS|E)\M\s+', ' ', 'g');
  s := regexp_replace(s, '\s+', ' ', 'g');
  RETURN btrim(s);
END; $$;

CREATE OR REPLACE FUNCTION public.fn_clients_normalize()
RETURNS TRIGGER LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF NEW.phone IS NOT NULL THEN
    IF NEW.phone_original IS NULL OR NEW.phone_original = '' THEN
      NEW.phone_original := NEW.phone;
    END IF;
    NEW.phone_api := public.normalize_phone(NEW.phone);
  ELSE
    NEW.phone_api := NULL;
  END IF;
  IF NEW.name IS NOT NULL THEN
    NEW.normalized_name := public.normalize_name(NEW.name);
  END IF;
  RETURN NEW;
END; $$;

DROP TRIGGER IF EXISTS trg_clients_normalize_ins ON public.clients;
DROP TRIGGER IF EXISTS trg_clients_normalize_upd ON public.clients;
CREATE TRIGGER trg_clients_normalize_ins BEFORE INSERT ON public.clients
  FOR EACH ROW EXECUTE FUNCTION public.fn_clients_normalize();
CREATE TRIGGER trg_clients_normalize_upd BEFORE UPDATE OF name, phone ON public.clients
  FOR EACH ROW EXECUTE FUNCTION public.fn_clients_normalize();

-- Backfill
UPDATE public.clients
SET phone_original = COALESCE(phone_original, phone),
    phone_api = public.normalize_phone(phone),
    normalized_name = public.normalize_name(name);

-- Merge duplicatas: para cada (company_id, phone_api), manter o mais antigo (canonical)
-- e repointar FKs dos demais para ele, depois deletar.
DO $$
DECLARE
  r RECORD;
  v_canonical UUID;
BEGIN
  FOR r IN
    SELECT company_id, phone_api
    FROM public.clients
    WHERE phone_api IS NOT NULL
    GROUP BY company_id, phone_api
    HAVING COUNT(*) > 1
  LOOP
    SELECT id INTO v_canonical
    FROM public.clients
    WHERE company_id = r.company_id AND phone_api = r.phone_api
    ORDER BY created_at ASC, id ASC
    LIMIT 1;

    -- Repointar referências
    UPDATE public.appointments
      SET client_id = v_canonical
      WHERE client_id IN (
        SELECT id FROM public.clients
        WHERE company_id = r.company_id AND phone_api = r.phone_api AND id <> v_canonical
      );
    UPDATE public.return_opportunities
      SET client_id = v_canonical
      WHERE client_id IN (
        SELECT id FROM public.clients
        WHERE company_id = r.company_id AND phone_api = r.phone_api AND id <> v_canonical
      );
    UPDATE public.recovery_opportunities
      SET client_id = v_canonical
      WHERE client_id IN (
        SELECT id FROM public.clients
        WHERE company_id = r.company_id AND phone_api = r.phone_api AND id <> v_canonical
      );
    UPDATE public.recovery_tasks
      SET client_id = v_canonical
      WHERE client_id IN (
        SELECT id FROM public.clients
        WHERE company_id = r.company_id AND phone_api = r.phone_api AND id <> v_canonical
      );
    UPDATE public.client_contacts
      SET client_id = v_canonical
      WHERE client_id IN (
        SELECT id FROM public.clients
        WHERE company_id = r.company_id AND phone_api = r.phone_api AND id <> v_canonical
      );

    -- Atualizar métricas agregadas no canonical
    UPDATE public.clients c
    SET total_spent = (SELECT COALESCE(SUM(price),0) FROM public.appointments WHERE client_id = v_canonical AND status = 'COMPLETED'),
        appointments_count = (SELECT COUNT(*) FROM public.appointments WHERE client_id = v_canonical AND status = 'COMPLETED')
    WHERE c.id = v_canonical;

    -- Deletar duplicatas
    DELETE FROM public.clients
    WHERE company_id = r.company_id AND phone_api = r.phone_api AND id <> v_canonical;
  END LOOP;
END $$;

-- Possíveis duplicatas em recovery_opportunities (constraint client_id+expected_return_date)
-- A constraint pode ter sido violada pelo merge — limpar duplicatas remanescentes
DELETE FROM public.recovery_opportunities a
USING public.recovery_opportunities b
WHERE a.ctid < b.ctid
  AND a.client_id = b.client_id
  AND a.expected_return_date = b.expected_return_date
  AND a.company_id = b.company_id;

DELETE FROM public.return_opportunities a
USING public.return_opportunities b
WHERE a.ctid < b.ctid
  AND a.client_id = b.client_id
  AND a.expected_return_date = b.expected_return_date;

CREATE UNIQUE INDEX IF NOT EXISTS idx_clients_phone_api_company
  ON public.clients(company_id, phone_api)
  WHERE phone_api IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_clients_normalized_name_trgm
  ON public.clients USING gin (normalized_name gin_trgm_ops);

CREATE OR REPLACE FUNCTION public.find_duplicate_client(
  _company_id UUID, _name TEXT, _phone TEXT, _threshold REAL DEFAULT 0.7
)
RETURNS TABLE (id UUID, name TEXT, phone TEXT, confidence INT, reason TEXT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_phone_api TEXT := public.normalize_phone(_phone);
  v_norm_name TEXT := public.normalize_name(_name);
BEGIN
  IF v_phone_api IS NOT NULL THEN
    RETURN QUERY
      SELECT c.id, c.name, c.phone, 100, 'phone'::TEXT
      FROM public.clients c
      WHERE c.company_id = _company_id AND c.phone_api = v_phone_api
      LIMIT 1;
    IF FOUND THEN RETURN; END IF;
  END IF;
  IF v_norm_name IS NOT NULL AND length(v_norm_name) >= 3 THEN
    RETURN QUERY
      SELECT c.id, c.name, c.phone,
             (similarity(c.normalized_name, v_norm_name) * 100)::INT,
             'name'::TEXT
      FROM public.clients c
      WHERE c.company_id = _company_id
        AND c.normalized_name % v_norm_name
        AND similarity(c.normalized_name, v_norm_name) >= _threshold
      ORDER BY similarity(c.normalized_name, v_norm_name) DESC
      LIMIT 1;
  END IF;
END; $$;

GRANT EXECUTE ON FUNCTION public.find_duplicate_client(UUID, TEXT, TEXT, REAL) TO authenticated;
GRANT EXECUTE ON FUNCTION public.normalize_phone(TEXT) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION public.normalize_name(TEXT) TO authenticated, anon;

-- 20260618114211_81db276d-2675-46e5-97cb-dd3e71cfa92e.sql


-- ===== Enums =====
DO $$ BEGIN
  CREATE TYPE public.import_status AS ENUM ('uploaded','processing','completed','failed');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.import_row_status AS ENUM ('pending','matched','review','manual','applied','skipped','failed');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.import_source AS ENUM ('csv','xlsx','pdf','ofx','manual_text');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.import_pattern_type AS ENUM (
    'amount','description','client_name','pix_key','bank_description',
    'service_hint','product_hint','plan_hint'
  );
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- ============ imports ============
CREATE TABLE IF NOT EXISTS public.imports (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  source public.import_source NOT NULL,
  filename TEXT NOT NULL,
  storage_path TEXT,
  size_bytes INT,
  status public.import_status NOT NULL DEFAULT 'uploaded',
  rows_total INT NOT NULL DEFAULT 0,
  rows_matched INT NOT NULL DEFAULT 0,
  rows_review INT NOT NULL DEFAULT 0,
  rows_failed INT NOT NULL DEFAULT 0,
  clients_created INT NOT NULL DEFAULT 0,
  clients_matched INT NOT NULL DEFAULT 0,
  transactions_created INT NOT NULL DEFAULT 0,
  appointments_created INT NOT NULL DEFAULT 0,
  revenue_identified NUMERIC(14,2) NOT NULL DEFAULT 0,
  options JSONB NOT NULL DEFAULT '{}'::jsonb,
  last_error TEXT,
  started_at TIMESTAMPTZ,
  finished_at TIMESTAMPTZ,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.imports TO authenticated;
GRANT ALL ON public.imports TO service_role;
ALTER TABLE public.imports ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS idx_imports_company_created ON public.imports(company_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_imports_status ON public.imports(status) WHERE status IN ('uploaded','processing');

CREATE POLICY "imports_select" ON public.imports FOR SELECT TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "imports_insert" ON public.imports FOR INSERT TO authenticated
  WITH CHECK (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "imports_update" ON public.imports FOR UPDATE TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role));
CREATE POLICY "imports_delete" ON public.imports FOR DELETE TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role));

CREATE TRIGGER trg_imports_updated BEFORE UPDATE ON public.imports
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============ import_rows ============
CREATE TABLE IF NOT EXISTS public.import_rows (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  import_id UUID NOT NULL REFERENCES public.imports(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  row_index INT NOT NULL,
  raw JSONB NOT NULL DEFAULT '{}'::jsonb,
  parsed JSONB NOT NULL DEFAULT '{}'::jsonb,
  client_name TEXT,
  client_phone TEXT,
  description TEXT,
  amount NUMERIC(14,2),
  occurred_at DATE,
  payment_method TEXT,
  resolved_client_id UUID REFERENCES public.clients(id) ON DELETE SET NULL,
  resolved_offering_id UUID,
  resolved_offering_kind TEXT,
  confidence INT NOT NULL DEFAULT 0,
  status public.import_row_status NOT NULL DEFAULT 'pending',
  action_taken TEXT,
  appointment_id UUID,
  transaction_id UUID,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.import_rows TO authenticated;
GRANT ALL ON public.import_rows TO service_role;
ALTER TABLE public.import_rows ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS idx_import_rows_import ON public.import_rows(import_id, row_index);
CREATE INDEX IF NOT EXISTS idx_import_rows_company_status ON public.import_rows(company_id, status);
CREATE INDEX IF NOT EXISTS idx_import_rows_client ON public.import_rows(resolved_client_id);

CREATE POLICY "import_rows_select" ON public.import_rows FOR SELECT TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "import_rows_insert" ON public.import_rows FOR INSERT TO authenticated
  WITH CHECK (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "import_rows_update" ON public.import_rows FOR UPDATE TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "import_rows_delete" ON public.import_rows FOR DELETE TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role));

CREATE TRIGGER trg_import_rows_updated BEFORE UPDATE ON public.import_rows
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============ import_errors ============
CREATE TABLE IF NOT EXISTS public.import_errors (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  import_id UUID NOT NULL REFERENCES public.imports(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  row_id UUID REFERENCES public.import_rows(id) ON DELETE CASCADE,
  code TEXT NOT NULL,
  message TEXT NOT NULL,
  suggestion TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, DELETE ON public.import_errors TO authenticated;
GRANT ALL ON public.import_errors TO service_role;
ALTER TABLE public.import_errors ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS idx_import_errors_import ON public.import_errors(import_id);
CREATE POLICY "import_errors_select" ON public.import_errors FOR SELECT TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "import_errors_insert" ON public.import_errors FOR INSERT TO authenticated
  WITH CHECK (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "import_errors_delete" ON public.import_errors FOR DELETE TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role));

-- ============ import_matches ============
CREATE TABLE IF NOT EXISTS public.import_matches (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  import_id UUID NOT NULL REFERENCES public.imports(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  row_id UUID NOT NULL REFERENCES public.import_rows(id) ON DELETE CASCADE,
  entity_type TEXT NOT NULL,
  entity_id UUID,
  confidence INT NOT NULL DEFAULT 0,
  reason TEXT,
  action TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, DELETE ON public.import_matches TO authenticated;
GRANT ALL ON public.import_matches TO service_role;
ALTER TABLE public.import_matches ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS idx_import_matches_import ON public.import_matches(import_id);
CREATE POLICY "import_matches_select" ON public.import_matches FOR SELECT TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "import_matches_insert" ON public.import_matches FOR INSERT TO authenticated
  WITH CHECK (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "import_matches_delete" ON public.import_matches FOR DELETE TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role));

-- ============ import_knowledge_base (IIL) ============
CREATE TABLE IF NOT EXISTS public.import_knowledge_base (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  pattern_type public.import_pattern_type NOT NULL,
  pattern_value TEXT NOT NULL,
  mapped_entity_type TEXT,
  mapped_entity_id UUID,
  mapped_label TEXT,
  confidence INT NOT NULL DEFAULT 50,
  hits INT NOT NULL DEFAULT 1,
  corrections INT NOT NULL DEFAULT 0,
  auto_approved BOOLEAN NOT NULL DEFAULT false,
  last_used_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.import_knowledge_base TO authenticated;
GRANT ALL ON public.import_knowledge_base TO service_role;
ALTER TABLE public.import_knowledge_base ENABLE ROW LEVEL SECURITY;
CREATE UNIQUE INDEX IF NOT EXISTS uq_ikb_company_pattern
  ON public.import_knowledge_base(company_id, pattern_type, pattern_value, COALESCE(mapped_entity_id, '00000000-0000-0000-0000-000000000000'::uuid));
CREATE INDEX IF NOT EXISTS idx_ikb_lookup ON public.import_knowledge_base(company_id, pattern_type, pattern_value);
CREATE INDEX IF NOT EXISTS idx_ikb_last_used ON public.import_knowledge_base(company_id, last_used_at DESC);

CREATE POLICY "ikb_select" ON public.import_knowledge_base FOR SELECT TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "ikb_modify" ON public.import_knowledge_base FOR ALL TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role))
  WITH CHECK (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role));

CREATE TRIGGER trg_ikb_updated BEFORE UPDATE ON public.import_knowledge_base
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============ client_behavior_profiles ============
CREATE TABLE IF NOT EXISTS public.client_behavior_profiles (
  client_id UUID PRIMARY KEY REFERENCES public.clients(id) ON DELETE CASCADE,
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  average_ticket NUMERIC(12,2) NOT NULL DEFAULT 0,
  average_recurrence_days INT,
  preferred_payment_method TEXT,
  preferred_offering_id UUID,
  preferred_offering_label TEXT,
  lifetime_value NUMERIC(14,2) NOT NULL DEFAULT 0,
  transactions_count INT NOT NULL DEFAULT 0,
  last_transaction_at TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.client_behavior_profiles TO authenticated;
GRANT ALL ON public.client_behavior_profiles TO service_role;
ALTER TABLE public.client_behavior_profiles ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS idx_cbp_company ON public.client_behavior_profiles(company_id);
CREATE POLICY "cbp_select" ON public.client_behavior_profiles FOR SELECT TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "cbp_modify" ON public.client_behavior_profiles FOR ALL TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role))
  WITH CHECK (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role));

CREATE TRIGGER trg_cbp_updated BEFORE UPDATE ON public.client_behavior_profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============ offering_behavior_profiles ============
CREATE TABLE IF NOT EXISTS public.offering_behavior_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  offering_id UUID NOT NULL,
  offering_kind TEXT NOT NULL,
  average_price NUMERIC(12,2) NOT NULL DEFAULT 0,
  average_recurrence_days INT,
  frequency INT NOT NULL DEFAULT 0,
  conversion_rate NUMERIC(5,2),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (company_id, offering_id, offering_kind)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.offering_behavior_profiles TO authenticated;
GRANT ALL ON public.offering_behavior_profiles TO service_role;
ALTER TABLE public.offering_behavior_profiles ENABLE ROW LEVEL SECURITY;
CREATE POLICY "obp_select" ON public.offering_behavior_profiles FOR SELECT TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "obp_modify" ON public.offering_behavior_profiles FOR ALL TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role))
  WITH CHECK (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role));

CREATE TRIGGER trg_obp_updated BEFORE UPDATE ON public.offering_behavior_profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============ payment_behavior_profiles ============
CREATE TABLE IF NOT EXISTS public.payment_behavior_profiles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  payment_method TEXT NOT NULL,
  hits INT NOT NULL DEFAULT 0,
  share NUMERIC(5,2),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (company_id, payment_method)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.payment_behavior_profiles TO authenticated;
GRANT ALL ON public.payment_behavior_profiles TO service_role;
ALTER TABLE public.payment_behavior_profiles ENABLE ROW LEVEL SECURITY;
CREATE POLICY "pbp_select" ON public.payment_behavior_profiles FOR SELECT TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role,'employee'::app_role));
CREATE POLICY "pbp_modify" ON public.payment_behavior_profiles FOR ALL TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role))
  WITH CHECK (public.has_any_role(auth.uid(), company_id, 'owner'::app_role,'admin'::app_role));

CREATE TRIGGER trg_pbp_updated BEFORE UPDATE ON public.payment_behavior_profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ============ FUNCTIONS ============
CREATE OR REPLACE FUNCTION public.learn_pattern(
  _company_id UUID,
  _type public.import_pattern_type,
  _value TEXT,
  _entity_type TEXT DEFAULT NULL,
  _entity_id UUID DEFAULT NULL,
  _label TEXT DEFAULT NULL,
  _delta INT DEFAULT 1
) RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_id UUID; v_hits INT; v_conf INT; v_auto BOOLEAN;
  v_norm TEXT := lower(btrim(_value));
  v_zero UUID := '00000000-0000-0000-0000-000000000000'::uuid;
BEGIN
  SELECT id INTO v_id FROM public.import_knowledge_base
   WHERE company_id = _company_id AND pattern_type = _type AND pattern_value = v_norm
     AND COALESCE(mapped_entity_id, v_zero) = COALESCE(_entity_id, v_zero)
   LIMIT 1;

  IF v_id IS NULL THEN
    INSERT INTO public.import_knowledge_base
      (company_id, pattern_type, pattern_value, mapped_entity_type, mapped_entity_id, mapped_label, confidence, hits)
    VALUES (_company_id, _type, v_norm, _entity_type, _entity_id, _label,
            LEAST(99, GREATEST(0, 50 + _delta * 5)), GREATEST(1, _delta))
    RETURNING id, hits, confidence INTO v_id, v_hits, v_conf;
  ELSE
    UPDATE public.import_knowledge_base
       SET hits = hits + GREATEST(1, _delta),
           confidence = LEAST(99, GREATEST(0, confidence + CASE WHEN _delta > 0 THEN 2 ELSE -5 END)),
           corrections = corrections + CASE WHEN _delta < 0 THEN 1 ELSE 0 END,
           last_used_at = now()
     WHERE id = v_id
     RETURNING hits, confidence INTO v_hits, v_conf;
  END IF;

  v_auto := v_hits >= 500 OR (v_hits >= 100 AND v_conf >= 90);
  UPDATE public.import_knowledge_base SET auto_approved = v_auto WHERE id = v_id;
  RETURN v_id;
END; $$;

CREATE OR REPLACE FUNCTION public.predict_offering_from_amount(
  _company_id UUID, _amount NUMERIC
) RETURNS TABLE(entity_type TEXT, entity_id UUID, label TEXT, confidence INT, reason TEXT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  RETURN QUERY
    SELECT k.mapped_entity_type, k.mapped_entity_id, k.mapped_label, k.confidence, 'kb_amount'::TEXT
    FROM public.import_knowledge_base k
    WHERE k.company_id = _company_id
      AND k.pattern_type = 'amount'
      AND k.pattern_value = trim(to_char(_amount, 'FM999999990.00'))
      AND k.mapped_entity_id IS NOT NULL
    ORDER BY k.confidence DESC, k.hits DESC
    LIMIT 1;
  IF FOUND THEN RETURN; END IF;

  RETURN QUERY
    SELECT 'service'::TEXT, s.id, s.name,
           GREATEST(40, 90 - (abs(s.price - _amount) * 100 / NULLIF(_amount,0))::INT),
           'service_price_proximity'::TEXT
    FROM public.services s
    WHERE s.company_id = _company_id
      AND s.active = true
      AND s.price > 0
      AND abs(s.price - _amount) <= GREATEST(1, _amount * 0.05)
    ORDER BY abs(s.price - _amount) ASC
    LIMIT 1;
END; $$;

CREATE OR REPLACE FUNCTION public.compute_import_confidence(
  _client_found BOOLEAN,
  _amount_match BOOLEAN,
  _desc_match BOOLEAN,
  _has_history BOOLEAN,
  _tenant_pattern BOOLEAN
) RETURNS INT LANGUAGE sql IMMUTABLE AS $$
  SELECT LEAST(100, GREATEST(0,
    (CASE WHEN _client_found THEN 30 ELSE 0 END) +
    (CASE WHEN _amount_match THEN 25 ELSE 0 END) +
    (CASE WHEN _desc_match THEN 20 ELSE 0 END) +
    (CASE WHEN _has_history THEN 15 ELSE 0 END) +
    (CASE WHEN _tenant_pattern THEN 10 ELSE 0 END)
  ));
$$;

CREATE OR REPLACE FUNCTION public.refresh_client_behavior_profile(_client_id UUID)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_company UUID; v_avg NUMERIC; v_count INT; v_ltv NUMERIC;
  v_last TIMESTAMPTZ; v_first TIMESTAMPTZ; v_rec INT;
BEGIN
  SELECT company_id INTO v_company FROM public.clients WHERE id = _client_id;
  IF v_company IS NULL THEN RETURN; END IF;

  SELECT COALESCE(AVG(ft.amount),0), COUNT(*), COALESCE(SUM(ft.amount),0),
         MAX(ft.transaction_date)::timestamptz, MIN(ft.transaction_date)::timestamptz
    INTO v_avg, v_count, v_ltv, v_last, v_first
  FROM public.financial_transactions ft
  JOIN public.appointments a ON a.id = ft.appointment_id
  WHERE a.client_id = _client_id AND ft.type = 'INCOME';

  IF v_count > 1 AND v_last IS NOT NULL AND v_first IS NOT NULL THEN
    v_rec := GREATEST(1, ((extract(epoch from (v_last - v_first)) / 86400) / (v_count - 1))::INT);
  END IF;

  INSERT INTO public.client_behavior_profiles
    (client_id, company_id, average_ticket, average_recurrence_days, lifetime_value, transactions_count, last_transaction_at)
  VALUES (_client_id, v_company, v_avg, v_rec, v_ltv, v_count, v_last)
  ON CONFLICT (client_id) DO UPDATE SET
    average_ticket = EXCLUDED.average_ticket,
    average_recurrence_days = EXCLUDED.average_recurrence_days,
    lifetime_value = EXCLUDED.lifetime_value,
    transactions_count = EXCLUDED.transactions_count,
    last_transaction_at = EXCLUDED.last_transaction_at,
    updated_at = now();
END; $$;


-- 20260618114235_db6d4d65-9568-4129-9cb0-ef2689ee27ff.sql


REVOKE EXECUTE ON FUNCTION public.learn_pattern(uuid, public.import_pattern_type, text, text, uuid, text, int) FROM anon, PUBLIC;
REVOKE EXECUTE ON FUNCTION public.predict_offering_from_amount(uuid, numeric) FROM anon, PUBLIC;
REVOKE EXECUTE ON FUNCTION public.refresh_client_behavior_profile(uuid) FROM anon, PUBLIC;
GRANT EXECUTE ON FUNCTION public.learn_pattern(uuid, public.import_pattern_type, text, text, uuid, text, int) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.predict_offering_from_amount(uuid, numeric) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.refresh_client_behavior_profile(uuid) TO authenticated, service_role;


-- 20260618114312_95478b7a-dcc7-4447-a27d-12096a81ac75.sql


CREATE POLICY "imports_bucket_select" ON storage.objects FOR SELECT TO authenticated
USING (
  bucket_id = 'imports'
  AND public.has_any_role(auth.uid(), (split_part(name,'/',1))::uuid,
    'owner'::app_role,'admin'::app_role,'employee'::app_role)
);
CREATE POLICY "imports_bucket_insert" ON storage.objects FOR INSERT TO authenticated
WITH CHECK (
  bucket_id = 'imports'
  AND public.has_any_role(auth.uid(), (split_part(name,'/',1))::uuid,
    'owner'::app_role,'admin'::app_role,'employee'::app_role)
);
CREATE POLICY "imports_bucket_delete" ON storage.objects FOR DELETE TO authenticated
USING (
  bucket_id = 'imports'
  AND public.has_any_role(auth.uid(), (split_part(name,'/',1))::uuid,
    'owner'::app_role,'admin'::app_role)
);


-- 20260618123621_963787eb-53a9-45d5-8fb3-2aa653e85ab7.sql


DROP EXTENSION IF EXISTS pg_net;
CREATE EXTENSION IF NOT EXISTS pg_net WITH SCHEMA extensions;


-- 20260618123651_17fb74c3-9628-4cb6-a417-d3006b874097.sql

ALTER EXTENSION pg_trgm SET SCHEMA extensions;

-- 20260618123722_b79f8590-2aae-4eb6-9766-53b457bea9ce.sql


REVOKE EXECUTE ON FUNCTION public.enqueue_job(uuid, text, jsonb, integer, timestamptz) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.find_duplicate_client(uuid, text, text, real) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.has_feature(uuid, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.is_platform_admin(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.enqueue_job(uuid, text, jsonb, integer, timestamptz) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.find_duplicate_client(uuid, text, text, real) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.has_feature(uuid, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_platform_admin(uuid) TO authenticated, service_role;


-- 20260618142939_fff8de9c-33ac-4179-84e6-c4b79cfbd76c.sql

DROP POLICY IF EXISTS "company members update clients" ON public.clients;
CREATE POLICY "owners and admins update clients" ON public.clients
FOR UPDATE TO authenticated
USING (company_id = public.get_user_company(auth.uid()) AND public.has_any_role(auth.uid(), company_id, VARIADIC ARRAY['owner'::app_role,'admin'::app_role]))
WITH CHECK (company_id = public.get_user_company(auth.uid()) AND public.has_any_role(auth.uid(), company_id, VARIADIC ARRAY['owner'::app_role,'admin'::app_role]));

-- 20260618153142_620c329f-3f0a-4fa5-b1e4-43ab4f30a4b1.sql


-- 1. Extend message_templates
DO $$ BEGIN
  CREATE TYPE public.message_type AS ENUM ('RETURN','REPURCHASE','RENEWAL','REACTIVATION','COLLECTION','BIRTHDAY','FOLLOW_UP','CUSTOM');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.message_channel AS ENUM ('WHATSAPP','EMAIL','SMS');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.message_queue_status AS ENUM ('PENDING','READY','SENT','SKIPPED','CONVERTED','FAILED');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  CREATE TYPE public.message_event_type AS ENUM ('SENT','DELIVERED','READ','REPLIED','CONVERTED','FAILED');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

ALTER TABLE public.message_templates
  ADD COLUMN IF NOT EXISTS type public.message_type NOT NULL DEFAULT 'CUSTOM',
  ADD COLUMN IF NOT EXISTS channel public.message_channel NOT NULL DEFAULT 'WHATSAPP',
  ADD COLUMN IF NOT EXISTS active boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS cadence_offsets integer[] NOT NULL DEFAULT ARRAY[-7,-3,0,7]::integer[];

-- Owners/admins can update templates; members can read (existing policies kept, add admin gate for write)
DROP POLICY IF EXISTS "owners and admins manage templates" ON public.message_templates;
CREATE POLICY "owners and admins manage templates"
  ON public.message_templates
  FOR ALL
  TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, VARIADIC ARRAY['owner'::app_role,'admin'::app_role]))
  WITH CHECK (public.has_any_role(auth.uid(), company_id, VARIADIC ARRAY['owner'::app_role,'admin'::app_role]));

-- 2. message_queue
CREATE TABLE IF NOT EXISTS public.message_queue (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  client_id uuid NOT NULL REFERENCES public.clients(id) ON DELETE CASCADE,
  opportunity_id uuid REFERENCES public.recovery_opportunities(id) ON DELETE SET NULL,
  template_id uuid REFERENCES public.message_templates(id) ON DELETE SET NULL,
  type public.message_type NOT NULL,
  channel public.message_channel NOT NULL DEFAULT 'WHATSAPP',
  priority integer NOT NULL DEFAULT 85,
  offset_days integer NOT NULL DEFAULT 0,
  scheduled_at timestamptz NOT NULL DEFAULT now(),
  rendered_body text NOT NULL,
  status public.message_queue_status NOT NULL DEFAULT 'PENDING',
  sent_at timestamptz,
  converted_at timestamptz,
  recovered_value numeric(12,2) DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (company_id, client_id, opportunity_id, offset_days)
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.message_queue TO authenticated;
GRANT ALL ON public.message_queue TO service_role;
ALTER TABLE public.message_queue ENABLE ROW LEVEL SECURITY;

CREATE POLICY "members read message_queue" ON public.message_queue FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "members update message_queue" ON public.message_queue FOR UPDATE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()))
  WITH CHECK (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "members insert message_queue" ON public.message_queue FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "admins delete message_queue" ON public.message_queue FOR DELETE TO authenticated
  USING (public.has_any_role(auth.uid(), company_id, VARIADIC ARRAY['owner'::app_role,'admin'::app_role]));

CREATE INDEX IF NOT EXISTS idx_mq_company_status ON public.message_queue(company_id, status, scheduled_at);
CREATE INDEX IF NOT EXISTS idx_mq_client ON public.message_queue(client_id);

CREATE TRIGGER trg_mq_updated_at BEFORE UPDATE ON public.message_queue
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- 3. message_logs
CREATE TABLE IF NOT EXISTS public.message_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  queue_id uuid REFERENCES public.message_queue(id) ON DELETE SET NULL,
  client_id uuid NOT NULL REFERENCES public.clients(id) ON DELETE CASCADE,
  template_id uuid REFERENCES public.message_templates(id) ON DELETE SET NULL,
  event public.message_event_type NOT NULL,
  channel public.message_channel NOT NULL DEFAULT 'WHATSAPP',
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT ON public.message_logs TO authenticated;
GRANT ALL ON public.message_logs TO service_role;
ALTER TABLE public.message_logs ENABLE ROW LEVEL SECURITY;

CREATE POLICY "members read logs" ON public.message_logs FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));
CREATE POLICY "members insert logs" ON public.message_logs FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE INDEX IF NOT EXISTS idx_ml_company_event ON public.message_logs(company_id, event, created_at);
CREATE INDEX IF NOT EXISTS idx_ml_template ON public.message_logs(template_id, event);

-- 4. Render function
CREATE OR REPLACE FUNCTION public.mie_render_template(_body text, _client_id uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE
  v_client public.clients;
  v_company public.companies;
  v_first text;
  v_out text := _body;
BEGIN
  SELECT * INTO v_client FROM public.clients WHERE id = _client_id;
  IF v_client.id IS NULL THEN RETURN _body; END IF;
  SELECT * INTO v_company FROM public.companies WHERE id = v_client.company_id;
  v_first := split_part(coalesce(v_client.name,''), ' ', 1);
  v_out := regexp_replace(v_out, '\{\{\s*primeiro_nome\s*\}\}', v_first, 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*cliente\s*\}\}', coalesce(v_client.name,''), 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*nome\s*\}\}', v_first, 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*empresa\s*\}\}', coalesce(v_company.name,''), 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*link_agendamento\s*\}\}',
    'https://beautyflow-homologacao.invalid/agendar/' || coalesce(v_company.slug,''), 'gi');
  RETURN v_out;
END $$;

-- 5. Enqueue from opportunities
CREATE OR REPLACE FUNCTION public.mie_enqueue_from_opportunities(_company_id uuid)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE
  v_count integer := 0;
  v_offsets integer[];
  v_plan text;
  v_limit integer;
  v_used integer;
  v_offset integer;
  r record;
  v_tpl public.message_templates;
  v_type public.message_type;
  v_body text;
  v_sched timestamptz;
BEGIN
  SELECT plan::text INTO v_plan FROM public.companies WHERE id = _company_id;
  v_limit := CASE coalesce(v_plan,'starter')
    WHEN 'basic' THEN 500
    WHEN 'pro' THEN 5000
    WHEN 'growth' THEN 20000
    ELSE 500 END;
  SELECT count(*) INTO v_used FROM public.message_logs
    WHERE company_id = _company_id AND event = 'SENT'
      AND created_at >= date_trunc('month', now());
  IF v_used >= v_limit THEN RETURN 0; END IF;

  FOR r IN
    SELECT ro.* FROM public.recovery_opportunities ro
    WHERE ro.company_id = _company_id AND ro.status IN ('OPEN','IN_CONTACT')
    ORDER BY ro.score DESC NULLS LAST
    LIMIT 500
  LOOP
    v_type := CASE r.classification
      WHEN 'LOST' THEN 'REACTIVATION'::message_type
      WHEN 'AT_RISK' THEN 'RETURN'::message_type
      ELSE 'RETURN'::message_type
    END;
    SELECT * INTO v_tpl FROM public.message_templates
      WHERE company_id = _company_id AND type = v_type AND active = true
      ORDER BY is_default DESC NULLS LAST, updated_at DESC LIMIT 1;
    IF v_tpl.id IS NULL THEN CONTINUE; END IF;
    v_offsets := coalesce(v_tpl.cadence_offsets, ARRAY[-7,-3,0,7]);

    FOREACH v_offset IN ARRAY v_offsets LOOP
      v_sched := (r.expected_return_date + v_offset)::timestamptz + interval '9 hours';
      IF v_sched < now() - interval '2 days' THEN CONTINUE; END IF;
      v_body := public.mie_render_template(v_tpl.body, r.client_id);
      BEGIN
        INSERT INTO public.message_queue
          (company_id, client_id, opportunity_id, template_id, type, channel,
           priority, offset_days, scheduled_at, rendered_body, status)
        VALUES
          (_company_id, r.client_id, r.id, v_tpl.id, v_type, v_tpl.channel,
           CASE v_type WHEN 'COLLECTION' THEN 100 WHEN 'RENEWAL' THEN 95
                       WHEN 'REPURCHASE' THEN 90 WHEN 'REACTIVATION' THEN 80 ELSE 85 END,
           v_offset, v_sched, v_body,
           CASE WHEN v_sched <= now() THEN 'READY' ELSE 'PENDING' END);
        v_count := v_count + 1;
      EXCEPTION WHEN unique_violation THEN
        -- already enqueued
        NULL;
      END;
    END LOOP;
  END LOOP;

  -- promote PENDING → READY when due
  UPDATE public.message_queue SET status = 'READY'
    WHERE company_id = _company_id AND status = 'PENDING' AND scheduled_at <= now();
  RETURN v_count;
END $$;

REVOKE EXECUTE ON FUNCTION public.mie_enqueue_from_opportunities(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mie_enqueue_from_opportunities(uuid) TO authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.mie_render_template(text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mie_render_template(text, uuid) TO authenticated, service_role;

-- 6. Conversion trigger on appointments completed
CREATE OR REPLACE FUNCTION public.mie_handle_conversion()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  IF NEW.status = 'COMPLETED' AND (OLD.status IS DISTINCT FROM 'COMPLETED') THEN
    UPDATE public.message_queue
      SET status = 'CONVERTED', converted_at = now(),
          recovered_value = COALESCE(NEW.price, recovered_value)
      WHERE client_id = NEW.client_id
        AND company_id = NEW.company_id
        AND status IN ('SENT','READY')
        AND sent_at >= now() - interval '30 days';
    INSERT INTO public.message_logs (company_id, client_id, event, channel, metadata)
      SELECT NEW.company_id, NEW.client_id, 'CONVERTED', 'WHATSAPP',
             jsonb_build_object('appointment_id', NEW.id, 'value', NEW.price)
      WHERE EXISTS (
        SELECT 1 FROM public.message_logs ml
        WHERE ml.client_id = NEW.client_id AND ml.company_id = NEW.company_id
          AND ml.event = 'SENT' AND ml.created_at >= now() - interval '30 days'
      );
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_mie_conversion ON public.appointments;
CREATE TRIGGER trg_mie_conversion AFTER UPDATE ON public.appointments
  FOR EACH ROW EXECUTE FUNCTION public.mie_handle_conversion();

-- 7. Seed default templates per existing company (only if no template of that type exists)
INSERT INTO public.message_templates (company_id, name, type, channel, body, variables, is_default, active, cadence_offsets, category)
SELECT c.id, 'Retorno padrão', 'RETURN', 'WHATSAPP',
  'Olá {{primeiro_nome}}! Já está chegando o momento ideal para você voltar à {{empresa}}. Clique para escolher seu horário: {{link_agendamento}}',
  ARRAY['primeiro_nome','empresa','link_agendamento'], true, true, ARRAY[-7,-3,0,7], 'retorno'
FROM public.companies c
WHERE NOT EXISTS (SELECT 1 FROM public.message_templates t WHERE t.company_id = c.id AND t.type = 'RETURN');

INSERT INTO public.message_templates (company_id, name, type, channel, body, variables, is_default, active, cadence_offsets, category)
SELECT c.id, 'Reativação 90 dias', 'REACTIVATION', 'WHATSAPP',
  'Olá {{primeiro_nome}}! Sentimos sua falta na {{empresa}}. Que tal voltar com uma condição especial? {{link_agendamento}}',
  ARRAY['primeiro_nome','empresa','link_agendamento'], true, true, ARRAY[0,7,15], 'reativacao'
FROM public.companies c
WHERE NOT EXISTS (SELECT 1 FROM public.message_templates t WHERE t.company_id = c.id AND t.type = 'REACTIVATION');


-- 20260618153805_bdc9b6fb-5fe5-400e-968a-dd0f33498d4a.sql


-- 1. Drop public anon SELECT on appointments (booking uses v_public_busy_slots view)
DROP POLICY IF EXISTS "public can read appointment slots" ON public.appointments;

-- 2. Companies: drop full-row anon policy, recreate with column-level restriction.
DROP POLICY IF EXISTS "public can view active companies" ON public.companies;
CREATE POLICY "public can view active companies (safe cols)"
  ON public.companies FOR SELECT TO anon
  USING (active = true AND onboarding_completed = true);
REVOKE SELECT ON public.companies FROM anon;
GRANT SELECT (id, name, slug, logo_url, address, city, state, vertical, business_hours, active, onboarding_completed)
  ON public.companies TO anon;

-- 3. Professionals: same approach
DROP POLICY IF EXISTS "public can view active professionals" ON public.professionals;
CREATE POLICY "public can view active professionals (safe cols)"
  ON public.professionals FOR SELECT TO anon
  USING (active = true);
REVOKE SELECT ON public.professionals FROM anon;
GRANT SELECT (id, company_id, name, color, specialty, active) ON public.professionals TO anon;

-- 4. Storage UPDATE policy for imports bucket
DROP POLICY IF EXISTS "imports_bucket_update" ON storage.objects;
CREATE POLICY "imports_bucket_update" ON storage.objects FOR UPDATE TO authenticated
  USING (
    bucket_id = 'imports'
    AND public.has_any_role(auth.uid(), split_part(name,'/',1)::uuid,
        VARIADIC ARRAY['owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role])
  )
  WITH CHECK (
    bucket_id = 'imports'
    AND public.has_any_role(auth.uid(), split_part(name,'/',1)::uuid,
        VARIADIC ARRAY['owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role])
  );

-- 5. Fix function search_path
ALTER FUNCTION public.compute_import_confidence(boolean, boolean, boolean, boolean, boolean) SET search_path = public;


-- 20260618153912_27fe1442-a025-4194-853b-6e8e69f1f535.sql


-- 1. Lock down user_roles writes
DROP POLICY IF EXISTS "user_roles_owner_insert" ON public.user_roles;
DROP POLICY IF EXISTS "user_roles_owner_update" ON public.user_roles;
DROP POLICY IF EXISTS "user_roles_owner_delete" ON public.user_roles;
-- (only the existing select policy "users view roles in own company" remains for authenticated reads)

-- 2. SECURITY DEFINER RPC for controlled role assignment
CREATE OR REPLACE FUNCTION public.assign_user_role(
  _target_user uuid,
  _company_id uuid,
  _role public.app_role
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_caller uuid := auth.uid();
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not authenticated';
  END IF;
  IF NOT public.has_role(v_caller, _company_id, 'owner'::public.app_role) THEN
    RAISE EXCEPTION 'only company owners can assign roles';
  END IF;
  IF _target_user = v_caller THEN
    RAISE EXCEPTION 'cannot change your own role';
  END IF;
  IF _role = 'owner'::public.app_role THEN
    RAISE EXCEPTION 'owner role can only be set during company creation';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = _target_user AND company_id = _company_id
  ) THEN
    RAISE EXCEPTION 'target user is not a member of this company';
  END IF;

  INSERT INTO public.user_roles(user_id, company_id, role)
  VALUES (_target_user, _company_id, _role)
  ON CONFLICT (user_id, company_id, role) DO NOTHING;
END $$;

REVOKE EXECUTE ON FUNCTION public.assign_user_role(uuid, uuid, public.app_role) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.assign_user_role(uuid, uuid, public.app_role) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.revoke_user_role(
  _target_user uuid,
  _company_id uuid,
  _role public.app_role
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_caller uuid := auth.uid();
BEGIN
  IF v_caller IS NULL THEN
    RAISE EXCEPTION 'not authenticated';
  END IF;
  IF NOT public.has_role(v_caller, _company_id, 'owner'::public.app_role) THEN
    RAISE EXCEPTION 'only company owners can revoke roles';
  END IF;
  IF _target_user = v_caller THEN
    RAISE EXCEPTION 'cannot change your own role';
  END IF;
  IF _role = 'owner'::public.app_role THEN
    RAISE EXCEPTION 'owner role cannot be revoked via this function';
  END IF;
  DELETE FROM public.user_roles
   WHERE user_id = _target_user AND company_id = _company_id AND role = _role;
END $$;

REVOKE EXECUTE ON FUNCTION public.revoke_user_role(uuid, uuid, public.app_role) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.revoke_user_role(uuid, uuid, public.app_role) TO authenticated, service_role;

-- 3. Revoke EXECUTE from PUBLIC and anon on all SECURITY DEFINER functions in public schema
DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) AS args
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.prosecdef = true
  LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %I.%I(%s) FROM PUBLIC, anon', r.nspname, r.proname, r.args);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %I.%I(%s) TO authenticated, service_role', r.nspname, r.proname, r.args);
  END LOOP;
END $$;


-- 20260618155729_2e01bdae-7999-4df7-9cfc-9c71a4b660f8.sql


-- 1) Bookable-company guard (SECURITY DEFINER, safe for anon WITH CHECK)
CREATE OR REPLACE FUNCTION public.is_company_bookable(_company_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.companies
     WHERE id = _company_id
       AND active = true
       AND onboarding_completed = true
  );
$$;
REVOKE EXECUTE ON FUNCTION public.is_company_bookable(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_company_bookable(uuid) TO anon, authenticated, service_role;

-- 2) Tighten anon INSERT on appointments
DROP POLICY IF EXISTS "public can create online appointments" ON public.appointments;
CREATE POLICY "public can create online appointments"
ON public.appointments
FOR INSERT TO anon
WITH CHECK (
  source = 'ONLINE'::appointment_source
  AND company_id IS NOT NULL
  AND public.is_company_bookable(company_id)
  AND EXISTS (SELECT 1 FROM public.clients c WHERE c.id = client_id AND c.company_id = appointments.company_id)
  AND EXISTS (SELECT 1 FROM public.services s WHERE s.id = service_id AND s.company_id = appointments.company_id)
  AND (professional_id IS NULL OR EXISTS (
    SELECT 1 FROM public.professionals p WHERE p.id = professional_id AND p.company_id = appointments.company_id AND p.active = true
  ))
);

-- 3) Tighten anon INSERT on clients
DROP POLICY IF EXISTS "public can create clients via booking" ON public.clients;
CREATE POLICY "public can create clients via booking"
ON public.clients
FOR INSERT TO anon
WITH CHECK (
  company_id IS NOT NULL
  AND public.is_company_bookable(company_id)
  AND length(COALESCE(name, '')) >= 2
  AND length(COALESCE(phone, '')) >= 8
);

-- 4) companies: restrict anon SELECT to safe columns only
REVOKE SELECT ON public.companies FROM anon;
GRANT SELECT (
  id, name, slug, logo_url, address, city, state, vertical, business_hours, active, onboarding_completed
) ON public.companies TO anon;

-- 5) professionals: restrict anon SELECT to safe columns only
REVOKE SELECT ON public.professionals FROM anon;
GRANT SELECT (
  id, company_id, name, color, specialty, active
) ON public.professionals TO anon;

-- 6) invitations: hide tokens from regular company members; only owner/admin can read full rows
DROP POLICY IF EXISTS "invitations select same company" ON public.invitations;
CREATE POLICY "invitations select owner admin"
ON public.invitations
FOR SELECT TO authenticated
USING (
  company_id = public.get_user_company(auth.uid())
  AND public.has_any_role(auth.uid(), company_id, VARIADIC ARRAY['owner'::app_role, 'admin'::app_role])
);


-- 20260618160846_866c4f7a-9fa8-4f0f-b6a8-1663bae0d4f6.sql

DROP POLICY IF EXISTS "public can view active professionals (safe cols)" ON public.professionals;
CREATE POLICY "public can view active professionals (safe cols)"
ON public.professionals FOR SELECT TO anon
USING (active = true AND public.is_company_bookable(company_id));

DROP POLICY IF EXISTS "public can view active services" ON public.services;
CREATE POLICY "public can view active services"
ON public.services FOR SELECT TO anon
USING (active = true AND kind = 'SERVICE'::offering_kind AND public.is_company_bookable(company_id));

-- 20260619132912_88fbf959-70e1-4417-97e8-d50e2c341143.sql


-- 1) Cross-tenant guards on SECURITY DEFINER RPCs
CREATE OR REPLACE FUNCTION public.enqueue_job(_company_id uuid, _type text, _payload jsonb DEFAULT '{}'::jsonb, _priority integer DEFAULT 5, _scheduled_at timestamp with time zone DEFAULT now())
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_id UUID;
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated';
  END IF;
  IF NOT (public.has_any_role(v_uid, _company_id, 'owner'::public.app_role, 'admin'::public.app_role, 'employee'::public.app_role)
          OR public.is_platform_admin(v_uid)) THEN
    RAISE EXCEPTION 'not a member of this company';
  END IF;
  IF _type NOT IN ('noop','recovery.refresh','returns.refresh','import.commit','campaign.record','import.parse','import.apply_row') THEN
    RAISE EXCEPTION 'job type not allowed';
  END IF;
  INSERT INTO public.jobs (company_id, type, payload, priority, scheduled_at, created_by)
  VALUES (_company_id, _type, COALESCE(_payload, '{}'::jsonb), _priority, _scheduled_at, v_uid)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.learn_pattern(_company_id uuid, _type import_pattern_type, _value text, _entity_type text DEFAULT NULL::text, _entity_id uuid DEFAULT NULL::uuid, _label text DEFAULT NULL::text, _delta integer DEFAULT 1)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_id UUID; v_hits INT; v_conf INT; v_auto BOOLEAN;
  v_norm TEXT := lower(btrim(_value));
  v_zero UUID := '00000000-0000-0000-0000-000000000000'::uuid;
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated';
  END IF;
  IF NOT (public.has_any_role(v_uid, _company_id, 'owner'::public.app_role, 'admin'::public.app_role, 'employee'::public.app_role)
          OR public.is_platform_admin(v_uid)) THEN
    RAISE EXCEPTION 'not a member of this company';
  END IF;

  SELECT id INTO v_id FROM public.import_knowledge_base
   WHERE company_id = _company_id AND pattern_type = _type AND pattern_value = v_norm
     AND COALESCE(mapped_entity_id, v_zero) = COALESCE(_entity_id, v_zero)
   LIMIT 1;

  IF v_id IS NULL THEN
    INSERT INTO public.import_knowledge_base
      (company_id, pattern_type, pattern_value, mapped_entity_type, mapped_entity_id, mapped_label, confidence, hits)
    VALUES (_company_id, _type, v_norm, _entity_type, _entity_id, _label,
            LEAST(99, GREATEST(0, 50 + _delta * 5)), GREATEST(1, _delta))
    RETURNING id, hits, confidence INTO v_id, v_hits, v_conf;
  ELSE
    UPDATE public.import_knowledge_base
       SET hits = hits + GREATEST(1, _delta),
           confidence = LEAST(99, GREATEST(0, confidence + CASE WHEN _delta > 0 THEN 2 ELSE -5 END)),
           corrections = corrections + CASE WHEN _delta < 0 THEN 1 ELSE 0 END,
           last_used_at = now()
     WHERE id = v_id
     RETURNING hits, confidence INTO v_hits, v_conf;
  END IF;

  v_auto := v_hits >= 500 OR (v_hits >= 100 AND v_conf >= 90);
  UPDATE public.import_knowledge_base SET auto_approved = v_auto WHERE id = v_id;
  RETURN v_id;
END; $function$;

CREATE OR REPLACE FUNCTION public.mie_enqueue_from_opportunities(_company_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_count integer := 0;
  v_offsets integer[];
  v_plan text;
  v_limit integer;
  v_used integer;
  v_offset integer;
  r record;
  v_tpl public.message_templates;
  v_type public.message_type;
  v_body text;
  v_sched timestamptz;
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated';
  END IF;
  IF NOT (public.has_any_role(v_uid, _company_id, 'owner'::public.app_role, 'admin'::public.app_role)
          OR public.is_platform_admin(v_uid)) THEN
    RAISE EXCEPTION 'not authorized for this company';
  END IF;

  SELECT plan::text INTO v_plan FROM public.companies WHERE id = _company_id;
  v_limit := CASE coalesce(v_plan,'starter')
    WHEN 'basic' THEN 500
    WHEN 'pro' THEN 5000
    WHEN 'growth' THEN 20000
    ELSE 500 END;
  SELECT count(*) INTO v_used FROM public.message_logs
    WHERE company_id = _company_id AND event = 'SENT'
      AND created_at >= date_trunc('month', now());
  IF v_used >= v_limit THEN RETURN 0; END IF;

  FOR r IN
    SELECT ro.* FROM public.recovery_opportunities ro
    WHERE ro.company_id = _company_id AND ro.status IN ('OPEN','IN_CONTACT')
    ORDER BY ro.score DESC NULLS LAST
    LIMIT 500
  LOOP
    v_type := CASE r.classification
      WHEN 'LOST' THEN 'REACTIVATION'::message_type
      WHEN 'AT_RISK' THEN 'RETURN'::message_type
      ELSE 'RETURN'::message_type
    END;
    SELECT * INTO v_tpl FROM public.message_templates
      WHERE company_id = _company_id AND type = v_type AND active = true
      ORDER BY is_default DESC NULLS LAST, updated_at DESC LIMIT 1;
    IF v_tpl.id IS NULL THEN CONTINUE; END IF;
    v_offsets := coalesce(v_tpl.cadence_offsets, ARRAY[-7,-3,0,7]);

    FOREACH v_offset IN ARRAY v_offsets LOOP
      v_sched := (r.expected_return_date + v_offset)::timestamptz + interval '9 hours';
      IF v_sched < now() - interval '2 days' THEN CONTINUE; END IF;
      v_body := public.mie_render_template(v_tpl.body, r.client_id);
      BEGIN
        INSERT INTO public.message_queue
          (company_id, client_id, opportunity_id, template_id, type, channel,
           priority, offset_days, scheduled_at, rendered_body, status)
        VALUES
          (_company_id, r.client_id, r.id, v_tpl.id, v_type, v_tpl.channel,
           CASE v_type WHEN 'COLLECTION' THEN 100 WHEN 'RENEWAL' THEN 95
                       WHEN 'REPURCHASE' THEN 90 WHEN 'REACTIVATION' THEN 80 ELSE 85 END,
           v_offset, v_sched, v_body,
           CASE WHEN v_sched <= now() THEN 'READY' ELSE 'PENDING' END);
        v_count := v_count + 1;
      EXCEPTION WHEN unique_violation THEN
        NULL;
      END;
    END LOOP;
  END LOOP;

  UPDATE public.message_queue SET status = 'READY'
    WHERE company_id = _company_id AND status = 'PENDING' AND scheduled_at <= now();
  RETURN v_count;
END $function$;

CREATE OR REPLACE FUNCTION public.mie_render_template(_body text, _client_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_client public.clients;
  v_company public.companies;
  v_first text;
  v_out text := _body;
  v_uid UUID := auth.uid();
BEGIN
  SELECT * INTO v_client FROM public.clients WHERE id = _client_id;
  IF v_client.id IS NULL THEN RETURN _body; END IF;
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated';
  END IF;
  IF v_client.company_id IS DISTINCT FROM public.get_user_company(v_uid)
     AND NOT public.is_platform_admin(v_uid) THEN
    RAISE EXCEPTION 'access denied';
  END IF;
  SELECT * INTO v_company FROM public.companies WHERE id = v_client.company_id;
  v_first := split_part(coalesce(v_client.name,''), ' ', 1);
  v_out := regexp_replace(v_out, '\{\{\s*primeiro_nome\s*\}\}', v_first, 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*cliente\s*\}\}', coalesce(v_client.name,''), 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*nome\s*\}\}', v_first, 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*empresa\s*\}\}', coalesce(v_company.name,''), 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*link_agendamento\s*\}\}',
    'https://beautyflow-homologacao.invalid/agendar/' || coalesce(v_company.slug,''), 'gi');
  RETURN v_out;
END $function$;

-- 2) Anonymous column-level access for companies (safe cols only)
REVOKE SELECT ON public.companies FROM anon;
GRANT SELECT (id, name, slug, logo_url, address, city, state, vertical, business_hours, active, onboarding_completed)
  ON public.companies TO anon;

-- 3) Anonymous column-level access for professionals (safe cols only)
REVOKE SELECT ON public.professionals FROM anon;
GRANT SELECT (id, company_id, name, color, specialty, active)
  ON public.professionals TO anon;

-- 4) Scope user_roles SELECT to the caller's current company
DROP POLICY IF EXISTS "users view roles in own company" ON public.user_roles;
CREATE POLICY "users view roles in own company"
ON public.user_roles
FOR SELECT
TO authenticated
USING (
  company_id = public.get_user_company(auth.uid())
  AND (
    user_id = auth.uid()
    OR public.has_any_role(auth.uid(), company_id, 'owner'::public.app_role, 'admin'::public.app_role)
  )
);


-- 20260619182144_1fc5efd5-65f9-401f-92c8-c8fac214b718.sql

REVOKE SELECT ON public.invitations FROM authenticated;
GRANT SELECT (
  id,
  company_id,
  email,
  role,
  status,
  invited_by,
  expires_at,
  accepted_at,
  created_at,
  updated_at
) ON public.invitations TO authenticated;
GRANT ALL ON public.invitations TO service_role;

-- 20260620020158_add_phone2_to_clients.sql

-- Adicionar coluna phone2 na tabela clients e client_phone2 na tabela import_rows
ALTER TABLE public.clients
  ADD COLUMN IF NOT EXISTS phone2 TEXT;

ALTER TABLE public.import_rows
  ADD COLUMN IF NOT EXISTS client_phone2 TEXT;


-- 20260620143500_auto_professional_users.sql

-- 1) Backfill existing users in user_roles into professionals if they don't exist
INSERT INTO public.professionals (company_id, user_id, name, email, active)
SELECT ur.company_id, ur.user_id, p.name, p.email, true
FROM public.user_roles ur
JOIN public.profiles p ON p.id = ur.user_id
LEFT JOIN public.professionals pr ON pr.user_id = ur.user_id
WHERE pr.id IS NULL;

-- 2) Create the function to auto-create professional records for new user roles
CREATE OR REPLACE FUNCTION public.handle_user_role_professional()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.professionals WHERE user_id = NEW.user_id) THEN
    INSERT INTO public.professionals (company_id, user_id, name, email, active)
    SELECT NEW.company_id, NEW.user_id, p.name, p.email, true
    FROM public.profiles p
    WHERE p.id = NEW.user_id;
  END IF;
  RETURN NEW;
END;
$$;

-- 3) Create the trigger on user_roles
CREATE OR REPLACE TRIGGER trg_user_role_professional
  AFTER INSERT ON public.user_roles
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_user_role_professional();


-- 20260620150000_add_permissions_to_user_roles.sql

-- Add permissions JSONB column to user_roles
ALTER TABLE public.user_roles ADD COLUMN IF NOT EXISTS permissions JSONB NOT NULL DEFAULT '{}'::jsonb;


-- 20260620180000_ensure_scheduling_link_in_templates.sql

CREATE OR REPLACE FUNCTION public.mie_render_template(_body text, _client_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_client public.clients;
  v_company public.companies;
  v_first text;
  v_out text;
  v_uid UUID := auth.uid();
BEGIN
  SELECT * INTO v_client FROM public.clients WHERE id = _client_id;
  IF v_client.id IS NULL THEN RETURN _body; END IF;
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated';
  END IF;
  IF v_client.company_id IS DISTINCT FROM public.get_user_company(v_uid)
     AND NOT public.is_platform_admin(v_uid) THEN
    RAISE EXCEPTION 'access denied';
  END IF;
  SELECT * INTO v_company FROM public.companies WHERE id = v_client.company_id;

  v_out := _body;
  IF v_out NOT ILIKE '%{{%link_agendamento%}}%' THEN
    v_out := rtrim(v_out) || E'\n\nAgende seu horário aqui: {{link_agendamento}}';
  END IF;

  v_first := split_part(coalesce(v_client.name,''), ' ', 1);
  v_out := regexp_replace(v_out, '\{\{\s*primeiro_nome\s*\}\}', v_first, 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*cliente\s*\}\}', coalesce(v_client.name,''), 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*nome\s*\}\}', v_first, 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*empresa\s*\}\}', coalesce(v_company.name,''), 'gi');
  v_out := regexp_replace(v_out, '\{\{\s*link_agendamento\s*\}\}',
    'https://beautyflow-homologacao.invalid/agendar/' || coalesce(v_company.slug,''), 'gi');
  RETURN v_out;
END $function$;


-- 20260620182000_company_slug_trigger.sql

CREATE OR REPLACE FUNCTION public.handle_company_slug()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  base text;
  candidate text;
  n int;
BEGIN
  IF NEW.slug IS NULL OR NEW.slug = '' THEN
    base := COALESCE(NULLIF(public.slugify(NEW.name), ''), 'empresa');
    candidate := base;
    n := 1;
    WHILE EXISTS (SELECT 1 FROM public.companies WHERE slug = candidate) LOOP
      n := n + 1;
      candidate := base || '-' || n;
    END LOOP;
    NEW.slug := candidate;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_companies_slug ON public.companies;
CREATE TRIGGER trg_companies_slug
BEFORE INSERT ON public.companies
FOR EACH ROW
EXECUTE FUNCTION public.handle_company_slug();


-- 20260620183000_fix_mie_enqueue_status_type.sql

CREATE OR REPLACE FUNCTION public.mie_enqueue_from_opportunities(_company_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_count integer := 0;
  v_offsets integer[];
  v_plan text;
  v_limit integer;
  v_used integer;
  v_offset integer;
  r record;
  v_tpl public.message_templates;
  v_type public.message_type;
  v_body text;
  v_sched timestamptz;
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated';
  END IF;
  IF NOT (public.has_any_role(v_uid, _company_id, 'owner'::public.app_role, 'admin'::public.app_role)
          OR public.is_platform_admin(v_uid)) THEN
    RAISE EXCEPTION 'not authorized for this company';
  END IF;

  SELECT plan::text INTO v_plan FROM public.companies WHERE id = _company_id;
  v_limit := CASE coalesce(v_plan,'starter')
    WHEN 'basic' THEN 500
    WHEN 'pro' THEN 5000
    WHEN 'growth' THEN 20000
    ELSE 500 END;
  SELECT count(*) INTO v_used FROM public.message_logs
    WHERE company_id = _company_id AND event = 'SENT'
      AND created_at >= date_trunc('month', now());
  IF v_used >= v_limit THEN RETURN 0; END IF;

  FOR r IN
    SELECT ro.* FROM public.recovery_opportunities ro
    WHERE ro.company_id = _company_id AND ro.status IN ('OPEN','IN_CONTACT')
    ORDER BY ro.score DESC NULLS LAST
    LIMIT 500
  LOOP
    v_type := CASE r.classification
      WHEN 'LOST' THEN 'REACTIVATION'::message_type
      WHEN 'AT_RISK' THEN 'RETURN'::message_type
      ELSE 'RETURN'::message_type
    END;
    SELECT * INTO v_tpl FROM public.message_templates
      WHERE company_id = _company_id AND type = v_type AND active = true
      ORDER BY is_default DESC NULLS LAST, updated_at DESC LIMIT 1;
    IF v_tpl.id IS NULL THEN CONTINUE; END IF;
    v_offsets := coalesce(v_tpl.cadence_offsets, ARRAY[-7,-3,0,7]);

    FOREACH v_offset IN ARRAY v_offsets LOOP
      v_sched := (r.expected_return_date + v_offset)::timestamptz + interval '9 hours';
      IF v_sched < now() - interval '2 days' THEN CONTINUE; END IF;
      v_body := public.mie_render_template(v_tpl.body, r.client_id);
      BEGIN
        INSERT INTO public.message_queue
          (company_id, client_id, opportunity_id, template_id, type, channel,
           priority, offset_days, scheduled_at, rendered_body, status)
        VALUES
          (_company_id, r.client_id, r.id, v_tpl.id, v_type, v_tpl.channel,
           CASE v_type WHEN 'COLLECTION' THEN 100 WHEN 'RENEWAL' THEN 95
                       WHEN 'REPURCHASE' THEN 90 WHEN 'REACTIVATION' THEN 80 ELSE 85 END,
           v_offset, v_sched, v_body,
           CASE WHEN v_sched <= now() THEN 'READY'::public.message_queue_status ELSE 'PENDING'::public.message_queue_status END);
        v_count := v_count + 1;
      EXCEPTION WHEN unique_violation THEN
        NULL;
      END;
    END LOOP;
  END LOOP;

  UPDATE public.message_queue SET status = 'READY'::public.message_queue_status
    WHERE company_id = _company_id AND status = 'PENDING'::public.message_queue_status AND scheduled_at <= now();
  RETURN v_count;
END $function$;


-- 20260620185000_create_online_booking_rpc.sql

-- Create online booking RPC function accepting a single jsonb parameter
CREATE OR REPLACE FUNCTION public.create_online_booking(p_data jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_company_id uuid;
  v_client_name text;
  v_client_phone text;
  v_client_email text;
  v_service_ids uuid[];
  v_professional_id uuid;
  v_start_time timestamptz;
  v_notes text;

  v_client_id uuid;
  v_service_id uuid;
  v_service_price numeric(12,2);
  v_service_duration int;
  v_current_start timestamptz;
  v_current_end timestamptz;
  v_phone_norm text;
  v_created_appointments jsonb := '[]'::jsonb;
  v_appt_id uuid;
  v_service_id_text text;
BEGIN
  -- Unpack JSON parameters
  v_company_id := (p_data->>'p_company_id')::uuid;
  v_client_name := p_data->>'p_client_name';
  v_client_phone := p_data->>'p_client_phone';
  v_client_email := p_data->>'p_client_email';
  v_professional_id := (p_data->>'p_professional_id')::uuid;
  v_start_time := (p_data->>'p_start_time')::timestamptz;
  v_notes := p_data->>'p_notes';

  -- Convert JSON array of strings to UUID array
  IF p_data->'p_service_ids' IS NOT NULL AND jsonb_array_length(p_data->'p_service_ids') > 0 THEN
    FOR v_service_id_text IN SELECT jsonb_array_elements_text(p_data->'p_service_ids') LOOP
      v_service_ids := array_append(v_service_ids, v_service_id_text::uuid);
    END LOOP;
  END IF;

  -- 1) Validate company is bookable
  IF NOT public.is_company_bookable(v_company_id) THEN
    RAISE EXCEPTION 'Empresa não está ativa ou não concluiu a configuração inicial.';
  END IF;

  -- 2) Validate inputs
  IF length(COALESCE(v_client_name, '')) < 2 THEN
    RAISE EXCEPTION 'Nome muito curto.';
  END IF;

  IF length(COALESCE(v_client_phone, '')) < 8 THEN
    RAISE EXCEPTION 'Telefone inválido.';
  END IF;

  IF array_length(v_service_ids, 1) IS NULL OR array_length(v_service_ids, 1) = 0 THEN
    RAISE EXCEPTION 'Selecione pelo menos um serviço.';
  END IF;

  -- Normalize phone
  v_phone_norm := public.normalize_phone(v_client_phone);

  -- 3) Find or create client
  SELECT id INTO v_client_id
    FROM public.clients
   WHERE company_id = v_company_id
     AND (
       phone_api = v_phone_norm
       OR phone = v_client_phone
       OR phone = v_phone_norm
       OR phone_original = v_client_phone
     )
   LIMIT 1;

  IF v_client_id IS NULL THEN
    INSERT INTO public.clients (company_id, name, phone, email, status)
    VALUES (v_company_id, trim(v_client_name), v_client_phone, NULLIF(trim(v_client_email), ''), 'ACTIVE')
    RETURNING id INTO v_client_id;
  ELSE
    -- Update client info if provided (name, email)
    UPDATE public.clients
       SET name = COALESCE(trim(v_client_name), name),
           email = COALESCE(NULLIF(trim(v_client_email), ''), email)
     WHERE id = v_client_id;
  END IF;

  -- 4) Create appointments sequentially
  v_current_start := v_start_time;

  FOREACH v_service_id IN ARRAY v_service_ids LOOP
    -- Fetch service details
    SELECT price, duration_minutes INTO v_service_price, v_service_duration
      FROM public.services
     WHERE id = v_service_id AND company_id = v_company_id AND active = true;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Serviço não encontrado ou inativo.';
    END IF;

    -- Calculate end time
    v_current_end := v_current_start + (v_service_duration * interval '1 minute');

    -- Insert appointment
    INSERT INTO public.appointments (
      company_id,
      client_id,
      service_id,
      professional_id,
      start_datetime,
      end_datetime,
      price,
      status,
      source,
      notes
    ) VALUES (
      v_company_id,
      v_client_id,
      v_service_id,
      v_professional_id,
      v_current_start,
      v_current_end,
      v_service_price,
      'SCHEDULED',
      'ONLINE',
      NULLIF(trim(v_notes), '')
    )
    RETURNING id INTO v_appt_id;

    -- Append to return array
    v_created_appointments := v_created_appointments || jsonb_build_object(
      'id', v_appt_id,
      'service_id', v_service_id,
      'start', v_current_start,
      'end', v_current_end
    );

    -- Next appointment starts when this one ends
    v_current_start := v_current_end;
  END LOOP;

  RETURN jsonb_build_object(
    'client_id', v_client_id,
    'appointments', v_created_appointments
  );
END;
$$;

-- Revoke from public, grant to specific roles
REVOKE EXECUTE ON FUNCTION public.create_online_booking(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_online_booking(jsonb) TO anon, authenticated, service_role;


-- 20260620185500_backfill_company_slugs.sql

-- Update trigger to run on both INSERT and UPDATE
DROP TRIGGER IF EXISTS trg_companies_slug ON public.companies;
CREATE TRIGGER trg_companies_slug
  BEFORE INSERT OR UPDATE
  ON public.companies
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_company_slug();

-- Backfill slugs for any existing companies that have null or empty slugs
UPDATE public.companies
   SET slug = COALESCE(NULLIF(public.slugify(name), ''), 'empresa')
 WHERE slug IS NULL OR slug = '';

-- Resolve any potential duplicates that might have bypassed handle_company_slug
DO $$
DECLARE
  r record;
  v_candidate text;
  v_n int;
BEGIN
  FOR r IN
    SELECT id, name, slug, ROW_NUMBER() OVER(PARTITION BY slug ORDER BY created_at) as rn
      FROM public.companies
     WHERE slug IS NOT NULL AND slug <> ''
  LOOP
    IF r.rn > 1 THEN
      v_n := r.rn;
      v_candidate := r.slug || '-' || v_n;
      WHILE EXISTS (SELECT 1 FROM public.companies WHERE slug = v_candidate AND id <> r.id) LOOP
        v_n := v_n + 1;
        v_candidate := r.slug || '-' || v_n;
      END LOOP;
      UPDATE public.companies SET slug = v_candidate WHERE id = r.id;
    END IF;
  END LOOP;
END $$;


-- 20260621190826_e1349c4b-c508-44a7-8ae2-8ce38983573c.sql

ALTER TABLE public.clients ADD COLUMN IF NOT EXISTS phone2 text;
ALTER TABLE public.user_roles ADD COLUMN IF NOT EXISTS permissions jsonb NOT NULL DEFAULT '{}'::jsonb;

-- 20260621191237_2c30127c-64fa-4a0d-9edc-4e40a8c94f38.sql

-- Companies: restrict anon to safe columns only
REVOKE SELECT ON public.companies FROM anon;
GRANT SELECT (
  id, name, slug, logo_url, address, city, state, vertical,
  business_hours, active, onboarding_completed
) ON public.companies TO anon;

-- Professionals: restrict anon to safe columns only
REVOKE SELECT ON public.professionals FROM anon;
GRANT SELECT (
  id, company_id, name, color, specialty, active
) ON public.professionals TO anon;

-- 20260621221600_fix_v_public_busy_slots.sql

-- Recreate public busy slots view without security_invoker = true
-- This allows anon to query occupied start/end times without having SELECT permission on appointments
DROP VIEW IF EXISTS public.v_public_busy_slots;

CREATE OR REPLACE VIEW public.v_public_busy_slots AS
SELECT company_id, professional_id, start_datetime, end_datetime
FROM public.appointments
WHERE status IN ('SCHEDULED', 'CONFIRMED', 'COMPLETED');

GRANT SELECT ON public.v_public_busy_slots TO anon, authenticated;


-- 20260621222500_fix_null_slugs.sql

-- Fix any null or empty slugs by triggering the BEFORE INSERT OR UPDATE trigger 'trg_companies_slug'
UPDATE public.companies
   SET updated_at = now()
 WHERE slug IS NULL OR slug = '';


-- 20260621223500_add_get_public_busy_slots_rpc.sql

-- Create get_public_busy_slots RPC function that runs with SECURITY DEFINER
-- to allow anonymous visitors to retrieve busy slots without direct SELECT permissions on appointments table.
CREATE OR REPLACE FUNCTION public.get_public_busy_slots(
  p_company_id uuid,
  p_from timestamptz,
  p_to timestamptz,
  p_professional_id uuid DEFAULT NULL
)
RETURNS TABLE (
  start_datetime timestamptz,
  end_datetime timestamptz,
  professional_id uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN QUERY
  SELECT a.start_datetime, a.end_datetime, a.professional_id
  FROM public.appointments a
  WHERE a.company_id = p_company_id
    AND a.status IN ('SCHEDULED', 'CONFIRMED', 'COMPLETED')
    AND a.start_datetime >= p_from
    AND a.start_datetime < p_to
    AND (p_professional_id IS NULL OR a.professional_id = p_professional_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_public_busy_slots(uuid, timestamptz, timestamptz, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_busy_slots(uuid, timestamptz, timestamptz, uuid) TO anon, authenticated, service_role;


-- 20260622004000_add_exclude_overlapping_appointments.sql

-- Enable btree_gist extension to allow mixing scalar columns (UUID) and range types in exclusion constraint
CREATE EXTENSION IF NOT EXISTS btree_gist;

-- Clean up any existing overlapping appointments to ensure the constraint can be successfully created
DELETE FROM public.appointments a1
USING public.appointments a2
WHERE a1.company_id = a2.company_id
  AND a1.professional_id = a2.professional_id
  AND a1.status IN ('SCHEDULED', 'CONFIRMED', 'COMPLETED')
  AND a2.status IN ('SCHEDULED', 'CONFIRMED', 'COMPLETED')
  AND a1.id > a2.id
  AND a1.start_datetime < a2.end_datetime
  AND a1.end_datetime > a2.start_datetime;

-- Add exclusion constraint to prevent overlapping appointments for the same professional
ALTER TABLE public.appointments
  DROP CONSTRAINT IF EXISTS exclude_overlapping_appointments;

ALTER TABLE public.appointments
  ADD CONSTRAINT exclude_overlapping_appointments
  EXCLUDE USING gist (
    professional_id WITH =,
    tstzrange(start_datetime, end_datetime) WITH &&
  )
  WHERE (status IN ('SCHEDULED', 'CONFIRMED', 'COMPLETED'));

-- Update create_online_booking function to add overlap validation check before insert
CREATE OR REPLACE FUNCTION public.create_online_booking(p_data jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_company_id uuid;
  v_client_name text;
  v_client_phone text;
  v_client_email text;
  v_service_ids uuid[];
  v_professional_id uuid;
  v_start_time timestamptz;
  v_notes text;

  v_client_id uuid;
  v_service_id uuid;
  v_service_price numeric(12,2);
  v_service_duration int;
  v_current_start timestamptz;
  v_current_end timestamptz;
  v_phone_norm text;
  v_created_appointments jsonb := '[]'::jsonb;
  v_appt_id uuid;
  v_service_id_text text;
BEGIN
  -- Unpack JSON parameters
  v_company_id := (p_data->>'p_company_id')::uuid;
  v_client_name := p_data->>'p_client_name';
  v_client_phone := p_data->>'p_client_phone';
  v_client_email := p_data->>'p_client_email';
  v_professional_id := (p_data->>'p_professional_id')::uuid;
  v_start_time := (p_data->>'p_start_time')::timestamptz;
  v_notes := p_data->>'p_notes';

  -- Convert JSON array of strings to UUID array
  IF p_data->'p_service_ids' IS NOT NULL AND jsonb_array_length(p_data->'p_service_ids') > 0 THEN
    FOR v_service_id_text IN SELECT jsonb_array_elements_text(p_data->'p_service_ids') LOOP
      v_service_ids := array_append(v_service_ids, v_service_id_text::uuid);
    END LOOP;
  END IF;

  -- 1) Validate company is bookable
  IF NOT public.is_company_bookable(v_company_id) THEN
    RAISE EXCEPTION 'Empresa não está ativa ou não concluiu a configuração inicial.';
  END IF;

  -- 2) Validate inputs
  IF length(COALESCE(v_client_name, '')) < 2 THEN
    RAISE EXCEPTION 'Nome muito curto.';
  END IF;

  IF length(COALESCE(v_client_phone, '')) < 8 THEN
    RAISE EXCEPTION 'Telefone inválido.';
  END IF;

  IF array_length(v_service_ids, 1) IS NULL OR array_length(v_service_ids, 1) = 0 THEN
    RAISE EXCEPTION 'Selecione pelo menos um serviço.';
  END IF;

  -- Normalize phone
  v_phone_norm := public.normalize_phone(v_client_phone);

  -- 3) Find or create client
  SELECT id INTO v_client_id
    FROM public.clients
   WHERE company_id = v_company_id
     AND (
       phone_api = v_phone_norm
       OR phone = v_client_phone
       OR phone = v_phone_norm
       OR phone_original = v_client_phone
     )
   LIMIT 1;

  IF v_client_id IS NULL THEN
    INSERT INTO public.clients (company_id, name, phone, email, status)
    VALUES (v_company_id, trim(v_client_name), v_client_phone, NULLIF(trim(v_client_email), ''), 'ACTIVE')
    RETURNING id INTO v_client_id;
  ELSE
    -- Update client info if provided (name, email)
    UPDATE public.clients
       SET name = COALESCE(trim(v_client_name), name),
           email = COALESCE(NULLIF(trim(v_client_email), ''), email)
     WHERE id = v_client_id;
  END IF;

  -- 4) Create appointments sequentially
  v_current_start := v_start_time;

  FOREACH v_service_id IN ARRAY v_service_ids LOOP
    -- Fetch service details
    SELECT price, duration_minutes INTO v_service_price, v_service_duration
      FROM public.services
     WHERE id = v_service_id AND company_id = v_company_id AND active = true;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Serviço não encontrado ou inativo.';
    END IF;

    -- Calculate end time
    v_current_end := v_current_start + (v_service_duration * interval '1 minute');

    -- Check if professional is already booked for this slot
    IF v_professional_id IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.appointments
      WHERE company_id = v_company_id
        AND professional_id = v_professional_id
        AND status IN ('SCHEDULED', 'CONFIRMED', 'COMPLETED')
        AND start_datetime < v_current_end
        AND end_datetime > v_current_start
    ) THEN
      RAISE EXCEPTION 'O profissional selecionado já possui um agendamento neste horário.';
    END IF;

    -- Insert appointment
    INSERT INTO public.appointments (
      company_id,
      client_id,
      service_id,
      professional_id,
      start_datetime,
      end_datetime,
      price,
      status,
      source,
      notes
    ) VALUES (
      v_company_id,
      v_client_id,
      v_service_id,
      v_professional_id,
      v_current_start,
      v_current_end,
      v_service_price,
      'SCHEDULED',
      'ONLINE',
      NULLIF(trim(v_notes), '')
    )
    RETURNING id INTO v_appt_id;

    -- Append to return array
    v_created_appointments := v_created_appointments || jsonb_build_object(
      'id', v_appt_id,
      'service_id', v_service_id,
      'start', v_current_start,
      'end', v_current_end
    );

    -- Next appointment starts when this one ends
    v_current_start := v_current_end;
  END LOOP;

  RETURN jsonb_build_object(
    'client_id', v_client_id,
    'appointments', v_created_appointments
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.create_online_booking(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_online_booking(jsonb) TO anon, authenticated, service_role;


-- 20260622005000_create_app_logs.sql

-- Create app_logs table for client/server error monitoring
CREATE TABLE IF NOT EXISTS public.app_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  slug TEXT,
  path TEXT,
  error TEXT,
  user_agent TEXT
);

-- Enable RLS and grant INSERT to anon, authenticated, and service_role
ALTER TABLE public.app_logs ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Anyone can insert logs" ON public.app_logs FOR INSERT TO anon, authenticated WITH CHECK (true);

GRANT INSERT ON public.app_logs TO anon, authenticated, service_role;


-- 20260622114300_update_recovery_dashboard_potential_revenue.sql

-- Redefine recovery_dashboard view to calculate potential_revenue using only the oldest expected return opportunity per client
CREATE OR REPLACE VIEW public.recovery_dashboard
WITH (security_invoker = true) AS
WITH oldest_opportunities AS (
  SELECT DISTINCT ON (company_id, client_id)
    company_id,
    client_id,
    potential_value
  FROM public.recovery_opportunities
  WHERE status IN ('OPEN', 'IN_CONTACT')
  ORDER BY company_id, client_id, expected_return_date ASC
)
SELECT
  r.company_id,
  COUNT(*) FILTER (WHERE r.status IN ('OPEN','IN_CONTACT'))                                AS pending_count,
  COUNT(*) FILTER (WHERE r.status IN ('OPEN','IN_CONTACT') AND r.classification = 'AT_RISK') AS at_risk_count,
  COUNT(*) FILTER (WHERE r.status IN ('OPEN','IN_CONTACT') AND r.classification = 'LOST')    AS lost_count,
  (
    SELECT COALESCE(SUM(o.potential_value), 0)
    FROM oldest_opportunities o
    WHERE o.company_id = r.company_id
  ) AS potential_revenue,
  COUNT(*) FILTER (WHERE r.status='CONVERTED' AND r.converted_at >= date_trunc('month', now())) AS recovered_count_month,
  COALESCE(SUM(r.recovered_value) FILTER (WHERE r.status='CONVERTED' AND r.converted_at >= date_trunc('month', now())), 0) AS recovered_value_month,
  CASE WHEN COUNT(*) FILTER (WHERE r.status IN ('CONVERTED','LOST')) = 0 THEN 0
       ELSE ROUND(100.0 * COUNT(*) FILTER (WHERE r.status='CONVERTED')
                       / NULLIF(COUNT(*) FILTER (WHERE r.status IN ('CONVERTED','LOST')),0), 1)
  END AS recovery_rate,
  COALESCE(AVG(EXTRACT(EPOCH FROM (r.converted_at - r.created_at))/86400)
           FILTER (WHERE r.status='CONVERTED'), 0) AS avg_days_to_recover,
  COALESCE(AVG(r.recovered_value) FILTER (WHERE r.status='CONVERTED'), 0) AS avg_recovered_ticket
FROM public.recovery_opportunities r
GROUP BY r.company_id;


-- 20260626191500_create_providers.sql

-- Create providers table
CREATE TABLE public.providers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  document TEXT, -- CNPJ/CPF
  phone TEXT,
  address TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Add provider_id column to financial_transactions
ALTER TABLE public.financial_transactions ADD COLUMN provider_id UUID REFERENCES public.providers(id) ON DELETE SET NULL;

-- Enable Row Level Security
ALTER TABLE public.providers ENABLE ROW LEVEL SECURITY;

-- Create policies for providers
CREATE POLICY "providers_select_own_company" ON public.providers
  FOR SELECT TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "providers_insert_own_company" ON public.providers
  FOR INSERT TO authenticated
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "providers_update_own_company" ON public.providers
  FOR UPDATE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()))
  WITH CHECK (company_id = public.get_user_company(auth.uid()));

CREATE POLICY "providers_delete_own_company" ON public.providers
  FOR DELETE TO authenticated
  USING (company_id = public.get_user_company(auth.uid()));

-- Grant permissions on providers table
GRANT SELECT, INSERT, UPDATE, DELETE ON public.providers TO authenticated;
GRANT ALL ON public.providers TO service_role;

-- Index for performance
CREATE INDEX idx_providers_company ON public.providers(company_id);


-- 20260626193000_add_client_id_to_providers.sql

-- Add client_id column to providers table linking to clients
ALTER TABLE public.providers ADD COLUMN client_id UUID REFERENCES public.clients(id) ON DELETE SET NULL;


-- 20260626194000_create_merge_clients_rpc.sql

-- Create PostgreSQL function to merge duplicate clients
CREATE OR REPLACE FUNCTION public.merge_clients(source_id UUID, target_id UUID)
RETURNS VOID AS $$
DECLARE
  v_company_id UUID;
  v_source_company_id UUID;
  v_target_company_id UUID;
BEGIN
  -- Get user's company_id
  v_company_id := public.get_user_company(auth.uid());

  -- Get companies of both clients
  SELECT company_id INTO v_source_company_id FROM public.clients WHERE id = source_id;
  SELECT company_id INTO v_target_company_id FROM public.clients WHERE id = target_id;

  -- Validate same company
  IF v_source_company_id IS NULL OR v_target_company_id IS NULL THEN
    RAISE EXCEPTION 'Um ou ambos os clientes não foram encontrados.';
  END IF;

  IF v_source_company_id <> v_company_id OR v_target_company_id <> v_company_id THEN
    RAISE EXCEPTION 'Acesso negado: os clientes devem pertencer à mesma empresa do usuário.';
  END IF;

  -- Update appointments
  UPDATE public.appointments
  SET client_id = target_id
  WHERE client_id = source_id;

  -- Update message_logs
  UPDATE public.message_logs
  SET client_id = target_id
  WHERE client_id = source_id;

  -- Update message_queue
  UPDATE public.message_queue
  SET client_id = target_id
  WHERE client_id = source_id;

  -- Update recovery_opportunities
  UPDATE public.recovery_opportunities
  SET client_id = target_id
  WHERE client_id = source_id;

  -- Update import_rows
  UPDATE public.import_rows
  SET resolved_client_id = target_id
  WHERE resolved_client_id = source_id;

  -- Update providers
  UPDATE public.providers
  SET client_id = target_id
  WHERE client_id = source_id;

  -- Delete the duplicate source client
  DELETE FROM public.clients
  WHERE id = source_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- 20260626200000_agenda_financial_features.sql

-- Alter appointments table to support blocked slots
ALTER TYPE public.appointment_status ADD VALUE IF NOT EXISTS 'BLOCKED';

ALTER TABLE public.appointments ALTER COLUMN client_id DROP NOT NULL;
ALTER TABLE public.appointments ALTER COLUMN service_id DROP NOT NULL;

-- Alter financial_transactions table to support new fields
ALTER TABLE public.financial_transactions ADD COLUMN IF NOT EXISTS account_source TEXT;
ALTER TABLE public.financial_transactions ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'PAID';
ALTER TABLE public.financial_transactions ADD COLUMN IF NOT EXISTS is_personal BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE public.financial_transactions ADD COLUMN IF NOT EXISTS revenue_type TEXT;

-- Update get_public_busy_slots function to check for BLOCKED slots
CREATE OR REPLACE FUNCTION public.get_public_busy_slots(
  p_company_id uuid,
  p_from timestamptz,
  p_to timestamptz,
  p_professional_id uuid DEFAULT NULL
)
RETURNS TABLE (
  start_datetime timestamptz,
  end_datetime timestamptz,
  professional_id uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN QUERY
  SELECT a.start_datetime, a.end_datetime, a.professional_id
  FROM public.appointments a
  WHERE a.company_id = p_company_id
    AND a.status IN ('SCHEDULED', 'CONFIRMED', 'COMPLETED', 'BLOCKED')
    AND a.start_datetime >= p_from
    AND a.start_datetime < p_to
    AND (p_professional_id IS NULL OR a.professional_id = p_professional_id);
END;
$$;


-- 20260627135138_6cafe908-e056-4274-92e1-4d240e758355.sql


-- 1) Restrict anon column access on companies to safe cols only
REVOKE SELECT ON public.companies FROM anon;
GRANT SELECT (id, name, slug, logo_url, address, city, state, vertical, business_hours, active, onboarding_completed) ON public.companies TO anon;

-- 2) Restrict anon column access on professionals to safe cols only
REVOKE SELECT ON public.professionals FROM anon;
GRANT SELECT (id, company_id, name, color, specialty, active) ON public.professionals TO anon;

-- 3) Harden app_logs insert: validate payload shape and bound lengths
DROP POLICY IF EXISTS "Anyone can insert logs" ON public.app_logs;
CREATE POLICY "Bounded log inserts" ON public.app_logs
  FOR INSERT TO anon, authenticated
  WITH CHECK (
    coalesce(length(slug), 0) <= 100
    AND coalesce(length(path), 0) <= 200
    AND coalesce(length(error), 0) <= 200
    AND coalesce(length(user_agent), 0) <= 500
    AND error IS NOT NULL
    AND error IN ('COMPANY_NOT_FOUND','BOOKING_FAILED','SLOT_UNAVAILABLE','VALIDATION_ERROR','LOAD_ERROR')
  );

-- 4) Fix mutable search_path on merge_clients
CREATE OR REPLACE FUNCTION public.merge_clients(source_id uuid, target_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_company_id UUID;
  v_source_company_id UUID;
  v_target_company_id UUID;
BEGIN
  v_company_id := public.get_user_company(auth.uid());
  SELECT company_id INTO v_source_company_id FROM public.clients WHERE id = source_id;
  SELECT company_id INTO v_target_company_id FROM public.clients WHERE id = target_id;
  IF v_source_company_id IS NULL OR v_target_company_id IS NULL THEN
    RAISE EXCEPTION 'Um ou ambos os clientes não foram encontrados.';
  END IF;
  IF v_source_company_id <> v_company_id OR v_target_company_id <> v_company_id THEN
    RAISE EXCEPTION 'Acesso negado: os clientes devem pertencer à mesma empresa do usuário.';
  END IF;
  UPDATE public.appointments SET client_id = target_id WHERE client_id = source_id;
  UPDATE public.message_logs SET client_id = target_id WHERE client_id = source_id;
  UPDATE public.message_queue SET client_id = target_id WHERE client_id = source_id;
  UPDATE public.recovery_opportunities SET client_id = target_id WHERE client_id = source_id;
  UPDATE public.import_rows SET resolved_client_id = target_id WHERE resolved_client_id = source_id;
  UPDATE public.providers SET client_id = target_id WHERE client_id = source_id;
  DELETE FROM public.clients WHERE id = source_id;
END;
$function$;


-- 20260627135434_4c3dfd03-1ce3-4427-bcaa-8b5561380561.sql


ALTER TYPE public.appointment_status ADD VALUE IF NOT EXISTS 'BLOCKED';

ALTER TABLE public.appointments ALTER COLUMN client_id DROP NOT NULL;
ALTER TABLE public.appointments ALTER COLUMN service_id DROP NOT NULL;

ALTER TABLE public.financial_transactions
  ADD COLUMN IF NOT EXISTS provider_id uuid,
  ADD COLUMN IF NOT EXISTS account_source text,
  ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'PAID',
  ADD COLUMN IF NOT EXISTS is_personal boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS revenue_type text;

CREATE TABLE IF NOT EXISTS public.providers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  client_id uuid REFERENCES public.clients(id) ON DELETE SET NULL,
  name text NOT NULL,
  document text,
  phone text,
  address text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.providers TO authenticated;
GRANT ALL ON public.providers TO service_role;

ALTER TABLE public.providers ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Members can view providers"
  ON public.providers FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = auth.uid() AND ur.company_id = providers.company_id));

CREATE POLICY "Members can insert providers"
  ON public.providers FOR INSERT TO authenticated
  WITH CHECK (EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = auth.uid() AND ur.company_id = providers.company_id));

CREATE POLICY "Members can update providers"
  ON public.providers FOR UPDATE TO authenticated
  USING (EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = auth.uid() AND ur.company_id = providers.company_id));

CREATE POLICY "Members can delete providers"
  ON public.providers FOR DELETE TO authenticated
  USING (EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = auth.uid() AND ur.company_id = providers.company_id));

CREATE TRIGGER set_providers_updated_at
  BEFORE UPDATE ON public.providers
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- The earlier providers migration may already have created this foreign key.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.financial_transactions'::regclass
      AND conname = 'financial_transactions_provider_id_fkey'
  ) THEN
    ALTER TABLE public.financial_transactions
      ADD CONSTRAINT financial_transactions_provider_id_fkey
      FOREIGN KEY (provider_id) REFERENCES public.providers(id) ON DELETE SET NULL;
  END IF;
END;
$$;


-- 20260627135919_bb2f6fc2-2c0d-4cbc-9c8c-1954c18afe85.sql


-- 1. Fix RLS policy always true (companies INSERT)
DROP POLICY IF EXISTS "authenticated users create company" ON public.companies;
CREATE POLICY "authenticated users create company"
  ON public.companies
  FOR INSERT
  TO authenticated
  WITH CHECK (public.get_user_company(auth.uid()) IS NULL);

-- 2. Harden integrations.config column-level access (defense in depth).
-- Owner/admin keep full access via existing FOR ALL policy. Revoke column
-- privileges so employees cannot read the secret config even if a broader
-- SELECT policy is added later.
REVOKE ALL ON TABLE public.integrations FROM anon;
REVOKE ALL (config) ON public.integrations FROM authenticated;
GRANT SELECT (id, company_id, provider, status, created_at, updated_at)
  ON public.integrations TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.integrations TO authenticated;

-- 3. Revoke EXECUTE on internal SECURITY DEFINER functions that should not be
-- callable via the API (triggers and background workers).
DO $$
DECLARE fn text;
BEGIN
  FOREACH fn IN ARRAY ARRAY[
    'public.fn_audit_row()',
    'public.fn_clients_normalize()',
    'public.handle_appointment_completed()',
    'public.handle_appointment_income()',
    'public.handle_company_trial()',
    'public.handle_recovery_conversion()',
    'public.guard_company_billing_fields()',
    'public.guard_profile_immutable_fields()',
    'public.set_updated_at()',
    'public.mie_handle_conversion()',
    'public.finish_job(uuid, boolean, jsonb, text)',
    'public.claim_next_job()',
    'public.refresh_client_behavior_profile(uuid)',
    'public.refresh_recovery_opportunities(uuid)',
    'public.refresh_return_opportunities()'
  ]
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', fn);
  END LOOP;
END $$;

-- Also revoke anon EXECUTE on definer RPCs that require an authenticated session
DO $$
DECLARE fn text;
BEGIN
  FOREACH fn IN ARRAY ARRAY[
    'public.assign_user_role(uuid, uuid, app_role)',
    'public.revoke_user_role(uuid, uuid, app_role)',
    'public.enqueue_job(uuid, text, jsonb, integer, timestamptz)',
    'public.find_duplicate_client(uuid, text, text, real)',
    'public.merge_clients(uuid, uuid)',
    'public.mie_enqueue_from_opportunities(uuid)',
    'public.mie_render_template(text, uuid)',
    'public.learn_pattern(uuid, import_pattern_type, text, text, uuid, text, integer)',
    'public.predict_offering_from_amount(uuid, numeric)',
    'public.calc_recovery_score(uuid)'
  ]
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', fn);
  END LOOP;
END $$;


-- 20260627142325_509aabc6-7356-41d2-927c-1f15428a4c73.sql


-- Revoke EXECUTE from anon/authenticated on internal SECURITY DEFINER functions.
-- Service role retains EXECUTE for server-side callers.

REVOKE EXECUTE ON FUNCTION public.assign_user_role(uuid, uuid, app_role) FROM anon, authenticated, PUBLIC;
REVOKE EXECUTE ON FUNCTION public.revoke_user_role(uuid, uuid, app_role) FROM anon, authenticated, PUBLIC;
REVOKE EXECUTE ON FUNCTION public.calc_recovery_score(uuid) FROM anon, authenticated, PUBLIC;
REVOKE EXECUTE ON FUNCTION public.merge_clients(uuid, uuid) FROM anon, authenticated, PUBLIC;
REVOKE EXECUTE ON FUNCTION public.mie_render_template(text, uuid) FROM anon, authenticated, PUBLIC;
REVOKE EXECUTE ON FUNCTION public.learn_pattern(uuid, import_pattern_type, text, text, uuid, text, integer) FROM anon, authenticated, PUBLIC;
REVOKE EXECUTE ON FUNCTION public.predict_offering_from_amount(uuid, numeric) FROM anon, authenticated, PUBLIC;

-- Privileged role-management RPCs: callers go through server functions using service role.
-- assign_user_role / revoke_user_role validate caller via auth.uid() but we still
-- prefer routing through server functions to keep the API surface minimal.


-- 20260627190000_add_subscription_cancellation_reason.sql

-- Add cancellation_reason to subscriptions
ALTER TABLE public.subscriptions ADD COLUMN IF NOT EXISTS cancellation_reason TEXT;


-- 20260627211432_4abbe6cb-131b-4527-a4f3-a5b75dcc59b9.sql

REVOKE EXECUTE ON FUNCTION public.enqueue_job(uuid, text, jsonb, integer, timestamptz) FROM anon, authenticated, PUBLIC;
REVOKE EXECUTE ON FUNCTION public.find_duplicate_client(uuid, text, text, real) FROM anon, authenticated, PUBLIC;
REVOKE EXECUTE ON FUNCTION public.mie_enqueue_from_opportunities(uuid) FROM anon, authenticated, PUBLIC;

-- 20260627225159_46caa3ee-c144-4bac-97eb-126edc3f7db4.sql

ALTER TABLE public.subscriptions ADD COLUMN IF NOT EXISTS cancellation_reason text;

-- 20260628001936_fc96f40e-ed80-4423-a779-8a5a65bfafd6.sql


-- COMPANIES: limit anon to safe columns only
REVOKE SELECT ON public.companies FROM anon;
GRANT SELECT (id, name, slug, logo_url, instagram, address, city, state, business_hours, vertical, active, onboarding_completed) ON public.companies TO anon;

-- PROFESSIONALS: limit anon to safe columns only
REVOKE SELECT ON public.professionals FROM anon;
GRANT SELECT (id, company_id, name, color, specialty, active) ON public.professionals TO anon;

-- INVITATIONS: hide token column from authenticated role; service_role/definer functions still see it
REVOKE SELECT ON public.invitations FROM authenticated;
GRANT SELECT (id, company_id, email, role, status, invited_by, expires_at, accepted_at, created_at, updated_at) ON public.invitations TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.invitations TO authenticated;


-- 20260628185500_add_service_and_finance_verticals.sql

-- Alter business_vertical ENUM to add SERVICE and FINANCE
ALTER TYPE public.business_vertical ADD VALUE IF NOT EXISTS 'SERVICE';
ALTER TYPE public.business_vertical ADD VALUE IF NOT EXISTS 'FINANCE';


-- 20260630120840_c8c8797a-77ba-48ec-a678-16ad9bc1626e.sql


-- 1) v3_imports
CREATE TABLE public.v3_imports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  source text NOT NULL CHECK (source IN ('csv','xlsx','pdf','ofx','manual_text')),
  filename text NOT NULL,
  storage_path text NOT NULL,
  size_bytes bigint NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'uploaded' CHECK (status IN ('uploaded','parsing','review','applied','failed')),
  last_error text,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.v3_imports TO authenticated;
GRANT ALL ON public.v3_imports TO service_role;
ALTER TABLE public.v3_imports ENABLE ROW LEVEL SECURITY;
CREATE POLICY "v3_imports_members_all" ON public.v3_imports
  FOR ALL TO authenticated
  USING (public.has_any_role(auth.uid(), company_id,'owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role) OR public.is_platform_admin(auth.uid()))
  WITH CHECK (public.has_any_role(auth.uid(), company_id,'owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role) OR public.is_platform_admin(auth.uid()));
CREATE INDEX idx_v3_imports_company ON public.v3_imports(company_id, created_at DESC);
CREATE TRIGGER trg_v3_imports_updated_at BEFORE UPDATE ON public.v3_imports FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- 2) v3_import_rows
CREATE TABLE public.v3_import_rows (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  import_id uuid NOT NULL REFERENCES public.v3_imports(id) ON DELETE CASCADE,
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  row_index integer NOT NULL,
  original_snapshot jsonb NOT NULL,
  canonical jsonb NOT NULL,
  suggestions jsonb NOT NULL DEFAULT '{}'::jsonb,
  processing_metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  applied_result jsonb,
  protected_fields text[] NOT NULL DEFAULT ARRAY['client_name','description','amount','transaction_date','balance','document','cpf_cnpj','phone'],
  resolved_client_id uuid REFERENCES public.clients(id) ON DELETE SET NULL,
  resolved_service_id uuid REFERENCES public.services(id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'review' CHECK (status IN ('review','matched','applied','failed','skipped')),
  confidence integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(import_id, row_index)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.v3_import_rows TO authenticated;
GRANT ALL ON public.v3_import_rows TO service_role;
ALTER TABLE public.v3_import_rows ENABLE ROW LEVEL SECURITY;
CREATE POLICY "v3_import_rows_members_all" ON public.v3_import_rows
  FOR ALL TO authenticated
  USING (public.has_any_role(auth.uid(), company_id,'owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role) OR public.is_platform_admin(auth.uid()))
  WITH CHECK (public.has_any_role(auth.uid(), company_id,'owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role) OR public.is_platform_admin(auth.uid()));
CREATE INDEX idx_v3_rows_import ON public.v3_import_rows(import_id, row_index);
CREATE INDEX idx_v3_rows_company_status ON public.v3_import_rows(company_id, status);
CREATE TRIGGER trg_v3_rows_updated_at BEFORE UPDATE ON public.v3_import_rows FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- 3) v3_row_snapshots
CREATE TABLE public.v3_row_snapshots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  row_id uuid NOT NULL REFERENCES public.v3_import_rows(id) ON DELETE CASCADE,
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  stage text NOT NULL,
  payload jsonb NOT NULL,
  reason text,
  decided_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT ON public.v3_row_snapshots TO authenticated;
GRANT ALL ON public.v3_row_snapshots TO service_role;
ALTER TABLE public.v3_row_snapshots ENABLE ROW LEVEL SECURITY;
CREATE POLICY "v3_row_snapshots_members_select" ON public.v3_row_snapshots
  FOR SELECT TO authenticated USING (public.has_any_role(auth.uid(), company_id,'owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role) OR public.is_platform_admin(auth.uid()));
CREATE POLICY "v3_row_snapshots_members_insert" ON public.v3_row_snapshots
  FOR INSERT TO authenticated WITH CHECK (public.has_any_role(auth.uid(), company_id,'owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role) OR public.is_platform_admin(auth.uid()));
CREATE INDEX idx_v3_snapshots_row ON public.v3_row_snapshots(row_id, decided_at);

-- 4) v3_audit_log (reason obrigatório)
CREATE TABLE public.v3_audit_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  import_id uuid REFERENCES public.v3_imports(id) ON DELETE CASCADE,
  row_id uuid REFERENCES public.v3_import_rows(id) ON DELETE CASCADE,
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  stage text NOT NULL,
  event text NOT NULL,
  input jsonb,
  output jsonb,
  reason text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT ON public.v3_audit_log TO authenticated;
GRANT ALL ON public.v3_audit_log TO service_role;
ALTER TABLE public.v3_audit_log ENABLE ROW LEVEL SECURITY;
CREATE POLICY "v3_audit_log_members_select" ON public.v3_audit_log
  FOR SELECT TO authenticated USING (public.has_any_role(auth.uid(), company_id,'owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role) OR public.is_platform_admin(auth.uid()));
CREATE POLICY "v3_audit_log_members_insert" ON public.v3_audit_log
  FOR INSERT TO authenticated WITH CHECK (public.has_any_role(auth.uid(), company_id,'owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role) OR public.is_platform_admin(auth.uid()));
CREATE INDEX idx_v3_audit_row ON public.v3_audit_log(row_id, created_at);
CREATE INDEX idx_v3_audit_import ON public.v3_audit_log(import_id, created_at);

-- 5) v3_financial_transactions
CREATE TABLE public.v3_financial_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  v3_row_id uuid REFERENCES public.v3_import_rows(id) ON DELETE SET NULL,
  type text NOT NULL CHECK (type IN ('INCOME','EXPENSE')),
  category text,
  description text NOT NULL,
  amount numeric(12,2) NOT NULL,
  transaction_date date NOT NULL,
  client_id uuid REFERENCES public.clients(id) ON DELETE SET NULL,
  service_id uuid REFERENCES public.services(id) ON DELETE SET NULL,
  notes text,
  engine text NOT NULL DEFAULT 'v3',
  is_personal boolean NOT NULL DEFAULT false,
  revenue_type text,
  status text NOT NULL DEFAULT 'CONFIRMED',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.v3_financial_transactions TO authenticated;
GRANT ALL ON public.v3_financial_transactions TO service_role;
ALTER TABLE public.v3_financial_transactions ENABLE ROW LEVEL SECURITY;
CREATE POLICY "v3_ftx_members_all" ON public.v3_financial_transactions
  FOR ALL TO authenticated
  USING (public.has_any_role(auth.uid(), company_id,'owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role) OR public.is_platform_admin(auth.uid()))
  WITH CHECK (public.has_any_role(auth.uid(), company_id,'owner'::public.app_role,'admin'::public.app_role,'employee'::public.app_role) OR public.is_platform_admin(auth.uid()));
CREATE INDEX idx_v3_ftx_company_date ON public.v3_financial_transactions(company_id, transaction_date DESC);
CREATE TRIGGER trg_v3_ftx_updated_at BEFORE UPDATE ON public.v3_financial_transactions FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- 6) Trigger guardião
CREATE OR REPLACE FUNCTION public.v3_guard_protected_fields()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  k text;
  restored boolean := false;
  old_val jsonb;
  new_val jsonb;
  snap_val jsonb;
BEGIN
  IF NEW.original_snapshot IS DISTINCT FROM OLD.original_snapshot THEN
    NEW.original_snapshot := OLD.original_snapshot;
    restored := true;
  END IF;

  IF NEW.canonical IS DISTINCT FROM OLD.canonical THEN
    FOREACH k IN ARRAY OLD.protected_fields LOOP
      old_val := OLD.canonical -> k;
      new_val := NEW.canonical -> k;
      snap_val := OLD.original_snapshot -> k;
      IF new_val IS DISTINCT FROM old_val THEN
        NEW.canonical := jsonb_set(NEW.canonical, ARRAY[k], COALESCE(snap_val, 'null'::jsonb), true);
        restored := true;
      END IF;
    END LOOP;
  END IF;

  IF restored THEN
    INSERT INTO public.v3_audit_log (import_id, row_id, company_id, stage, event, input, output, reason)
    VALUES (NEW.import_id, NEW.id, NEW.company_id, 'validator', 'PROTECTED_RESTORE',
      to_jsonb(OLD), to_jsonb(NEW), 'Campo protegido restaurado automaticamente pelo guardião V3');
  END IF;

  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.v3_guard_protected_fields() FROM PUBLIC;
CREATE TRIGGER trg_v3_guard_protected BEFORE UPDATE ON public.v3_import_rows FOR EACH ROW EXECUTE FUNCTION public.v3_guard_protected_fields();

-- 7) View de auditoria
CREATE OR REPLACE VIEW public.v3_row_audit AS
SELECT
  r.id AS row_id, r.import_id, r.company_id, r.row_index, r.status, r.confidence,
  r.original_snapshot, r.canonical, r.suggestions, r.processing_metadata, r.applied_result,
  COALESCE((SELECT jsonb_agg(jsonb_build_object('stage',s.stage,'payload',s.payload,'reason',s.reason,'decided_at',s.decided_at) ORDER BY s.decided_at)
     FROM public.v3_row_snapshots s WHERE s.row_id = r.id), '[]'::jsonb) AS snapshots,
  COALESCE((SELECT jsonb_agg(jsonb_build_object('stage',a.stage,'event',a.event,'reason',a.reason,'input',a.input,'output',a.output,'created_at',a.created_at) ORDER BY a.created_at)
     FROM public.v3_audit_log a WHERE a.row_id = r.id), '[]'::jsonb) AS audit_trail
FROM public.v3_import_rows r;

GRANT SELECT ON public.v3_row_audit TO authenticated;
GRANT ALL ON public.v3_row_audit TO service_role;


-- 20260630120928_3e0f8f70-e8fa-418d-9a0b-4768c3007a98.sql

ALTER VIEW public.v3_row_audit SET (security_invoker = true);

-- 20260701113138_7ef15ea3-0475-4914-aa9e-01ef0ade6ab9.sql


ALTER TABLE public.v3_imports
  ADD COLUMN IF NOT EXISTS file_hash text,
  ADD COLUMN IF NOT EXISTS charset text,
  ADD COLUMN IF NOT EXISTS final_state text,
  ADD COLUMN IF NOT EXISTS total_rows integer DEFAULT 0,
  ADD COLUMN IF NOT EXISTS failed_rows integer DEFAULT 0,
  ADD COLUMN IF NOT EXISTS review_rows integer DEFAULT 0,
  ADD COLUMN IF NOT EXISTS ocr_confidence numeric;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'v3_imports_final_state_chk') THEN
    ALTER TABLE public.v3_imports
      ADD CONSTRAINT v3_imports_final_state_chk
      CHECK (final_state IS NULL OR final_state IN ('SUCCESS','PARTIAL_SUCCESS','REVIEW','FAILED'));
  END IF;
END $$;

ALTER TABLE public.v3_import_rows
  ADD COLUMN IF NOT EXISTS possible_duplicate boolean DEFAULT false,
  ADD COLUMN IF NOT EXISTS duplicate_of uuid[] DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS classification_confidence integer,
  ADD COLUMN IF NOT EXISTS reason text;

ALTER TABLE public.v3_audit_log
  ADD COLUMN IF NOT EXISTS responsavel text NOT NULL DEFAULT 'Sistema',
  ADD COLUMN IF NOT EXISTS algorithm_version text DEFAULT 'v3.0.0';


-- 20260702124802_3789a19b-ca00-44bb-87d9-4bd281eef2f8.sql

ALTER TABLE public.v3_import_rows DROP CONSTRAINT IF EXISTS v3_import_rows_status_check;
ALTER TABLE public.v3_import_rows ADD CONSTRAINT v3_import_rows_status_check CHECK (status IN ('OK','LINE_FAILED','LINE_REVIEW','applied'));

ALTER TABLE public.v3_imports DROP CONSTRAINT IF EXISTS v3_imports_final_state_check;
ALTER TABLE public.v3_imports ADD CONSTRAINT v3_imports_final_state_check CHECK (final_state IS NULL OR final_state IN ('SUCCESS','PARTIAL_SUCCESS','REVIEW','FAILED'));

-- 20260703192000_allow_skipped_status_v3.sql

ALTER TABLE public.v3_import_rows DROP CONSTRAINT IF EXISTS v3_import_rows_status_check;
ALTER TABLE public.v3_import_rows ADD CONSTRAINT v3_import_rows_status_check CHECK (status IN ('OK','LINE_FAILED','LINE_REVIEW','applied','skipped'));


-- 20260703193000_create_v3_ocr_cache.sql

CREATE TABLE IF NOT EXISTS public.v3_ocr_cache (
  file_hash text PRIMARY KEY,
  ocr_text text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Habilitar RLS e permissões básicas
ALTER TABLE public.v3_ocr_cache ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE tablename = 'v3_ocr_cache' AND policyname = 'v3_ocr_cache_policy_all'
  ) THEN
    CREATE POLICY v3_ocr_cache_policy_all ON public.v3_ocr_cache
      FOR ALL TO authenticated USING (true) WITH CHECK (true);
  END IF;
END $$;

GRANT SELECT, INSERT, UPDATE, DELETE ON public.v3_ocr_cache TO authenticated;
GRANT ALL ON public.v3_ocr_cache TO service_role;


-- 20260704121414_24d29227-c8c4-418f-acff-10203946ebe0.sql


-- COMPANIES: restrict anon to safe columns only
REVOKE SELECT ON public.companies FROM anon;
GRANT SELECT (id, name, slug, logo_url, instagram, address, city, state, business_hours, vertical, active, onboarding_completed) ON public.companies TO anon;

-- PROFESSIONALS: restrict anon to safe columns only
REVOKE SELECT ON public.professionals FROM anon;
GRANT SELECT (id, company_id, name, color, specialty, active) ON public.professionals TO anon;

-- INVITATIONS: remove all PostgREST access from authenticated; tokens are server-only
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.invitations FROM authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.invitations FROM anon;
-- service_role retains full access for edge functions / security-definer functions
GRANT ALL ON public.invitations TO service_role;


-- 20260708121509_e31cf6ed-e6ac-4884-83e5-e113a28d9cb2.sql


ALTER TABLE public.v3_import_rows
  ADD COLUMN IF NOT EXISTS rule_applied text,
  ADD COLUMN IF NOT EXISTS confidence_level text
    CHECK (confidence_level IS NULL OR confidence_level IN ('MUITO_ALTA','ALTA','MEDIA','BAIXA','MUITO_BAIXA'));

ALTER TABLE public.v3_imports
  ADD COLUMN IF NOT EXISTS homologation_status text
    CHECK (homologation_status IS NULL OR homologation_status IN ('APROVADA','APROVADA_COM_ALERTAS','PENDENTE','REJEITADA')),
  ADD COLUMN IF NOT EXISTS ntieb_version text DEFAULT '1.0',
  ADD COLUMN IF NOT EXISTS parser_version text,
  ADD COLUMN IF NOT EXISTS processing_ms int,
  ADD COLUMN IF NOT EXISTS income_count int,
  ADD COLUMN IF NOT EXISTS expense_count int;


-- 20260709114227_138063c6-1351-4b46-9de5-bf4ef7e8b223.sql


ALTER TABLE public.v3_imports
  ADD COLUMN IF NOT EXISTS saldo_inicial numeric,
  ADD COLUMN IF NOT EXISTS saldo_final numeric,
  ADD COLUMN IF NOT EXISTS total_entradas_extrato numeric,
  ADD COLUMN IF NOT EXISTS total_saidas_extrato numeric,
  ADD COLUMN IF NOT EXISTS balance_valid boolean,
  ADD COLUMN IF NOT EXISTS balance_delta numeric,
  ADD COLUMN IF NOT EXISTS very_low_confidence_count int DEFAULT 0;


-- 20260713121500_add_audit_fields.sql

-- Migration: Add audit fields for Phase 7 (Observabilidade e Auditoria)
-- Rollback:
-- ALTER TABLE public.v3_imports
--   DROP COLUMN IF EXISTS audit_summary, DROP COLUMN IF EXISTS audit_version,
--   DROP COLUMN IF EXISTS physical_lines_extracted, DROP COLUMN IF EXISTS lines_into_finalize,
--   DROP COLUMN IF EXISTS lines_out_finalize, DROP COLUMN IF EXISTS pages_extracted,
--   DROP COLUMN IF EXISTS pages_with_detected_header, DROP COLUMN IF EXISTS pages_reusing_previous_layout,
--   DROP COLUMN IF EXISTS pages_with_adjusted_layout, DROP COLUMN IF EXISTS pages_with_unresolved_layout,
--   DROP COLUMN IF EXISTS layout_equivalence_failures, DROP COLUMN IF EXISTS repeated_headers_removed,
--   DROP COLUMN IF EXISTS administrative_lines_discarded, DROP COLUMN IF EXISTS institutional_lines_discarded,
--   DROP COLUMN IF EXISTS metadata_lines_discarded, DROP COLUMN IF EXISTS footer_lines_discarded,
--   DROP COLUMN IF EXISTS summary_lines_captured, DROP COLUMN IF EXISTS balance_lines_captured,
--   DROP COLUMN IF EXISTS total_lines_captured, DROP COLUMN IF EXISTS transaction_candidate_rows,
--   DROP COLUMN IF EXISTS ambiguous_rows, DROP COLUMN IF EXISTS blocks_created,
--   DROP COLUMN IF EXISTS blocks_appended, DROP COLUMN IF EXISTS blocks_crossing_pages,
--   DROP COLUMN IF EXISTS blocks_marked_ambiguous, DROP COLUMN IF EXISTS possible_mega_blocks,
--   DROP COLUMN IF EXISTS dates_explicit, DROP COLUMN IF EXISTS dates_inherited,
--   DROP COLUMN IF EXISTS dates_missing, DROP COLUMN IF EXISTS temporal_conflicts,
--   DROP COLUMN IF EXISTS rows_gate_passed, DROP COLUMN IF EXISTS rows_gate_failed,
--   DROP COLUMN IF EXISTS rows_approved, DROP COLUMN IF EXISTS rows_review,
--   DROP COLUMN IF EXISTS rows_failed, DROP COLUMN IF EXISTS rows_persisted;
-- ALTER TABLE public.v3_import_rows
--   DROP COLUMN IF EXISTS origin_lines, DROP COLUMN IF EXISTS block_debug, DROP COLUMN IF EXISTS audit_trace;

ALTER TABLE public.v3_imports
  ADD COLUMN IF NOT EXISTS audit_summary jsonb,
  ADD COLUMN IF NOT EXISTS audit_version text,
  ADD COLUMN IF NOT EXISTS physical_lines_extracted integer,
  ADD COLUMN IF NOT EXISTS lines_into_finalize integer,
  ADD COLUMN IF NOT EXISTS lines_out_finalize integer,
  ADD COLUMN IF NOT EXISTS pages_extracted integer,
  ADD COLUMN IF NOT EXISTS pages_with_detected_header integer,
  ADD COLUMN IF NOT EXISTS pages_reusing_previous_layout integer,
  ADD COLUMN IF NOT EXISTS pages_with_adjusted_layout integer,
  ADD COLUMN IF NOT EXISTS pages_with_unresolved_layout integer,
  ADD COLUMN IF NOT EXISTS layout_equivalence_failures integer,
  ADD COLUMN IF NOT EXISTS repeated_headers_removed integer,
  ADD COLUMN IF NOT EXISTS administrative_lines_discarded integer,
  ADD COLUMN IF NOT EXISTS institutional_lines_discarded integer,
  ADD COLUMN IF NOT EXISTS metadata_lines_discarded integer,
  ADD COLUMN IF NOT EXISTS footer_lines_discarded integer,
  ADD COLUMN IF NOT EXISTS summary_lines_captured integer,
  ADD COLUMN IF NOT EXISTS balance_lines_captured integer,
  ADD COLUMN IF NOT EXISTS total_lines_captured integer,
  ADD COLUMN IF NOT EXISTS transaction_candidate_rows integer,
  ADD COLUMN IF NOT EXISTS ambiguous_rows integer,
  ADD COLUMN IF NOT EXISTS blocks_created integer,
  ADD COLUMN IF NOT EXISTS blocks_appended integer,
  ADD COLUMN IF NOT EXISTS blocks_crossing_pages integer,
  ADD COLUMN IF NOT EXISTS blocks_marked_ambiguous integer,
  ADD COLUMN IF NOT EXISTS possible_mega_blocks integer,
  ADD COLUMN IF NOT EXISTS dates_explicit integer,
  ADD COLUMN IF NOT EXISTS dates_inherited integer,
  ADD COLUMN IF NOT EXISTS dates_missing integer,
  ADD COLUMN IF NOT EXISTS temporal_conflicts integer,
  ADD COLUMN IF NOT EXISTS rows_gate_passed integer,
  ADD COLUMN IF NOT EXISTS rows_gate_failed integer,
  ADD COLUMN IF NOT EXISTS rows_approved integer,
  ADD COLUMN IF NOT EXISTS rows_review integer,
  ADD COLUMN IF NOT EXISTS rows_failed integer,
  ADD COLUMN IF NOT EXISTS rows_persisted integer;

ALTER TABLE public.v3_import_rows
  ADD COLUMN IF NOT EXISTS origin_lines jsonb,
  ADD COLUMN IF NOT EXISTS block_debug jsonb,
  ADD COLUMN IF NOT EXISTS audit_trace jsonb;


-- 20260713131519_ddf889e5-2afc-41c5-8af9-507cc04adecf.sql


-- Hide invitation tokens from authenticated API access via column-level privileges.
-- Owners/admins still manage invites but cannot read the raw token through PostgREST.
REVOKE SELECT ON public.invitations FROM authenticated;
GRANT SELECT (id, company_id, email, role, status, invited_by, expires_at, accepted_at, created_at, updated_at)
  ON public.invitations TO authenticated;
-- INSERT/UPDATE still permitted for admins under RLS; token is filled by DEFAULT
GRANT INSERT, UPDATE, DELETE ON public.invitations TO authenticated;

-- Provide a SECURITY DEFINER RPC to accept an invitation by raw token.
CREATE OR REPLACE FUNCTION public.accept_invitation(_token text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_inv public.invitations;
  v_uid uuid := auth.uid();
  v_email text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated';
  END IF;

  SELECT * INTO v_inv FROM public.invitations
   WHERE token = _token
     AND status = 'PENDING'
     AND expires_at > now()
   LIMIT 1;

  IF v_inv.id IS NULL THEN
    RAISE EXCEPTION 'invitation not found or expired';
  END IF;

  SELECT email INTO v_email FROM auth.users WHERE id = v_uid;
  IF v_email IS NULL OR lower(v_email) <> lower(v_inv.email) THEN
    RAISE EXCEPTION 'invitation email does not match authenticated user';
  END IF;

  INSERT INTO public.user_roles(user_id, company_id, role)
  VALUES (v_uid, v_inv.company_id, v_inv.role)
  ON CONFLICT (user_id, company_id, role) DO NOTHING;

  UPDATE public.invitations
     SET status = 'ACCEPTED', accepted_at = now()
   WHERE id = v_inv.id;

  RETURN v_inv.company_id;
END;
$$;

REVOKE ALL ON FUNCTION public.accept_invitation(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.accept_invitation(text) TO authenticated;


-- 20260807123944_22c92d46-0f64-47a3-8b6b-039ab0c397ef.sql

-- Remove client-facing SELECT exposure of invitations (including the token column)
DROP POLICY IF EXISTS "invitations select owner admin" ON public.invitations;
DROP POLICY IF EXISTS "invitations manage owner/admin" ON public.invitations;

REVOKE ALL ON public.invitations FROM anon, authenticated;
GRANT ALL ON public.invitations TO service_role;

-- 20260809154852_c1409214-d514-46ae-8df0-6fae68b99f88.sql

ALTER TABLE public.jobs DROP CONSTRAINT IF EXISTS jobs_created_by_fkey;
ALTER TABLE public.jobs ALTER COLUMN created_by DROP NOT NULL;
ALTER TABLE public.jobs ADD CONSTRAINT jobs_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL;

-- 20261130000100_secure_system_reset_challenges.sql

CREATE TABLE public.system_reset_challenges (
  company_id uuid PRIMARY KEY REFERENCES public.companies(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  digest text NOT NULL,
  expires_at timestamptz NOT NULL,
  attempts integer NOT NULL DEFAULT 0
);

ALTER TABLE public.system_reset_challenges ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.system_reset_challenges FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.system_reset_challenges TO service_role;

UPDATE public.company_features SET config = '{}'::jsonb WHERE feature = 'system_reset';

CREATE FUNCTION public.consume_system_reset_challenge(
  p_company_id uuid, p_user_id uuid, p_digest text
)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  DELETE FROM public.system_reset_challenges
  WHERE company_id = p_company_id AND user_id = p_user_id
    AND expires_at > now() AND attempts < 5 AND digest = p_digest;
  IF FOUND THEN
    RETURN true;
  END IF;

  UPDATE public.system_reset_challenges
  SET attempts = attempts + 1
  WHERE company_id = p_company_id AND user_id = p_user_id
    AND expires_at > now() AND attempts < 5;
  RETURN false;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.consume_system_reset_challenge(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_system_reset_challenge(uuid, uuid, text)
  TO service_role;


-- 20261130000200_preserve_public_booking_integrity.sql

CREATE OR REPLACE FUNCTION public.create_online_booking(p_data jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_company_id uuid;
  v_client_name text;
  v_client_phone text;
  v_client_email text;
  v_service_ids uuid[];
  v_professional_id uuid;
  v_start_time timestamptz;
  v_notes text;

  v_client_id uuid;
  v_service_id uuid;
  v_service_price numeric(12,2);
  v_service_duration int;
  v_current_start timestamptz;
  v_current_end timestamptz;
  v_phone_norm text;
  v_created_appointments jsonb := '[]'::jsonb;
  v_appt_id uuid;
  v_service_id_text text;
BEGIN
  -- Unpack JSON parameters
  v_company_id := (p_data->>'p_company_id')::uuid;
  v_client_name := p_data->>'p_client_name';
  v_client_phone := p_data->>'p_client_phone';
  v_client_email := p_data->>'p_client_email';
  v_professional_id := (p_data->>'p_professional_id')::uuid;
  v_start_time := (p_data->>'p_start_time')::timestamptz;
  v_notes := p_data->>'p_notes';

  -- Convert JSON array of strings to UUID array
  IF p_data->'p_service_ids' IS NOT NULL AND jsonb_array_length(p_data->'p_service_ids') > 0 THEN
    FOR v_service_id_text IN SELECT jsonb_array_elements_text(p_data->'p_service_ids') LOOP
      v_service_ids := array_append(v_service_ids, v_service_id_text::uuid);
    END LOOP;
  END IF;

  -- 1) Validate company is bookable
  IF NOT public.is_company_bookable(v_company_id) THEN
    RAISE EXCEPTION 'Empresa não está ativa ou não concluiu a configuração inicial.';
  END IF;

  -- 2) Validate inputs
  IF length(COALESCE(v_client_name, '')) < 2 THEN
    RAISE EXCEPTION 'Nome muito curto.';
  END IF;

  IF length(COALESCE(v_client_phone, '')) < 8 THEN
    RAISE EXCEPTION 'Telefone inválido.';
  END IF;

  IF array_length(v_service_ids, 1) IS NULL OR array_length(v_service_ids, 1) = 0 THEN
    RAISE EXCEPTION 'Selecione pelo menos um serviço.';
  END IF;

  IF v_start_time IS NULL OR v_start_time <= now() THEN
    RAISE EXCEPTION 'Selecione um horário futuro.';
  END IF;

  IF v_professional_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.professionals
    WHERE id = v_professional_id AND company_id = v_company_id AND active
  ) THEN
    RAISE EXCEPTION 'Profissional não encontrado ou inativo.';
  END IF;

  -- Normalize phone
  v_phone_norm := public.normalize_phone(v_client_phone);

  -- 3) Find or create client
  SELECT id INTO v_client_id
    FROM public.clients
   WHERE company_id = v_company_id
     AND (
       phone_api = v_phone_norm
       OR phone = v_client_phone
       OR phone = v_phone_norm
       OR phone_original = v_client_phone
     )
   LIMIT 1;

  IF v_client_id IS NULL THEN
    INSERT INTO public.clients (company_id, name, phone, email, status)
    VALUES (v_company_id, trim(v_client_name), v_client_phone, NULLIF(trim(v_client_email), ''), 'ACTIVE')
    RETURNING id INTO v_client_id;
  END IF;

  -- 4) Create appointments sequentially
  v_current_start := v_start_time;

  FOREACH v_service_id IN ARRAY v_service_ids LOOP
    -- Fetch service details
    SELECT price, duration_minutes INTO v_service_price, v_service_duration
      FROM public.services
     WHERE id = v_service_id AND company_id = v_company_id AND active AND kind = 'SERVICE';

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Serviço não encontrado ou inativo.';
    END IF;

    -- Calculate end time
    v_current_end := v_current_start + (v_service_duration * interval '1 minute');

    -- Check if professional is already booked for this slot
    IF v_professional_id IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.appointments
      WHERE company_id = v_company_id
        AND professional_id = v_professional_id
        AND status IN ('SCHEDULED', 'CONFIRMED', 'COMPLETED')
        AND start_datetime < v_current_end
        AND end_datetime > v_current_start
    ) THEN
      RAISE EXCEPTION 'O profissional selecionado já possui um agendamento neste horário.';
    END IF;

    -- Insert appointment
    INSERT INTO public.appointments (
      company_id,
      client_id,
      service_id,
      professional_id,
      start_datetime,
      end_datetime,
      price,
      status,
      source,
      notes
    ) VALUES (
      v_company_id,
      v_client_id,
      v_service_id,
      v_professional_id,
      v_current_start,
      v_current_end,
      v_service_price,
      'SCHEDULED',
      'ONLINE',
      NULLIF(trim(v_notes), '')
    )
    RETURNING id INTO v_appt_id;

    -- Append to return array
    v_created_appointments := v_created_appointments || jsonb_build_object(
      'id', v_appt_id,
      'service_id', v_service_id,
      'start', v_current_start,
      'end', v_current_end
    );

    -- Next appointment starts when this one ends
    v_current_start := v_current_end;
  END LOOP;

  RETURN jsonb_build_object(
    'client_id', v_client_id,
    'appointments', v_created_appointments
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.create_online_booking(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_online_booking(jsonb) TO anon, authenticated, service_role;


-- 20261130000300_create_company_atomically.sql

CREATE FUNCTION public.create_onboarding_company(
  p_user_id uuid, p_name text, p_phone text, p_owner_name text, p_email text, p_vertical text
)
RETURNS TABLE (company_id uuid, already_existed boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_company_id uuid;
BEGIN
  -- Serialize duplicate onboarding requests even when the profile does not exist yet.
  PERFORM 1 FROM auth.users WHERE id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Usuário não encontrado.';
  END IF;

  SELECT profiles.company_id INTO v_company_id
  FROM public.profiles WHERE id = p_user_id FOR UPDATE;
  IF v_company_id IS NOT NULL THEN
    RETURN QUERY SELECT v_company_id, true;
    RETURN;
  END IF;

  INSERT INTO public.companies (name, phone, email, plan, vertical)
  VALUES (p_name, p_phone, p_email, 'starter', p_vertical::public.business_vertical)
  RETURNING id INTO v_company_id;

  INSERT INTO public.profiles (id, company_id, name, email)
  VALUES (p_user_id, v_company_id, p_owner_name, p_email)
  ON CONFLICT (id) DO UPDATE SET
    company_id = EXCLUDED.company_id, name = EXCLUDED.name, email = EXCLUDED.email;

  INSERT INTO public.user_roles (user_id, company_id, role)
  VALUES (p_user_id, v_company_id, 'owner');

  RETURN QUERY SELECT v_company_id, false;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.create_onboarding_company(uuid, text, text, text, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_onboarding_company(uuid, text, text, text, text, text)
  TO service_role;


-- 20261130000400_reset_company_data_atomically.sql

CREATE FUNCTION public.reset_company_data(p_company_id uuid, p_user_id uuid, p_digest text)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_cleanup jsonb;
BEGIN
  IF NOT public.consume_system_reset_challenge(p_company_id, p_user_id, p_digest) THEN
    RETURN false;
  END IF;

  SELECT jsonb_build_object(
    'actor', p_user_id,
    'paths', coalesce((SELECT jsonb_agg(DISTINCT storage_path) FROM public.imports
      WHERE company_id = p_company_id
        AND split_part(storage_path, '/', 1) = p_company_id::text
        AND NOT EXISTS (SELECT 1 FROM public.v3_imports v
          WHERE v.company_id = p_company_id AND v.storage_path = imports.storage_path)), '[]'::jsonb),
    'users', coalesce((SELECT jsonb_agg(id) FROM public.profiles
      WHERE company_id = p_company_id AND id <> p_user_id), '[]'::jsonb)
  ) INTO v_cleanup;

  IF v_cleanup->'paths' <> '[]'::jsonb OR v_cleanup->'users' <> '[]'::jsonb THEN
    INSERT INTO public.jobs (company_id, type, payload, max_attempts)
    VALUES (p_company_id, 'reset.cleanup', v_cleanup, 8);
  END IF;

  DELETE FROM public.financial_transactions WHERE company_id = p_company_id;
  DELETE FROM public.appointments WHERE company_id = p_company_id;
  DELETE FROM public.return_opportunities WHERE company_id = p_company_id;
  DELETE FROM public.recovery_tasks WHERE company_id = p_company_id;
  DELETE FROM public.recovery_opportunities WHERE company_id = p_company_id;
  DELETE FROM public.client_contacts WHERE company_id = p_company_id;
  DELETE FROM public.client_behavior_profiles WHERE company_id = p_company_id;
  DELETE FROM public.offering_behavior_profiles WHERE company_id = p_company_id;
  DELETE FROM public.payment_behavior_profiles WHERE company_id = p_company_id;
  DELETE FROM public.import_errors WHERE company_id = p_company_id;
  DELETE FROM public.import_matches WHERE company_id = p_company_id;
  DELETE FROM public.import_rows WHERE company_id = p_company_id;
  DELETE FROM public.import_knowledge_base WHERE company_id = p_company_id;
  DELETE FROM public.imports WHERE company_id = p_company_id;
  DELETE FROM public.campaigns WHERE company_id = p_company_id;
  DELETE FROM public.message_queue WHERE company_id = p_company_id;
  DELETE FROM public.message_logs WHERE company_id = p_company_id;
  DELETE FROM public.message_templates WHERE company_id = p_company_id;
  DELETE FROM public.notifications WHERE company_id = p_company_id;
  DELETE FROM public.audit_logs WHERE company_id = p_company_id;
  DELETE FROM public.clients WHERE company_id = p_company_id;
  DELETE FROM public.services WHERE company_id = p_company_id;
  DELETE FROM public.professionals WHERE company_id = p_company_id;

  INSERT INTO public.message_templates (
    company_id, name, type, channel, body, variables, is_default, active, cadence_offsets, category
  ) VALUES (
    p_company_id, 'Retorno padrão', 'RETURN', 'WHATSAPP',
    'Olá {{primeiro_nome}}! Já está chegando o momento ideal para você voltar à {{empresa}}. Clique para escolher seu horário: {{link_agendamento}}',
    ARRAY['primeiro_nome', 'empresa', 'link_agendamento'], true, true, ARRAY[-7, -3, 0, 7], 'retorno'
  ), (
    p_company_id, 'Reativação 90 dias', 'REACTIVATION', 'WHATSAPP',
    'Olá {{primeiro_nome}}! Sentimos sua falta na {{empresa}}. Que tal voltar com uma condição especial? {{link_agendamento}}',
    ARRAY['primeiro_nome', 'empresa', 'link_agendamento'], true, true, ARRAY[0, 7, 15], 'reativacao'
  );
  RETURN true;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.reset_company_data(uuid, uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reset_company_data(uuid, uuid, text)
  TO service_role;


-- 20261130000500_link_financial_transactions_to_clients.sql

ALTER TABLE public.financial_transactions
  ADD COLUMN IF NOT EXISTS client_id uuid,
  ADD COLUMN IF NOT EXISTS client_name text;

CREATE UNIQUE INDEX IF NOT EXISTS clients_company_id_id_uidx ON public.clients (company_id, id);

ALTER TABLE public.financial_transactions
  ADD CONSTRAINT financial_transactions_company_client_fkey
  FOREIGN KEY (company_id, client_id)
  REFERENCES public.clients (company_id, id)
  ON DELETE SET NULL (client_id)
  NOT VALID;

CREATE INDEX IF NOT EXISTS financial_transactions_company_client_idx
  ON public.financial_transactions (company_id, client_id);


-- 20261130000600_merge_company_clients.sql

CREATE FUNCTION public.merge_company_clients(p_actor uuid, p_source uuid, p_target uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_company uuid;
BEGIN
  SELECT company_id INTO v_company FROM public.profiles WHERE id = p_actor;
  IF v_company IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_roles
    WHERE user_id = p_actor AND company_id = v_company AND role IN ('owner', 'admin')
  ) THEN
    RAISE EXCEPTION 'Somente administradores e proprietários podem mesclar clientes.';
  END IF;
  IF p_source IS NULL OR p_target IS NULL OR p_source = p_target THEN
    RAISE EXCEPTION 'Selecione dois clientes diferentes.';
  END IF;
  PERFORM id FROM public.clients
  WHERE id IN (p_source, p_target) AND company_id = v_company
  ORDER BY id FOR UPDATE;
  IF (SELECT count(*) FROM public.clients
      WHERE id IN (p_source, p_target) AND company_id = v_company) <> 2 THEN
    RAISE EXCEPTION 'Os dois clientes devem pertencer à sua empresa.';
  END IF;

  -- The destination behavior profile, when present, is the current aggregate.
  DELETE FROM public.client_behavior_profiles
  WHERE company_id = v_company AND client_id = p_source
    AND EXISTS (SELECT 1 FROM public.client_behavior_profiles
      WHERE company_id = v_company AND client_id = p_target);
  UPDATE public.appointments SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.message_logs SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.message_queue SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.recovery_opportunities SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.recovery_tasks SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.return_opportunities SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.client_contacts SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.client_behavior_profiles SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.import_rows SET resolved_client_id = p_target
    WHERE company_id = v_company AND resolved_client_id = p_source;
  UPDATE public.providers SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.financial_transactions SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;
  UPDATE public.v3_import_rows SET resolved_client_id = p_target
    WHERE company_id = v_company AND resolved_client_id = p_source;
  UPDATE public.v3_financial_transactions SET client_id = p_target
    WHERE company_id = v_company AND client_id = p_source;

  DELETE FROM public.clients WHERE company_id = v_company AND id = p_source;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.merge_company_clients(uuid, uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.merge_company_clients(uuid, uuid, uuid) TO service_role;


-- 20261130000700_apply_v3_financial_row_once.sql

CREATE FUNCTION public.apply_v3_financial_row(p_row_id uuid, p_payload jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_row public.v3_import_rows;
  v_transaction uuid;
  v_created boolean := false;
  v_client uuid := (p_payload->>'client_id')::uuid;
BEGIN
  SELECT * INTO v_row FROM public.v3_import_rows WHERE id = p_row_id FOR UPDATE;
  IF NOT FOUND OR v_row.status = 'LINE_FAILED' THEN
    RAISE EXCEPTION 'Linha indisponível para aplicação.';
  END IF;

  SELECT id INTO v_transaction FROM public.v3_financial_transactions
  WHERE company_id = v_row.company_id AND v3_row_id = v_row.id
  ORDER BY (id::text = coalesce(v_row.applied_result->>'transaction_id', '')) DESC, created_at, id
  LIMIT 1;

  IF v_transaction IS NULL THEN
    v_created := true;
    IF v_client IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.clients WHERE id = v_client AND company_id = v_row.company_id
    ) THEN
      RAISE EXCEPTION 'Cliente fora da empresa da importação.';
    END IF;
    INSERT INTO public.v3_financial_transactions (
      company_id, v3_row_id, type, category, description, amount,
      transaction_date, client_id, service_id, is_personal, revenue_type, notes
    ) VALUES (
      v_row.company_id, v_row.id, p_payload->>'type', p_payload->>'category',
      p_payload->>'description', (p_payload->>'amount')::numeric,
      (p_payload->>'transaction_date')::date, v_client, v_row.resolved_service_id,
      (p_payload->>'is_personal')::boolean, p_payload->>'revenue_type', p_payload->>'notes'
    ) RETURNING id INTO v_transaction;

    UPDATE public.v3_import_rows SET status = 'applied', resolved_client_id = v_client,
      applied_result = jsonb_build_object('transaction_id', v_transaction,
        'provider_id', p_payload->'provider_id', 'applied_at', now(), 'tracked_origin', true)
    WHERE id = v_row.id;
  ELSIF v_row.status IS DISTINCT FROM 'applied'
      OR v_row.applied_result->>'transaction_id' IS DISTINCT FROM v_transaction::text THEN
    UPDATE public.v3_import_rows SET status = 'applied',
      applied_result = coalesce(v_row.applied_result, '{}'::jsonb)
        || jsonb_build_object('transaction_id', v_transaction, 'applied_at', now())
    WHERE id = v_row.id;
  END IF;
  RETURN jsonb_build_object('transaction_id', v_transaction, 'created', v_created);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.apply_v3_financial_row(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.apply_v3_financial_row(uuid, jsonb) TO authenticated, service_role;


-- 20261130000800_track_financial_import_origins.sql

ALTER TABLE public.financial_transactions
  ADD COLUMN v3_origin_row_id uuid UNIQUE,
  ADD COLUMN legacy_origin_import_id uuid,
  ADD COLUMN legacy_origin_row_index integer,
  ADD CONSTRAINT financial_legacy_origin_unique UNIQUE (legacy_origin_import_id, legacy_origin_row_index);


-- 20261130000900_recover_expired_jobs.sql

CREATE FUNCTION public.recover_expired_jobs()
RETURNS void
LANGUAGE sql
SET search_path = ''
AS $$
  -- Repair the acknowledgement for import work already committed by the application.
  UPDATE public.jobs j
  SET status = 'DONE', finished_at = now(), last_error = NULL,
      result = jsonb_build_object('recovered', true)
  WHERE j.status = 'RUNNING' AND coalesce(j.started_at, j.updated_at) < now() - interval '30 minutes'
    AND (
      (j.type = 'import.parse' AND EXISTS (
        SELECT 1 FROM public.imports i WHERE i.company_id = j.company_id
          AND i.id::text = j.payload->>'import_id' AND i.status = 'completed'
      )) OR
      (j.type = 'import.apply_row' AND EXISTS (
        SELECT 1 FROM public.import_rows r WHERE r.company_id = j.company_id
          AND r.id::text = j.payload->>'row_id' AND r.status = 'applied'
      ))
    );

  UPDATE public.jobs
  SET status = CASE WHEN (
        type IN ('noop', 'recovery.refresh', 'returns.refresh', 'reset.cleanup', 'cancel.cleanup')
        OR (type = 'campaign.record' AND payload->>'record_once' = 'true')
      ) AND attempts < max_attempts THEN 'PENDING' ELSE 'FAILED' END,
      finished_at = CASE WHEN (
        type IN ('noop', 'recovery.refresh', 'returns.refresh', 'reset.cleanup', 'cancel.cleanup')
        OR (type = 'campaign.record' AND payload->>'record_once' = 'true')
      ) AND attempts < max_attempts THEN NULL ELSE now() END,
      last_error = 'Prazo de execução expirado. Confira os efeitos antes de reprocessar uma falha.'
  WHERE status = 'RUNNING' AND coalesce(started_at, updated_at) < now() - interval '30 minutes';
$$;

CREATE FUNCTION public.finish_claimed_job(
  p_id uuid, p_attempt integer, p_ok boolean, p_result jsonb DEFAULT NULL, p_error text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE public.jobs
  SET status = CASE WHEN p_ok THEN 'DONE' WHEN attempts >= max_attempts THEN 'FAILED' ELSE 'PENDING' END,
      finished_at = CASE WHEN p_ok OR attempts >= max_attempts THEN now() ELSE NULL END,
      scheduled_at = CASE WHEN NOT p_ok AND attempts < max_attempts
                          THEN now() + (attempts * interval '30 seconds') ELSE scheduled_at END,
      result = CASE WHEN p_ok THEN p_result ELSE result END,
      last_error = CASE WHEN p_ok THEN NULL ELSE p_error END
  WHERE id = p_id AND status = 'RUNNING' AND attempts = p_attempt;
  RETURN FOUND;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.recover_expired_jobs() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.recover_expired_jobs() TO service_role;
REVOKE EXECUTE ON FUNCTION public.finish_claimed_job(uuid, integer, boolean, jsonb, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finish_claimed_job(uuid, integer, boolean, jsonb, text) TO service_role;


-- 20261130001000_financial_reporting.sql

CREATE FUNCTION public.financial_daily_totals(p_company uuid, p_from date DEFAULT NULL, p_to date DEFAULT NULL)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb)
  FROM (
    SELECT transaction_date, type, is_personal, status, sum(amount) AS amount
    FROM public.financial_transactions
    WHERE company_id = p_company
      AND (p_from IS NULL OR transaction_date >= p_from)
      AND (p_to IS NULL OR transaction_date < p_to)
    GROUP BY transaction_date, type, is_personal, status
  ) t;
$$;
CREATE FUNCTION public.company_history_months(p_company uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'financial', coalesce((SELECT jsonb_agg(DISTINCT to_char(transaction_date, 'YYYY-MM'))
      FROM public.financial_transactions WHERE company_id = p_company), '[]'::jsonb),
    'appointments', coalesce((SELECT jsonb_agg(DISTINCT to_char(start_datetime AT TIME ZONE 'UTC', 'YYYY-MM'))
      FROM public.appointments WHERE company_id = p_company), '[]'::jsonb)
  );
$$;
REVOKE EXECUTE ON FUNCTION public.financial_daily_totals(uuid, date, date) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.company_history_months(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.financial_daily_totals(uuid, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.company_history_months(uuid) TO authenticated;


-- 20261130001100_cancel_preserving_billing.sql

CREATE FUNCTION public.cancel_company_preserving_billing(p_actor uuid, p_reason text)
RETURNS void LANGUAGE plpgsql SET search_path = ''
AS $$
DECLARE
  v_company uuid;
  v_cleanup jsonb;
BEGIN
  SELECT company_id INTO v_company FROM public.profiles WHERE id = p_actor;
  IF NOT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = p_actor
    AND company_id = v_company AND role = 'owner') THEN
    RAISE EXCEPTION 'Apenas proprietários podem cancelar a assinatura.';
  END IF;
  PERFORM id FROM public.companies WHERE id = v_company FOR UPDATE;
  IF EXISTS (SELECT 1 FROM public.jobs WHERE company_id = v_company AND type = 'cancel.cleanup') THEN
    RETURN;
  END IF;

  SELECT jsonb_build_object(
    'paths', coalesce((SELECT jsonb_agg(DISTINCT storage_path) FROM (
      SELECT storage_path FROM public.imports WHERE company_id = v_company
      UNION ALL
      SELECT storage_path FROM public.v3_imports WHERE company_id = v_company
    ) files WHERE split_part(storage_path, '/', 1) = v_company::text), '[]'::jsonb),
    'users', coalesce((SELECT jsonb_agg(id ORDER BY (id = p_actor)) FROM public.profiles
      WHERE company_id = v_company), '[]'::jsonb)
  ) INTO v_cleanup;

  UPDATE public.subscriptions SET status = 'CANCELED', canceled_at = now(),
    cancellation_reason = p_reason WHERE company_id = v_company;
  UPDATE public.companies SET active = false WHERE id = v_company;

  DELETE FROM public.v3_row_snapshots WHERE company_id = v_company;
  DELETE FROM public.v3_audit_log WHERE company_id = v_company;
  DELETE FROM public.v3_financial_transactions WHERE company_id = v_company;
  DELETE FROM public.v3_import_rows WHERE company_id = v_company;
  DELETE FROM public.v3_imports WHERE company_id = v_company;
  DELETE FROM public.import_errors WHERE company_id = v_company;
  DELETE FROM public.import_matches WHERE company_id = v_company;
  DELETE FROM public.import_rows WHERE company_id = v_company;
  DELETE FROM public.import_knowledge_base WHERE company_id = v_company;
  DELETE FROM public.imports WHERE company_id = v_company;
  DELETE FROM public.message_logs WHERE company_id = v_company;
  DELETE FROM public.message_queue WHERE company_id = v_company;
  DELETE FROM public.campaigns WHERE company_id = v_company;
  DELETE FROM public.message_templates WHERE company_id = v_company;
  DELETE FROM public.financial_transactions WHERE company_id = v_company;
  DELETE FROM public.providers WHERE company_id = v_company;
  DELETE FROM public.appointments WHERE company_id = v_company;
  DELETE FROM public.return_opportunities WHERE company_id = v_company;
  DELETE FROM public.recovery_tasks WHERE company_id = v_company;
  DELETE FROM public.recovery_opportunities WHERE company_id = v_company;
  DELETE FROM public.client_contacts WHERE company_id = v_company;
  DELETE FROM public.client_behavior_profiles WHERE company_id = v_company;
  DELETE FROM public.offering_behavior_profiles WHERE company_id = v_company;
  DELETE FROM public.payment_behavior_profiles WHERE company_id = v_company;
  DELETE FROM public.notifications WHERE company_id = v_company;
  DELETE FROM public.audit_logs WHERE company_id = v_company;
  DELETE FROM public.clients WHERE company_id = v_company;
  DELETE FROM public.services WHERE company_id = v_company;
  DELETE FROM public.professionals WHERE company_id = v_company;
  DELETE FROM public.company_features WHERE company_id = v_company;
  DELETE FROM public.integrations WHERE company_id = v_company;
  DELETE FROM public.invitations WHERE company_id = v_company;

  UPDATE public.jobs SET status = 'CANCELLED', finished_at = now()
  WHERE company_id = v_company AND status = 'PENDING';
  INSERT INTO public.jobs (company_id, type, payload, max_attempts)
  VALUES (v_company, 'cancel.cleanup', v_cleanup, 8);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.cancel_company_preserving_billing(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_company_preserving_billing(uuid, text) TO service_role;


-- 20261130001200_track_campaign_open_attempts.sql

ALTER TABLE public.campaigns ADD COLUMN open_attempt_count integer
  CHECK (open_attempt_count >= 0);


-- 20261130001300_enforce_public_booking_hours.sql

CREATE FUNCTION public.public_booking_window(p_company uuid, p_day date)
RETURNS TABLE (opens_at timestamptz, closes_at timestamptz, zone text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH configuration AS (
    SELECT coalesce(z.name, 'America/Sao_Paulo') AS tz,
      c.business_hours -> ((ARRAY['mon','tue','wed','thu','fri','sat','sun'])[extract(isodow FROM p_day)::int]) AS hours
    FROM public.companies c
    LEFT JOIN pg_catalog.pg_timezone_names z ON z.name = c.preferences->>'timezone'
    WHERE c.id = p_company AND public.is_company_bookable(c.id)
  )
  SELECT CASE WHEN hours->>'closed' = 'false' AND hours->>'open' ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
      THEN (p_day + (hours->>'open')::time) AT TIME ZONE tz END,
    CASE WHEN hours->>'closed' = 'false' AND hours->>'close' ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
      THEN (p_day + (hours->>'close')::time) AT TIME ZONE tz END,
    tz
  FROM configuration;
$$;
REVOKE EXECUTE ON FUNCTION public.public_booking_window(uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.public_booking_window(uuid, date) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_online_booking(p_data jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_company_id uuid;
  v_zone text;
  v_opens_at timestamptz;
  v_closes_at timestamptz;
  v_client_name text;
  v_client_phone text;
  v_client_email text;
  v_service_ids uuid[];
  v_professional_id uuid;
  v_start_time timestamptz;
  v_notes text;

  v_client_id uuid;
  v_service_id uuid;
  v_service_price numeric(12,2);
  v_service_duration int;
  v_current_start timestamptz;
  v_current_end timestamptz;
  v_phone_norm text;
  v_created_appointments jsonb := '[]'::jsonb;
  v_appt_id uuid;
  v_service_id_text text;
BEGIN
  -- Unpack JSON parameters
  v_company_id := (p_data->>'p_company_id')::uuid;
  v_client_name := p_data->>'p_client_name';
  v_client_phone := p_data->>'p_client_phone';
  v_client_email := p_data->>'p_client_email';
  v_professional_id := (p_data->>'p_professional_id')::uuid;
  v_start_time := (p_data->>'p_start_time')::timestamptz;
  v_notes := p_data->>'p_notes';

  -- Convert JSON array of strings to UUID array
  IF p_data->'p_service_ids' IS NOT NULL AND jsonb_array_length(p_data->'p_service_ids') > 0 THEN
    FOR v_service_id_text IN SELECT jsonb_array_elements_text(p_data->'p_service_ids') LOOP
      v_service_ids := array_append(v_service_ids, v_service_id_text::uuid);
    END LOOP;
  END IF;

  -- 1) Validate company is bookable
  IF NOT public.is_company_bookable(v_company_id) THEN
    RAISE EXCEPTION 'Empresa não está ativa ou não concluiu a configuração inicial.';
  END IF;

  -- 2) Validate inputs
  IF length(COALESCE(v_client_name, '')) < 2 THEN
    RAISE EXCEPTION 'Nome muito curto.';
  END IF;

  IF length(COALESCE(v_client_phone, '')) < 8 THEN
    RAISE EXCEPTION 'Telefone inválido.';
  END IF;

  IF array_length(v_service_ids, 1) IS NULL OR array_length(v_service_ids, 1) = 0 THEN
    RAISE EXCEPTION 'Selecione pelo menos um serviço.';
  END IF;

  IF v_start_time IS NULL OR v_start_time <= now() THEN
    RAISE EXCEPTION 'Selecione um horário futuro.';
  END IF;

  IF v_professional_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.professionals
    WHERE id = v_professional_id AND company_id = v_company_id AND active
  ) THEN
    RAISE EXCEPTION 'Profissional não encontrado ou inativo.';
  END IF;

  SELECT zone INTO v_zone FROM public.public_booking_window(v_company_id, current_date);
  SELECT opens_at, closes_at INTO v_opens_at, v_closes_at
  FROM public.public_booking_window(v_company_id, (v_start_time AT TIME ZONE v_zone)::date);

  IF v_opens_at IS NULL OR v_closes_at IS NULL OR v_start_time < v_opens_at
     OR v_start_time >= v_closes_at OR v_start_time < now() + interval '30 minutes' THEN
    RAISE EXCEPTION 'Horário fora do expediente ou da antecedência mínima.';
  END IF;

  -- Normalize phone
  v_phone_norm := public.normalize_phone(v_client_phone);

  -- 3) Find or create client
  SELECT id INTO v_client_id
    FROM public.clients
   WHERE company_id = v_company_id
     AND (
       phone_api = v_phone_norm
       OR phone = v_client_phone
       OR phone = v_phone_norm
       OR phone_original = v_client_phone
     )
   LIMIT 1;

  IF v_client_id IS NULL THEN
    INSERT INTO public.clients (company_id, name, phone, email, status)
    VALUES (v_company_id, trim(v_client_name), v_client_phone, NULLIF(trim(v_client_email), ''), 'ACTIVE')
    RETURNING id INTO v_client_id;
  END IF;

  -- 4) Create appointments sequentially
  v_current_start := v_start_time;

  FOREACH v_service_id IN ARRAY v_service_ids LOOP
    -- Fetch service details
    SELECT price, duration_minutes INTO v_service_price, v_service_duration
      FROM public.services
     WHERE id = v_service_id AND company_id = v_company_id AND active AND kind = 'SERVICE';

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Serviço não encontrado ou inativo.';
    END IF;

    -- Calculate end time
    v_current_end := v_current_start + (v_service_duration * interval '1 minute');
    IF v_current_end > v_closes_at THEN
      RAISE EXCEPTION 'Os serviços selecionados ultrapassam o horário de fechamento.';
    END IF;

    -- Check if professional is already booked for this slot
    IF v_professional_id IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.appointments
      WHERE company_id = v_company_id
        AND professional_id = v_professional_id
        AND status IN ('SCHEDULED', 'CONFIRMED', 'COMPLETED')
        AND start_datetime < v_current_end
        AND end_datetime > v_current_start
    ) THEN
      RAISE EXCEPTION 'O profissional selecionado já possui um agendamento neste horário.';
    END IF;

    -- Insert appointment
    INSERT INTO public.appointments (
      company_id,
      client_id,
      service_id,
      professional_id,
      start_datetime,
      end_datetime,
      price,
      status,
      source,
      notes
    ) VALUES (
      v_company_id,
      v_client_id,
      v_service_id,
      v_professional_id,
      v_current_start,
      v_current_end,
      v_service_price,
      'SCHEDULED',
      'ONLINE',
      NULLIF(trim(v_notes), '')
    )
    RETURNING id INTO v_appt_id;

    -- Append to return array
    v_created_appointments := v_created_appointments || jsonb_build_object(
      'id', v_appt_id,
      'service_id', v_service_id,
      'start', v_current_start,
      'end', v_current_end
    );

    -- Next appointment starts when this one ends
    v_current_start := v_current_end;
  END LOOP;

  RETURN jsonb_build_object(
    'client_id', v_client_id,
    'appointments', v_created_appointments
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.create_online_booking(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_online_booking(jsonb) TO anon, authenticated, service_role;


-- 20261130001400_require_mfa_for_sensitive_data.sql

CREATE FUNCTION public.session_meets_mfa_requirement()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(auth.jwt()->>'aal' = 'aal2', false)
    OR NOT EXISTS (
      SELECT 1 FROM auth.mfa_factors
      WHERE user_id = auth.uid() AND status = 'verified'
    );
$$;
REVOKE EXECUTE ON FUNCTION public.session_meets_mfa_requirement() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.session_meets_mfa_requirement() TO authenticated;

DO $$
DECLARE
  table_name text;
BEGIN
  FOREACH table_name IN ARRAY ARRAY[
    'clients', 'client_contacts', 'appointments', 'financial_transactions',
    'v3_financial_transactions', 'v3_imports', 'v3_import_rows', 'imports',
    'import_rows', 'subscriptions', 'invoices', 'user_roles'
  ] LOOP
    EXECUTE format(
      'CREATE POLICY require_verified_session ON public.%I AS RESTRICTIVE FOR ALL TO authenticated
         USING ((SELECT public.session_meets_mfa_requirement()))
         WITH CHECK ((SELECT public.session_meets_mfa_requirement()))',
      table_name
    );
  END LOOP;
END;
$$;


-- 20261130001500_make_campaign_jobs_replayable.sql

ALTER TABLE public.campaigns ADD COLUMN origin_job_id uuid UNIQUE;


-- 20261130001600_make_derived_projections_replayable.sql

ALTER TABLE public.appointments ADD COLUMN v3_origin_row_id uuid UNIQUE;
ALTER TABLE public.return_opportunities ADD COLUMN v3_origin_row_id uuid UNIQUE;


-- 20261130001700_replay_v3_learning_once.sql

CREATE FUNCTION public.project_v3_behavior_and_learning(p_row_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_row public.v3_import_rows;
  v_method text;
  v_description text;
  v_amount numeric;
BEGIN
  SELECT * INTO v_row FROM public.v3_import_rows WHERE id = p_row_id FOR UPDATE;
  IF NOT FOUND OR v_actor IS NULL OR NOT public.session_meets_mfa_requirement()
    OR NOT public.has_any_role(v_actor, v_row.company_id, 'owner'::public.app_role,
      'admin'::public.app_role, 'employee'::public.app_role) THEN
    RAISE EXCEPTION 'Projeção indisponível.';
  END IF;
  IF v_row.status <> 'applied'
     OR v_row.applied_result->>'tracked_origin' IS DISTINCT FROM 'true'
     OR v_row.applied_result->>'behavior_learning_completed' = 'true' THEN
    RETURN;
  END IF;

  v_method := nullif(trim(v_row.canonical->>'movement_type'), '');
  v_description := nullif(trim(v_row.canonical->>'description'), '');
  v_amount := abs((v_row.canonical->>'amount')::numeric);

  IF v_method IS NOT NULL THEN
    IF public.has_any_role(v_actor, v_row.company_id, 'owner'::public.app_role, 'admin'::public.app_role) THEN
      INSERT INTO public.payment_behavior_profiles (company_id, payment_method, hits)
      VALUES (v_row.company_id, v_method, 1)
      ON CONFLICT (company_id, payment_method) DO UPDATE
      SET hits = payment_behavior_profiles.hits + 1;
    END IF;
    PERFORM public.learn_pattern(v_row.company_id, 'bank_description', v_method);
  END IF;

  IF EXISTS (SELECT 1 FROM public.services
    WHERE id = v_row.resolved_service_id AND company_id = v_row.company_id) THEN
    IF v_amount > 0 THEN
      PERFORM public.learn_pattern(v_row.company_id, 'amount', to_char(v_amount, 'FM999999999990.00'),
        'service', v_row.resolved_service_id);
    END IF;
    IF v_description IS NOT NULL THEN
      PERFORM public.learn_pattern(v_row.company_id, 'description', v_description,
        'service', v_row.resolved_service_id);
    END IF;
  END IF;

  IF EXISTS (SELECT 1 FROM public.clients
    WHERE id = v_row.resolved_client_id AND company_id = v_row.company_id) THEN
    PERFORM public.refresh_client_behavior_profile(v_row.resolved_client_id);
  END IF;

  UPDATE public.v3_import_rows SET applied_result = applied_result
    || '{"behavior_learning_completed":true}'::jsonb
  WHERE id = v_row.id;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.project_v3_behavior_and_learning(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.project_v3_behavior_and_learning(uuid) TO authenticated;


INSERT INTO supabase_migrations.schema_migrations(version) VALUES
  ('20260616204639'),
  ('20260616205703'),
  ('20260616205733'),
  ('20260617112249'),
  ('20260617120547'),
  ('20260617120947'),
  ('20260617123032'),
  ('20260617131657'),
  ('20260617132209'),
  ('20260617133229'),
  ('20260617183352'),
  ('20260617190728'),
  ('20260617190754'),
  ('20260617193705'),
  ('20260617194332'),
  ('20260617201851'),
  ('20260617201914'),
  ('20260617205916'),
  ('20260618114211'),
  ('20260618114235'),
  ('20260618114312'),
  ('20260618123621'),
  ('20260618123651'),
  ('20260618123722'),
  ('20260618142939'),
  ('20260618153142'),
  ('20260618153805'),
  ('20260618153912'),
  ('20260618155729'),
  ('20260618160846'),
  ('20260619132912'),
  ('20260619182144'),
  ('20260620020158'),
  ('20260620143500'),
  ('20260620150000'),
  ('20260620180000'),
  ('20260620182000'),
  ('20260620183000'),
  ('20260620185000'),
  ('20260620185500'),
  ('20260621190826'),
  ('20260621191237'),
  ('20260621221600'),
  ('20260621222500'),
  ('20260621223500'),
  ('20260622004000'),
  ('20260622005000'),
  ('20260622114300'),
  ('20260626191500'),
  ('20260626193000'),
  ('20260626194000'),
  ('20260626200000'),
  ('20260627135138'),
  ('20260627135434'),
  ('20260627135919'),
  ('20260627142325'),
  ('20260627190000'),
  ('20260627211432'),
  ('20260627225159'),
  ('20260628001936'),
  ('20260628185500'),
  ('20260630120840'),
  ('20260630120928'),
  ('20260701113138'),
  ('20260702124802'),
  ('20260703192000'),
  ('20260703193000'),
  ('20260704121414'),
  ('20260708121509'),
  ('20260709114227'),
  ('20260713121500'),
  ('20260713131519'),
  ('20260807123944'),
  ('20260809154852'),
  ('20261130000100'),
  ('20261130000200'),
  ('20261130000300'),
  ('20261130000400'),
  ('20261130000500'),
  ('20261130000600'),
  ('20261130000700'),
  ('20261130000800'),
  ('20261130000900'),
  ('20261130001000'),
  ('20261130001100'),
  ('20261130001200'),
  ('20261130001300'),
  ('20261130001400'),
  ('20261130001500'),
  ('20261130001600'),
  ('20261130001700');

NOTIFY pgrst, 'reload schema';
COMMIT;
SELECT count(*) AS migracoes_registradas FROM supabase_migrations.schema_migrations;
