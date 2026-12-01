# syntax=docker/dockerfile:1
# Backend API image: production dependencies only, runs as the non-root "node" user (uid 1000).
ARG NODE_IMAGE=node:24.22.3-alpine3.24

# ---- deps: install production dependencies from the lockfile ----
FROM ${NODE_IMAGE} AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm \
    npm ci --omit=dev --ignore-scripts --no-audit --no-fund

# ---- runtime ----
FROM ${NODE_IMAGE} AS runtime
ARG APP_VERSION=dev
# - apk upgrade: pick up Alpine security fixes released after the base image was built
#   (CI blocks images with fixable HIGH/CRITICAL CVEs).
# - npm/npx/corepack/yarn are not needed at runtime: removing them shrinks the image and the CVE surface.
RUN apk upgrade --no-cache \
 && rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack /opt/yarn-* \
           /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /usr/local/bin/yarn /usr/local/bin/yarnpkg
ENV NODE_ENV=production \
    PORT=5050 \
    APP_VERSION=${APP_VERSION}
WORKDIR /app
COPY --from=deps --chown=root:root /app/node_modules ./node_modules
COPY --chown=root:root package.json *.mjs ./
COPY --chown=root:root db ./db
COPY --chown=root:root lib ./lib
COPY --chown=root:root routes ./routes
# Code is owned by root and read-only for the app user; the process cannot modify itself.
USER node
EXPOSE 5050
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=3 \
  CMD wget -qO- http://127.0.0.1:5050/healthz >/dev/null || exit 1
# node runs as PID 1 and handles SIGTERM itself (graceful shutdown in server.mjs).
CMD ["node", "server.mjs"]
