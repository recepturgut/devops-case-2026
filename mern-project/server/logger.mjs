// Minimal structured (JSON lines) logger written to stdout/stderr so that the
// container runtime / log collector can pick it up without extra agents.
import config from "./config.mjs";

const LEVELS = { debug: 10, info: 20, warn: 30, error: 40 };
const threshold = LEVELS[config.logLevel] ?? LEVELS.info;

function serializeError(err) {
  if (!(err instanceof Error)) return err;
  return { name: err.name, message: err.message, code: err.code, stack: err.stack };
}

function log(level, msg, fields = {}) {
  if (LEVELS[level] < threshold) return;
  const entry = {
    ts: new Date().toISOString(),
    level,
    service: "backend",
    msg,
    ...fields,
  };
  if (entry.err) entry.err = serializeError(entry.err);
  const line = JSON.stringify(entry);
  if (LEVELS[level] >= LEVELS.error) process.stderr.write(line + "\n");
  else process.stdout.write(line + "\n");
}

const logger = {
  debug: (msg, f) => log("debug", msg, f),
  info: (msg, f) => log("info", msg, f),
  warn: (msg, f) => log("warn", msg, f),
  error: (msg, f) => log("error", msg, f),
};

export default logger;
