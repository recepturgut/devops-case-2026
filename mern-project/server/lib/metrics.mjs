// Prometheus metrics: RED (rate / errors / duration) per route + DB reachability.
import client from "prom-client";

export const registry = new client.Registry();
client.collectDefaultMetrics({ register: registry, prefix: "backend_" });

export const httpRequests = new client.Counter({
  name: "http_requests_total",
  help: "HTTP requests processed",
  labelNames: ["method", "route", "status"],
  registers: [registry],
});

export const httpDuration = new client.Histogram({
  name: "http_request_duration_seconds",
  help: "HTTP request latency",
  labelNames: ["method", "route", "status"],
  buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5],
  registers: [registry],
});

export const dbUp = new client.Gauge({
  name: "backend_mongodb_up",
  help: "1 if the last MongoDB ping succeeded, 0 otherwise",
  registers: [registry],
});
