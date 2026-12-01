import assert from "node:assert/strict";
import { collectPages } from "./paginate";

const values = Array.from({ length: 1_013 }, (_, index) => index);

async function main() {
  const rows = await collectPages(async (from, to) => ({
    data: values.slice(from, Math.min(to + 1, from + 100)),
    error: null,
  }));
  assert.deepEqual(rows, values);

  await assert.rejects(
    collectPages<number>(async () => ({ data: null, error: { message: "Consulta indisponível" } })),
    /Consulta indisponível/,
  );
}

void main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
