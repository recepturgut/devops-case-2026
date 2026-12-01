import { test } from "node:test";
import assert from "node:assert/strict";
import { validateRecord, parseObjectId, HttpError } from "../lib/validation.mjs";

test("accepts a valid record and trims strings", () => {
  const out = validateRecord({ name: "  Ada ", position: "Dev", level: "Senior", extra: "x" });
  assert.deepEqual(out, { name: "Ada", position: "Dev", level: "Senior" });
});

test("rejects missing fields and invalid level", () => {
  assert.throws(() => validateRecord({ name: "", level: "CEO" }), (e) => {
    assert.ok(e instanceof HttpError);
    assert.equal(e.status, 400);
    assert.equal(e.details.length, 3);
    return true;
  });
});

test("rejects operator injection / non-string values", () => {
  assert.throws(() => validateRecord({ name: { $gt: "" }, position: "x", level: "Junior" }), HttpError);
  assert.throws(() => validateRecord([]), HttpError);
});

test("rejects over-long values", () => {
  assert.throws(() => validateRecord({ name: "a".repeat(101), position: "x", level: "Intern" }), HttpError);
});

test("partial mode (PATCH) validates only the fields that are present", () => {
  assert.deepEqual(validateRecord({ level: "Senior" }, { partial: true }), { level: "Senior" });
  assert.throws(() => validateRecord({ level: "CEO" }, { partial: true }), HttpError);
  assert.throws(() => validateRecord({ name: "" }, { partial: true }), HttpError);
  // nothing to update (unknown fields are ignored) -> 400
  assert.throws(() => validateRecord({ extra: "x" }, { partial: true }), (e) => e.status === 400);
});

test("parseObjectId validates the hex form", () => {
  assert.equal(parseObjectId("64b7f0c2a1b2c3d4e5f60718").toHexString(), "64b7f0c2a1b2c3d4e5f60718");
  assert.throws(() => parseObjectId("not-an-id"), HttpError);
  assert.throws(() => parseObjectId("aaaaaaaaaaaa"), HttpError); // 12 chars: accepted by ObjectId.isValid
});
