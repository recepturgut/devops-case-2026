import config from "./config.mjs";
import logger from "./logger.mjs";
import { createApp } from "./app.mjs";
import { connectWithRetry, ensureIndexes, closeDb } from "./db/conn.mjs";
import { state } from "./routes/healthcheck.mjs";

const app = createApp();

// Start listening immediately: liveness works even while MongoDB is down and
// readiness reports 503 until the database is reachable.
const server = app.listen(config.port, () => {
  logger.info("server listening", { port: config.port, env: config.nodeEnv, version: config.appVersion });
});
// Keep-alive must outlive typical proxy idle timeouts to avoid 502s on reused sockets.
server.keepAliveTimeout = 65000;
server.headersTimeout = 66000;

connectWithRetry()
  .then(() => ensureIndexes())
  .catch((err) => logger.error("index creation failed", { err }));

async function shutdown(signal) {
  if (state.shuttingDown) return;
  state.shuttingDown = true;
  logger.info("shutdown started", { signal });

  const force = setTimeout(() => {
    logger.error("forced shutdown after timeout");
    process.exit(1);
  }, config.shutdownTimeoutMs);
  force.unref();

  server.close(async () => {
    try {
      await closeDb();
      logger.info("shutdown complete");
      process.exit(0);
    } catch (err) {
      logger.error("error during shutdown", { err });
      process.exit(1);
    }
  });
  // Close idle keep-alive sockets so server.close() can finish.
  server.closeIdleConnections?.();
}

process.on("SIGTERM", () => shutdown("SIGTERM"));
process.on("SIGINT", () => shutdown("SIGINT"));
process.on("unhandledRejection", (reason) => {
  logger.error("unhandled promise rejection", { err: reason });
});
process.on("uncaughtException", (err) => {
  logger.error("uncaught exception, exiting", { err });
  process.exit(1);
});
