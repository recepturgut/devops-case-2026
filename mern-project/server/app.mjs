// Express application factory (kept separate from server.mjs so it can be
// tested without binding a port).
import express from "express";
import cors from "cors";
import helmet from "helmet";
import { randomUUID } from "node:crypto";
import config from "./config.mjs";
import logger from "./logger.mjs";
import records from "./routes/record.mjs";
import { probes, apiHealth } from "./routes/healthcheck.mjs";
import { registry, httpRequests, httpDuration } from "./lib/metrics.mjs";
import { HttpError } from "./lib/validation.mjs";

const DB_UNAVAILABLE = new Set([
  "MongoServerSelectionError",
  "MongoNetworkError",
  "MongoNetworkTimeoutError",
  "MongoNotConnectedError",
  "MongoTopologyClosedError",
]);

export function createApp() {
  const app = express();
  app.disable("x-powered-by");
  app.set("trust proxy", 1);
  app.use(helmet());

  // Previously `cors()` allowed every origin. The UI is now served from the same
  // origin through a reverse proxy, so CORS is only enabled for an explicit origin.
  if (config.corsOrigin) {
    app.use(cors({ origin: config.corsOrigin.split(",").map((s) => s.trim()) }));
  }

  // Request id + access log + metrics.
  app.use((req, res, next) => {
    const start = process.hrtime.bigint();
    req.id = req.get("x-request-id") || randomUUID();
    res.set("x-request-id", req.id);
    res.on("finish", () => {
      const seconds = Number(process.hrtime.bigint() - start) / 1e9;
      const route = req.route ? `${req.baseUrl}${req.route.path}` : req.baseUrl || "unmatched";
      const labels = { method: req.method, route, status: String(res.statusCode) };
      httpRequests.inc(labels);
      httpDuration.observe(labels, seconds);
      if (req.path === "/healthz" || req.path === "/readyz" || req.path === "/metrics") return;
      logger.info("http request", {
        request_id: req.id,
        method: req.method,
        path: req.originalUrl,
        route,
        status: res.statusCode,
        duration_ms: Math.round(seconds * 1000),
      });
    });
    next();
  });

  app.use(express.json({ limit: "10kb" }));

  app.use(probes);
  app.get("/metrics", async (req, res) => {
    res.set("Content-Type", registry.contentType);
    res.end(await registry.metrics());
  });

  app.use("/api/healthcheck", apiHealth);
  app.use("/api/record", records);

  app.use((req, res) => res.status(404).json({ error: "not found" }));

  // Central error handler: consistent JSON errors, no stack traces to clients.
  // eslint-disable-next-line no-unused-vars
  app.use((err, req, res, next) => {
    if (err instanceof HttpError) {
      return res.status(err.status).json({ error: err.message, details: err.details });
    }
    if (err.type === "entity.parse.failed") {
      return res.status(400).json({ error: "malformed JSON body" });
    }
    if (err.type === "entity.too.large") {
      return res.status(413).json({ error: "request body too large" });
    }
    if (DB_UNAVAILABLE.has(err.name)) {
      logger.error("database unavailable", { request_id: req.id, err });
      return res.status(503).set("Retry-After", "5").json({ error: "database unavailable" });
    }
    logger.error("unhandled error", { request_id: req.id, err });
    res.status(500).json({ error: "internal server error", request_id: req.id });
  });

  return app;
}
