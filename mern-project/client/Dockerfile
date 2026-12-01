# syntax=docker/dockerfile:1
# Frontend image: React build served by unprivileged nginx (uid 101, port 8080).
# nginx also reverse-proxies /api/ to the backend, so the browser only ever talks to one origin.
ARG NODE_IMAGE=node:24.22.3-alpine3.24
# Mainline branch: 1.30.6 (stable) has open CRITICAL CVEs fixed in 1.30.7, which is not
# published as an image yet; 1.31.7 is not affected.
ARG NGINX_IMAGE=nginxinc/nginx-unprivileged:1.31.7-alpine3.24

# ---- build: compile the static bundle ----
FROM ${NODE_IMAGE} AS build
WORKDIR /src
# The Cypress binary (~500 MB) is only needed for e2e tests, never for the image.
ENV CYPRESS_INSTALL_BINARY=0 \
    CI=true \
    GENERATE_SOURCEMAP=false
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm \
    npm ci --no-audit --no-fund
COPY public ./public
COPY src ./src
# The API base is relative ("/api"), so the same bundle works in every environment;
# where /api goes is decided at runtime by BACKEND_URL (see nginx template).
RUN npm run build

# ---- runtime ----
FROM ${NGINX_IMAGE} AS runtime
# - apk upgrade: Alpine security fixes newer than the base image.
# - remove dynamic modules and curl we never use (smaller CVE surface; healthcheck uses busybox wget).
# - drop the stock site; ours is rendered from the template by the image's envsubst entrypoint.
USER root
RUN apk upgrade --no-cache \
 && apk del --no-cache nginx-module-geoip nginx-module-image-filter nginx-module-njs nginx-module-xslt curl \
 && rm -f /etc/nginx/conf.d/default.conf
USER 101
ENV BACKEND_URL=http://backend:5050 \
    NGINX_ENVSUBST_FILTER=^BACKEND_URL$
COPY --chown=root:root nginx/default.conf.template /etc/nginx/templates/default.conf.template
COPY --from=build --chown=root:root /src/build /usr/share/nginx/html
EXPOSE 8080
HEALTHCHECK --interval=15s --timeout=3s --start-period=5s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8080/healthz >/dev/null || exit 1
