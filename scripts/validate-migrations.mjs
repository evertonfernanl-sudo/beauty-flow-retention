import assert from "node:assert/strict";
import { readFile, readdir } from "node:fs/promises";
import { PGlite } from "@electric-sql/pglite";

const directory = "supabase/migrations";
const files = await readdir(directory);
const sql = async (suffix) => {
  const file = files.find((name) => name.endsWith(`_${suffix}.sql`));
  if (!file) throw new Error(`Migração ausente: ${suffix}`);
  return readFile(`${directory}/${file}`, "utf8");
};
const company = "11111111-1111-4111-8111-111111111111";
const other = "22222222-2222-4222-8222-222222222222";
const owner = "33333333-3333-4333-8333-333333333333";
const db = new PGlite();
try {
  const cancellation = await sql("cancel_preserving_billing");
  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
    CREATE TABLE companies(id uuid PRIMARY KEY, active boolean, business_hours jsonb, preferences jsonb);
    CREATE TABLE profiles(id uuid, company_id uuid);
    CREATE TABLE user_roles(user_id uuid, company_id uuid, role text);
    CREATE TABLE jobs(company_id uuid, type text, payload jsonb, status text DEFAULT 'PENDING', finished_at timestamptz, max_attempts integer);
    CREATE TABLE invoices(company_id uuid REFERENCES companies(id), amount numeric);
    CREATE TABLE subscriptions(company_id uuid REFERENCES companies(id), status text, canceled_at timestamptz, cancellation_reason text);
    CREATE TABLE imports(company_id uuid, storage_path text);
    CREATE TABLE v3_imports(company_id uuid, storage_path text);
    CREATE TABLE financial_transactions(company_id uuid, transaction_date date, type text, is_personal boolean, status text, amount numeric);
    CREATE TABLE appointments(company_id uuid, start_datetime timestamptz);
    CREATE FUNCTION is_company_bookable(p_id uuid) RETURNS boolean LANGUAGE sql
    AS $$ SELECT EXISTS (SELECT 1 FROM public.companies WHERE id = p_id AND active) $$;
    INSERT INTO companies VALUES
      ('${company}',true,'{"mon":{"open":"09:00","close":"18:00","closed":false},"sun":{"closed":true}}','{"timezone":"America/Sao_Paulo"}'),
      ('${other}',true,'{}','{}');
    INSERT INTO profiles VALUES ('${owner}','${company}');
    INSERT INTO user_roles VALUES ('${owner}','${company}','owner');
    INSERT INTO invoices VALUES ('${company}',19.99);
    INSERT INTO subscriptions VALUES ('${company}','ACTIVE',null,null);
    INSERT INTO imports VALUES ('${company}','${company}/test.csv'),('${company}','${other}/private.csv');
    INSERT INTO financial_transactions
      SELECT '${company}',date '2024-01-01','INCOME',false,'PAID',9.62 FROM generate_series(1, 1200);
    INSERT INTO financial_transactions VALUES ('${other}','2024-01-01','INCOME',false,'PAID',99);
    ALTER TABLE financial_transactions ENABLE ROW LEVEL SECURITY;
    GRANT SELECT ON financial_transactions, appointments TO authenticated;
    CREATE POLICY fixture_tenant_scope ON financial_transactions TO authenticated
      USING (company_id = '${company}');
  `);
  for (const [, table] of cancellation.matchAll(/DELETE FROM public\.(\w+)/g)) {
    await db.exec(`CREATE TABLE IF NOT EXISTS ${table}(company_id uuid)`);
  }
  await db.exec(await sql("financial_reporting"));
  await db.exec((await sql("enforce_public_booking_hours")).split("CREATE OR REPLACE FUNCTION public.create_online_booking")[0]);
  await db.exec(cancellation);

  await db.exec("SET ROLE authenticated");
  const summary = (await db.query("SELECT financial_daily_totals($1) AS totals",[company])).rows[0].totals;
  assert.equal(summary[0].amount, 11544);
  assert.deepEqual((await db.query("SELECT financial_daily_totals($1) AS totals",[other])).rows[0].totals, []);
  await db.exec("RESET ROLE");
  const monday = (await db.query("SELECT * FROM public_booking_window($1, '2026-11-30')", [company])).rows[0];
  assert.equal(new Date(monday.opens_at).toISOString(), "2026-11-30T12:00:00.000Z");
  assert.equal((await db.query("SELECT opens_at FROM public_booking_window($1, '2026-11-29')", [company])).rows[0].opens_at, null);

  const cancel = () => db.query("SELECT cancel_company_preserving_billing($1, 'teste')", [owner]);
  await cancel();
  await cancel();
  assert.equal((await db.query("SELECT status FROM subscriptions")).rows[0].status, "CANCELED");
  assert.equal(Number((await db.query("SELECT amount FROM invoices")).rows[0].amount), 19.99);
  const jobs = (await db.query("SELECT payload FROM jobs")).rows;
  assert.equal(jobs.length, 1);
  assert.deepEqual(jobs[0].payload.paths, [`${company}/test.csv`]);
  assert.equal((await db.query("SELECT count(*)::int AS n FROM financial_transactions")).rows[0].n, 1);
  await db.exec(`
    CREATE SCHEMA auth;
    CREATE TABLE auth.mfa_factors(user_id uuid, status text);
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql
      AS $$ SELECT nullif(current_setting('test.actor', true), '')::uuid $$;
    CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql
      AS $$ SELECT jsonb_build_object('aal', current_setting('test.aal', true)) $$;
    CREATE TYPE public.app_role AS ENUM ('owner', 'admin', 'employee');
    CREATE FUNCTION public.has_any_role(uuid,uuid,VARIADIC public.app_role[]) RETURNS boolean
      LANGUAGE sql SECURITY DEFINER SET search_path = ''
      AS $$ SELECT EXISTS (SELECT 1 FROM public.user_roles
        WHERE user_id = $1 AND company_id = $2 AND role::public.app_role = ANY($3)) $$;
    CREATE TABLE pattern_calls(id int GENERATED ALWAYS AS IDENTITY);
    CREATE FUNCTION public.learn_pattern(uuid, text, text, text DEFAULT NULL, uuid DEFAULT NULL)
      RETURNS void LANGUAGE sql AS $$ INSERT INTO public.pattern_calls DEFAULT VALUES $$;
    CREATE FUNCTION public.refresh_client_behavior_profile(uuid)
      RETURNS void LANGUAGE sql AS $$ SELECT $$;
    ALTER TABLE v3_import_rows ADD COLUMN id uuid;
    ALTER TABLE v3_import_rows ADD COLUMN status text;
    ALTER TABLE v3_import_rows ADD COLUMN canonical jsonb;
    ALTER TABLE v3_import_rows ADD COLUMN applied_result jsonb;
    ALTER TABLE v3_import_rows ADD COLUMN resolved_service_id uuid;
    ALTER TABLE v3_import_rows ADD COLUMN resolved_client_id uuid;
    ALTER TABLE clients ADD COLUMN id uuid;
    ALTER TABLE services ADD COLUMN id uuid;
    ALTER TABLE payment_behavior_profiles ADD COLUMN payment_method text;
    ALTER TABLE payment_behavior_profiles ADD COLUMN hits int;
    ALTER TABLE payment_behavior_profiles ADD UNIQUE (company_id, payment_method);
    INSERT INTO v3_import_rows(id,company_id,status,canonical,applied_result)
      VALUES ('${other}', '${company}', 'applied', '{"movement_type":"Pix","amount":9.62}', '{"tracked_origin":true}');
    INSERT INTO auth.mfa_factors VALUES ('${owner}','verified');
    SELECT set_config('test.actor','${owner}', false), set_config('test.aal','aal1',false);
  `);
  await db.exec(await sql("require_mfa_for_sensitive_data"));
  await db.exec(await sql("replay_v3_learning_once"));
  const project = () => db.query("SELECT project_v3_behavior_and_learning($1)", [other]);
  await db.exec("SET ROLE authenticated");
  await assert.rejects(project, /indisponível/);
  await db.exec("SELECT set_config('test.aal','aal2',false)");
  await project();
  await project();
  await db.exec("RESET ROLE");
  assert.equal((await db.query("SELECT hits FROM payment_behavior_profiles")).rows[0].hits, 1);
  assert.equal((await db.query("SELECT count(*)::int AS n FROM pattern_calls")).rows[0].n, 1);
  await db.exec(`
    ALTER TABLE jobs ADD COLUMN id uuid DEFAULT gen_random_uuid();
    ALTER TABLE jobs ADD COLUMN started_at timestamptz;
    ALTER TABLE jobs ADD COLUMN updated_at timestamptz DEFAULT now();
    ALTER TABLE jobs ADD COLUMN scheduled_at timestamptz DEFAULT now();
    ALTER TABLE jobs ADD COLUMN attempts int DEFAULT 1;
    ALTER TABLE jobs ADD COLUMN last_error text;
    ALTER TABLE jobs ADD COLUMN result jsonb;
    ALTER TABLE imports ADD COLUMN id uuid;
    ALTER TABLE imports ADD COLUMN status text;
    ALTER TABLE import_rows ADD COLUMN id uuid;
    ALTER TABLE import_rows ADD COLUMN status text;
    INSERT INTO imports (company_id,id,status) VALUES ('${other}','${other}','completed');
    INSERT INTO jobs (company_id,type,payload,status,started_at,max_attempts) VALUES
      ('${other}','import.parse','{"import_id":"${other}"}','RUNNING',now()-interval '31 minutes',3),
      ('${other}','campaign.record','{"record_once":true}','RUNNING',now()-interval '31 minutes',3),
      ('${other}','import.commit','{}','RUNNING',now()-interval '31 minutes',3);
  `);
  await db.exec(await sql("recover_expired_jobs"));
  await db.exec("SELECT recover_expired_jobs()");
  const statuses = (await db.query("SELECT type,status FROM jobs ORDER BY type")).rows;
  assert.deepEqual(statuses, [
    { type: "campaign.record", status: "PENDING" },
    { type: "cancel.cleanup", status: "PENDING" },
    { type: "import.commit", status: "FAILED" },
    { type: "import.parse", status: "DONE" },
  ]);
  console.log("Migrações: total acima da paginação, isolamento, fuso comercial, preservação de cobrança, MFA, reaplicação de projeção e recuperação de jobs.");
} finally {
  await db.close();
}
