// MongoDB connection management.
//
// Original problems fixed here:
//  - a failed connect left `conn` undefined and the process crashed on `conn.db(...)`
//  - the database name was hard-coded ("sample_training")
//  - no timeouts: requests hung ~30s when MongoDB was unreachable
//
// The driver keeps a connection pool and reconnects transparently; we only
// need fast-failing timeouts, a background initial connect with retry and a
// cheap ping for the readiness probe.
import { MongoClient } from "mongodb";
import config from "../config.mjs";
import logger from "../logger.mjs";

const client = new MongoClient(config.mongoUri, {
  appName: "mern-backend",
  maxPoolSize: config.mongoMaxPoolSize,
  serverSelectionTimeoutMS: config.mongoTimeoutMs,
  connectTimeoutMS: config.mongoTimeoutMs,
});

const db = client.db(config.mongoDb);
let stopping = false;

export function getDb() {
  return db;
}

export async function connectWithRetry({ maxDelayMs = 30000 } = {}) {
  let attempt = 0;
  while (!stopping) {
    attempt += 1;
    try {
      await client.connect();
      await db.command({ ping: 1 });
      logger.info("mongodb connected", { db: config.mongoDb, attempt });
      return;
    } catch (err) {
      const delay = Math.min(1000 * 2 ** (attempt - 1), maxDelayMs);
      logger.error("mongodb connection failed, retrying", {
        attempt,
        retry_in_ms: delay,
        err: { name: err.name, message: err.message },
      });
      await new Promise((r) => setTimeout(r, delay));
    }
  }
}

export async function pingDb(timeoutMs = 2000) {
  let timer;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error("mongodb ping timeout")), timeoutMs);
  });
  try {
    await Promise.race([db.command({ ping: 1 }), timeout]);
    return true;
  } finally {
    clearTimeout(timer);
  }
}

export async function ensureIndexes() {
  // Cheap, idempotent; supports the default sort of the list endpoint.
  await db.collection("records").createIndex({ name: 1 });
}

export async function closeDb() {
  stopping = true;
  await client.close();
}
