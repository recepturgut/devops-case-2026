import { ObjectId } from "mongodb";

export const LEVELS = Object.freeze(["Intern", "Junior", "Senior"]);
const MAX_LEN = 100;

export class HttpError extends Error {
  constructor(status, message, details) {
    super(message);
    this.status = status;
    this.details = details;
  }
}

export function parseObjectId(id) {
  // ObjectId.isValid() also accepts any 12-byte string, so check the hex form explicitly.
  if (typeof id !== "string" || !/^[a-f0-9]{24}$/i.test(id)) {
    throw new HttpError(400, "invalid record id");
  }
  return new ObjectId(id);
}

/**
 * Validates and normalises a record payload. Only whitelisted fields are kept,
 * so clients cannot inject arbitrary fields or MongoDB operators.
 *
 * partial=true (PATCH): only the fields present in the body are validated and
 * returned, but at least one of them must be present.
 */
export function validateRecord(body, { partial = false } = {}) {
  const errors = [];
  if (body === null || typeof body !== "object" || Array.isArray(body)) {
    throw new HttpError(400, "request body must be a JSON object");
  }
  const skip = (field) => partial && !Object.hasOwn(body, field);

  const out = {};
  for (const field of ["name", "position"]) {
    if (skip(field)) continue;
    const value = body[field];
    if (typeof value !== "string" || value.trim() === "") {
      errors.push(`${field} is required`);
    } else if (value.trim().length > MAX_LEN) {
      errors.push(`${field} must be at most ${MAX_LEN} characters`);
    } else {
      out[field] = value.trim();
    }
  }

  if (skip("level")) {
    // not part of this partial update
  } else if (!LEVELS.includes(body.level)) {
    errors.push(`level must be one of: ${LEVELS.join(", ")}`);
  } else {
    out.level = body.level;
  }

  if (partial && errors.length === 0 && Object.keys(out).length === 0) {
    errors.push("at least one of name, position, level is required");
  }
  if (errors.length) throw new HttpError(400, "validation failed", errors);
  return out;
}
