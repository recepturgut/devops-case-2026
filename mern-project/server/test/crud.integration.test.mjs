// Full CRUD flow against a real MongoDB. Runs only when TEST_MONGODB_URI is set
// (CI provides a MongoDB service container).
import { test, after } from "node:test";
import assert from "node:assert/strict";

const uri = process.env.TEST_MONGODB_URI;

if (!uri) {
  test("CRUD integration (skipped: TEST_MONGODB_URI not set)", { skip: true }, () => {});
} else {
  process.env.MONGODB_URI = uri;
  process.env.MONGODB_DB = `test_${Date.now()}`;
  process.env.LOG_LEVEL = "error";

  const { default: request } = await import("supertest");
  const { createApp } = await import("../app.mjs");
  const { getDb, closeDb } = await import("../db/conn.mjs");
  const app = createApp();
  after(async () => {
    await getDb().dropDatabase();
    await closeDb();
  });

  test("create, read, update, list, delete", async () => {
    const created = await request(app)
      .post("/api/record")
      .send({ name: "Employee1", position: "Position1", level: "Intern" })
      .expect(201);
    const id = created.body._id;
    assert.ok(id);

    const got = await request(app).get(`/api/record/${id}`).expect(200);
    assert.equal(got.body.name, "Employee1");

    const updated = await request(app)
      .patch(`/api/record/${id}`)
      .send({ name: "Employee1", position: "Lead", level: "Senior" })
      .expect(200);
    assert.equal(updated.body.position, "Lead");

    const list = await request(app).get("/api/record").expect(200);
    assert.equal(list.body.length, 1);

    await request(app).delete(`/api/record/${id}`).expect(204);
    await request(app).get(`/api/record/${id}`).expect(404);
    await request(app).delete(`/api/record/${id}`).expect(404);
  });

  test("readiness is OK with a reachable database", async () => {
    await request(app).get("/readyz").expect(200);
  });
}
