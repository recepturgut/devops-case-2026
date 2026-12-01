// HTTP-level tests that do not need a database: MongoDB is pointed at a closed
// port so we can also verify the "database down" behaviour.
import { test, after } from "node:test";
import assert from "node:assert/strict";

process.env.MONGODB_URI = "mongodb://127.0.0.1:1/?directConnection=true";
process.env.MONGODB_TIMEOUT_MS = "300";
process.env.LOG_LEVEL = "error";

const { default: request } = await import("supertest");
const { createApp } = await import("../app.mjs");
const { closeDb } = await import("../db/conn.mjs");
const app = createApp();
after(() => closeDb());

test("liveness does not depend on the database", async () => {
  await request(app).get("/healthz").expect(200);
});

test("readiness fails when the database is unreachable", async () => {
  const res = await request(app).get("/readyz").expect(503);
  assert.equal(res.body.db, "down");
});

test("API returns 503 (not a crash/hang) when the database is unreachable", async () => {
  const res = await request(app).get("/api/record").expect(503);
  assert.equal(res.body.error, "database unavailable");
  assert.equal(res.headers["retry-after"], "5");
});

test("invalid id is rejected with 400 before touching the database", async () => {
  await request(app).get("/api/record/not-an-id").expect(400);
});

test("invalid payload is rejected with 400", async () => {
  const res = await request(app).post("/api/record").send({ name: "x" }).expect(400);
  assert.equal(res.body.error, "validation failed");
});

test("malformed JSON is rejected with 400", async () => {
  await request(app).post("/api/record").set("Content-Type", "application/json").send("{bad").expect(400);
});

test("unknown routes return JSON 404 and security headers are set", async () => {
  const res = await request(app).get("/nope").expect(404);
  assert.equal(res.headers["x-powered-by"], undefined);
  assert.equal(res.headers["x-content-type-options"], "nosniff");
});

test("metrics endpoint exposes Prometheus metrics", async () => {
  const res = await request(app).get("/metrics").expect(200);
  assert.match(res.text, /http_requests_total/);
});
