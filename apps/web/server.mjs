import path from "node:path";
import { createServer as createHttp } from "node:http";
import { createServer as createHttps } from "node:https";
import { readFileSync } from "node:fs";
import next from "next";

// Custom HTTPS server for OvertChat. Replaces the Next.js standalone entry,
// which only serves plaintext HTTP and has no TLS option. Custom servers and
// `output: "standalone"` cannot be used together, so next.config.ts drops
// standalone and the Dockerfile ships the full build alongside this file.

const dir = path.dirname(new URL(import.meta.url).pathname);
const dev = process.env.NODE_ENV !== "production";
const hostname = process.env.HOSTNAME || "0.0.0.0";
// Bind a port above 1024 so the unprivileged nextjs user can listen; the host
// publishes 443 -> HTTPS_PORT via compose.
const httpsPort = Number(process.env.HTTPS_PORT || 8443);
// Optional plain-HTTP redirect listener. 0 disables it.
const httpPort = Number(process.env.HTTP_PORT || 0);

const tlsOptions = {
  key: readFileSync(process.env.TLS_KEY),
  cert: readFileSync(process.env.TLS_CERT),
};

const app = next({ dev, dir, hostname, port: httpsPort });
const handle = app.getRequestHandler();

app.prepare().then(() => {
  const server = createHttps(tlsOptions, (req, res) => {
    handle(req, res);
  });
  // Chat replies and code-execution runs stream for a long time; do not let
  // Node's default 300s request timeout cut them off.
  server.requestTimeout = 0;
  server.headersTimeout = 0;
  server.keepAliveTimeout = 120000;
  server.listen(httpsPort, hostname, () => {
    console.log(`> OvertChat HTTPS ready on ${hostname}:${httpsPort}`);
  });

  if (httpPort > 0) {
    createHttp((req, res) => {
      const host = (req.headers.host || "").replace(/:\d+$/, "");
      res.writeHead(308, { Location: `https://${host}${req.url}` });
      res.end();
    }).listen(httpPort, hostname);
  }
});
