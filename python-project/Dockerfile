# syntax=docker/dockerfile:1
# ETL image: one-shot batch job (Kubernetes CronJob). Runs as a dedicated non-root user.
# Alpine instead of Debian slim: same Python, far fewer OS packages (and CVEs) to carry.
ARG PYTHON_IMAGE=python:3.12.16-alpine3.24

# ---- build: dependencies into an isolated virtualenv ----
FROM ${PYTHON_IMAGE} AS build
ENV PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
RUN python -m venv /opt/venv
COPY requirements.txt .
# Versions are pinned in requirements.txt (==), so builds are reproducible.
# pip itself is not needed in the runtime venv.
RUN /opt/venv/bin/pip install -r requirements.txt \
 && /opt/venv/bin/pip uninstall -y -q pip

# ---- runtime ----
FROM ${PYTHON_IMAGE} AS runtime
ENV PATH=/opt/venv/bin:$PATH \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1
# Security fixes newer than the base image; no pip at runtime; dedicated user.
RUN apk upgrade --no-cache \
 && python -m pip uninstall -y -q pip \
 && addgroup -S -g 10001 etl \
 && adduser -S -D -H -u 10001 -G etl -s /sbin/nologin etl
COPY --from=build /opt/venv /opt/venv
WORKDIR /app
COPY --chown=root:root ETL.py .
USER 10001
# Exit code is the job result: 0 = ok, 1 = some owners failed, 2 = aborted (see ETL.py).
CMD ["python", "ETL.py"]
