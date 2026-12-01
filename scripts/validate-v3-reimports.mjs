import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { PGlite } from "@electric-sql/pglite";

const db = new PGlite();
const id = (n) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
const company = id(1);
const other = id(2);
const key = (n) => id(100 + n);
const sql = (name) => readFile(`supabase/migrations/${name}.sql`, "utf8");

try {
  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
    CREATE TABLE public.clients (id uuid, company_id uuid);
    CREATE TABLE public.v3_import_rows (
      id uuid PRIMARY KEY, company_id uuid, import_id uuid, row_index int,
      status text, canonical jsonb, applied_result jsonb, resolved_client_id uuid,
      resolved_service_id uuid, possible_duplicate boolean
    );
    CREATE TABLE public.v3_financial_transactions (
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(), company_id uuid, v3_row_id uuid,
      type text, category text, description text, amount numeric, transaction_date date,
      client_id uuid, service_id uuid, is_personal boolean, revenue_type text, notes text,
      created_at timestamptz DEFAULT now()
    );
  `);
  const insert = async (row, importId, companyId, position, amount = 150) => {
    const canonical = { transaction_date: "2026-12-02", description: "Pix de teste", amount };
    await db.query(
      "INSERT INTO public.v3_import_rows (id, company_id, import_id, row_index, status, canonical) VALUES ($1,$2,$3,$4,'OK',$5)",
      [key(row), companyId, id(importId), position, canonical],
    );
  };
  const apply = async (row, amount = 150) => (
    await db.query("SELECT public.apply_v3_financial_row($1, $2) AS result", [
      key(row),
      { type: "INCOME", transaction_date: "2026-12-02", description: "Pix de teste", amount, is_personal: false },
    ])
  ).rows[0].result;
  const flag = async (importId) => (
    await db.query("SELECT public.flag_v3_reimported_rows($1) AS count", [id(importId)])
  ).rows[0].count;

  await db.exec(await sql("20261130000700_apply_v3_financial_row_once"));
  await insert(1, 10, company, 1);
  const original = await apply(1);
  await db.exec(await sql("20261201000100_deduplicate_v3_reimports"));

  assert.deepEqual(await apply(1), { transaction_id: original.transaction_id, created: false });
  await insert(2, 11, company, 1);
  assert.equal(await flag(11), 1);
  assert.equal((await apply(2)).duplicate, true);

  await insert(3, 12, company, 1);
  await insert(4, 12, company, 2, 200);
  await insert(5, 12, company, 3);
  assert.equal(await flag(12), 1);
  assert.equal((await apply(4, 200)).created, true);
  assert.equal((await apply(5)).created, true);

  await insert(6, 13, company, 1);
  await insert(7, 13, company, 2);
  assert.equal((await apply(6)).duplicate, true);
  assert.equal((await apply(7)).duplicate, true);

  await insert(8, 14, other, 1);
  assert.equal(await flag(14), 0);
  assert.equal((await apply(8)).created, true);
  const { rows } = await db.query("SELECT sum(amount)::int AS total FROM public.v3_financial_transactions WHERE company_id = $1", [company]);
  assert.equal(rows[0].total, 500);
  console.log("SIE V3: reenvio idêntico, arquivo ampliado, ocorrências iguais e isolamento por empresa aprovados.");
} finally {
  await db.close();
}
