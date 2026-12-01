import express from "express";
import config from "../config.mjs";
import { pingDb } from "../db/conn.mjs";
import { dbUp } from "../lib/metrics.mjs";

// state.shuttingDown is flipped on SIGTERM so readiness fails immediately and
// Kubernetes stops routing new traffic before the server closes.
export const state = { shuttingDown: false };

async function dbStatus() {
  try {
    await pingDb();
    dbUp.set(1);
    return "up";
  } catch {
    dbUp.set(0);
    return "down";
  }
}

// Probes (internal, not proxied by the frontend).
export const probes = express.Router();

// Liveness: is the process able to serve HTTP at all? It must NOT depend on
// MongoDB, otherwise a DB outage would make Kubernetes restart every backend
// pod in a loop without fixing anything.
probes.get("/healthz", (req, res) => {
  res.status(200).json({ status: "ok" });
});

// Readiness: can this pod do useful work right now?
probes.get("/readyz", async (req, res) => {
  if (state.shuttingDown) return res.status(503).json({ status: "shutting_down" });
  const db = await dbStatus();
  res.status(db === "up" ? 200 : 503).json({ status: db === "up" ? "ready" : "not_ready", db });
});

// Human-facing status used by the UI home page (/api/healthcheck).
export const apiHealth = express.Router();
apiHealth.get("/", async (req, res) => {
  const db = await dbStatus();
  res.status(db === "up" ? 200 : 503).json({
    message: db === "up" ? "OK" : "DEGRADED",
    db,
    version: config.appVersion,
    uptime: process.uptime(),
    timestamp: Date.now(),
  });
});
