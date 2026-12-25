import { createServer } from "node:http";
import { Catalog } from "./catalog.ts";
import { loadConfig } from "./config.ts";
import { GitHub } from "./github.ts";
import { createHandler } from "./app.ts";
import { Stats } from "./stats.ts";

const config = loadConfig();
const catalog = new Catalog(config, new GitHub(config));
const stats = new Stats(config.dataDir);
const handle = createHandler(config, catalog, stats);

await catalog.restore();
await catalog.refresh();
const timer = setInterval(() => void catalog.refresh(), config.refreshMinutes * 60_000);

const server = createServer((req, res) => {
  handle(req, res).catch((error) => {
    console.error(error);
    if (!res.headersSent) res.writeHead(500, { "Content-Type": "text/plain; charset=utf-8" });
    res.end("Internal error\n");
  });
});
server.listen(config.port, "0.0.0.0", () => console.log(`Listening on :${config.port}, serving ${config.publicUrl}`));

for (const signal of ["SIGTERM", "SIGINT"] as const) {
  process.on(signal, () => {
    clearInterval(timer);
    server.close(() => {
      stats.close();
      process.exit(0);
    });
    setTimeout(() => process.exit(0), 10_000).unref();
  });
}
