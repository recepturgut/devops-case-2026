// Centralised, validated configuration. Every value comes from the environment
// (12-factor); nothing environment-specific or secret is hard-coded here.

if (process.env.NODE_ENV !== "production") {
  // Local development convenience only: read ./.env if it exists.
  // In containers/Kubernetes configuration is injected as env vars.
  try {
    const dotenv = await import("dotenv");
    dotenv.config();
  } catch {
    /* dotenv is optional */
  }
}

function int(name, fallback) {
  const raw = process.env[name];
  if (raw === undefined || raw === "") return fallback;
  const n = Number.parseInt(raw, 10);
  if (Number.isNaN(n)) throw new Error(`Invalid integer for ${name}: ${raw}`);
  return n;
}

const nodeEnv = process.env.NODE_ENV || "development";

// ATLAS_URI is kept as a fallback for backward compatibility with the original project.
const mongoUri = process.env.MONGODB_URI || process.env.ATLAS_URI || "";
if (!mongoUri && nodeEnv === "production") {
  throw new Error("MONGODB_URI must be set in production");
}

const config = Object.freeze({
  nodeEnv,
  port: int("PORT", 5050),
  mongoUri: mongoUri || "mongodb://localhost:27017",
  mongoDb: process.env.MONGODB_DB || "mern_app",
  mongoMaxPoolSize: int("MONGODB_MAX_POOL_SIZE", 20),
  mongoTimeoutMs: int("MONGODB_TIMEOUT_MS", 3000),
  // Empty = CORS disabled (frontend is served from the same origin via reverse proxy).
  corsOrigin: process.env.CORS_ORIGIN || "",
  logLevel: process.env.LOG_LEVEL || "info",
  shutdownTimeoutMs: int("SHUTDOWN_TIMEOUT_MS", 10000),
  appVersion: process.env.APP_VERSION || "dev",
});

export default config;
