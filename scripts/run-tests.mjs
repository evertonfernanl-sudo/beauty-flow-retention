import { readdirSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { join } from "node:path";

const files = readdirSync("src", { recursive: true })
  .filter((file) => file.endsWith(".test.ts"))
  .sort();

if (files.length === 0) throw new Error("Nenhum teste encontrado.");
for (const file of files) {
  const result = spawnSync(process.execPath, ["--import", "tsx", join("src", file)], {
    stdio: "inherit",
  });
  if (result.status !== 0) process.exit(result.status ?? 1);
}
console.log(`${files.length} arquivos de teste aprovados.`);
