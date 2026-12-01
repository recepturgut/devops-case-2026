"""GitHub repositories -> MongoDB ETL.

Extract : list public repositories of one or more GitHub users/organisations
          through the GitHub REST API (paginated, with retries and timeouts).
Transform: keep a stable, documented subset of fields.
Load    : idempotent upsert into MongoDB keyed by the immutable GitHub
          repository id (`repo_id`, unique index). Re-running the job updates
          existing documents instead of inserting duplicates.

Designed to run as a Kubernetes CronJob: all configuration comes from
environment variables, logs are JSON lines on stdout and the exit code is
non-zero on failure so the Job is marked failed (and alerts can fire).
"""

from __future__ import annotations

import hashlib
import json
import logging
import os
import sys
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any, Iterable, Iterator

import requests
from pymongo import ASCENDING, MongoClient, UpdateOne
from pymongo.collection import Collection
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry

GITHUB_API = os.getenv("GITHUB_API_URL", "https://api.github.com").rstrip("/")

# Fields copied from the GitHub API response. `id` is stored as `repo_id`.
REPO_FIELDS = (
    "name",
    "full_name",
    "html_url",
    "description",
    "language",
    "default_branch",
    "visibility",
    "fork",
    "archived",
    "stargazers_count",
    "watchers_count",
    "forks_count",
    "open_issues_count",
    "size",
    "topics",
    "created_at",
    "updated_at",
    "pushed_at",
)


# --------------------------------------------------------------------------- logging
class JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        entry = {
            "ts": datetime.now(timezone.utc).isoformat(),
            "level": record.levelname.lower(),
            "service": "github-etl",
            "msg": record.getMessage(),
        }
        entry.update(getattr(record, "fields", {}))
        if record.exc_info:
            entry["error"] = self.formatException(record.exc_info)
        return json.dumps(entry, default=str)


log = logging.getLogger("etl")


def setup_logging(level: str) -> None:
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(JsonFormatter())
    log.handlers[:] = [handler]
    log.setLevel(level.upper())
    log.propagate = False


def info(msg: str, **fields: Any) -> None:
    log.info(msg, extra={"fields": fields})


# --------------------------------------------------------------------------- config
@dataclass(frozen=True)
class Config:
    mongo_uri: str
    mongo_db: str = "github_etl"
    collection: str = "repositories"
    owners: tuple[str, ...] = ("kubernetes",)
    github_token: str | None = None
    max_pages: int = 5
    per_page: int = 100
    http_timeout: float = 15.0
    log_level: str = "INFO"

    @staticmethod
    def from_env() -> "Config":
        uri = os.getenv("MONGODB_URI")
        if not uri:
            raise SystemExit("MONGODB_URI is required")
        owners = tuple(o.strip() for o in os.getenv("GITHUB_OWNERS", "kubernetes").split(",") if o.strip())
        if not owners:
            raise SystemExit("GITHUB_OWNERS must contain at least one user/org")
        return Config(
            mongo_uri=uri,
            mongo_db=os.getenv("MONGODB_DB", "github_etl"),
            collection=os.getenv("MONGODB_COLLECTION", "repositories"),
            owners=owners,
            github_token=os.getenv("GITHUB_TOKEN") or None,
            max_pages=int(os.getenv("GITHUB_MAX_PAGES", "5")),
            per_page=min(int(os.getenv("GITHUB_PER_PAGE", "100")), 100),
            http_timeout=float(os.getenv("HTTP_TIMEOUT_SECONDS", "15")),
            log_level=os.getenv("LOG_LEVEL", "INFO"),
        )


# --------------------------------------------------------------------------- extract
class GitHubClient:
    def __init__(self, token: str | None, timeout: float, session: requests.Session | None = None):
        self.timeout = timeout
        self.session = session or requests.Session()
        retry = Retry(
            total=4,
            backoff_factor=2,
            status_forcelist=(429, 500, 502, 503, 504),
            allowed_methods=("GET",),
            respect_retry_after_header=True,
        )
        self.session.mount("https://", HTTPAdapter(max_retries=retry))
        self.session.headers.update(
            {
                "Accept": "application/vnd.github+json",
                "X-GitHub-Api-Version": "2022-11-28",
                "User-Agent": "github-repo-etl",
            }
        )
        if token:
            self.session.headers["Authorization"] = f"Bearer {token}"
        self.rate_remaining: str | None = None

    def list_repos(self, owner: str, per_page: int, max_pages: int) -> Iterator[dict]:
        # /users/{owner}/repos works for both users and organisations.
        url: str | None = f"{GITHUB_API}/users/{owner}/repos"
        params: dict | None = {"per_page": per_page, "type": "owner", "sort": "full_name"}
        page = 0
        while url and page < max_pages:
            page += 1
            resp = self.session.get(url, params=params, timeout=self.timeout)
            self.rate_remaining = resp.headers.get("X-RateLimit-Remaining")
            if resp.status_code == 403 and self.rate_remaining == "0":
                reset = resp.headers.get("X-RateLimit-Reset")
                raise RuntimeError(f"GitHub rate limit exhausted (resets at epoch {reset}); set GITHUB_TOKEN")
            resp.raise_for_status()
            data = resp.json()
            if not isinstance(data, list):
                raise RuntimeError(f"unexpected GitHub response for {owner}: {str(data)[:200]}")
            yield from data
            url = resp.links.get("next", {}).get("url")
            params = None  # the "next" link already contains the query string


# --------------------------------------------------------------------------- transform
def _parse_ts(value: str | None) -> datetime | None:
    if not value:
        return None
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def transform(raw: dict) -> dict:
    doc = {f: raw.get(f) for f in REPO_FIELDS}
    doc["repo_id"] = int(raw["id"])
    doc["owner"] = (raw.get("owner") or {}).get("login")
    doc["license"] = (raw.get("license") or {}).get("spdx_id")
    for ts in ("created_at", "updated_at", "pushed_at"):
        doc[ts] = _parse_ts(doc[ts])
    doc["topics"] = sorted(doc.get("topics") or [])
    doc["content_hash"] = content_hash(doc)
    return doc


def content_hash(doc: dict) -> str:
    payload = json.dumps({k: v for k, v in doc.items() if k != "content_hash"}, sort_keys=True, default=str)
    return hashlib.sha256(payload.encode()).hexdigest()


# --------------------------------------------------------------------------- load
@dataclass
class LoadResult:
    fetched: int = 0
    inserted: int = 0
    updated: int = 0
    unchanged: int = 0
    errors: list[str] = field(default_factory=list)


def ensure_indexes(col: Collection) -> None:
    # The unique index is what makes duplicates impossible even if two runs overlap.
    col.create_index([("repo_id", ASCENDING)], unique=True, name="uniq_repo_id")
    col.create_index([("full_name", ASCENDING)], name="full_name")


def load(col: Collection, docs: Iterable[dict], run_id: str, now: datetime | None = None) -> LoadResult:
    now = now or datetime.now(timezone.utc)
    docs = list({d["repo_id"]: d for d in docs}.values())  # de-duplicate within the batch
    result = LoadResult(fetched=len(docs))
    if not docs:
        return result

    existing = {
        d["repo_id"]: d.get("content_hash")
        for d in col.find({"repo_id": {"$in": [d["repo_id"] for d in docs]}}, {"repo_id": 1, "content_hash": 1})
    }

    ops = []
    for doc in docs:
        prev = existing.get(doc["repo_id"])
        if prev is None:
            result.inserted += 1
        elif prev != doc["content_hash"]:
            result.updated += 1
        else:
            result.unchanged += 1
        ops.append(
            UpdateOne(
                {"repo_id": doc["repo_id"]},
                {
                    "$set": {**doc, "last_synced_at": now, "last_run_id": run_id},
                    "$setOnInsert": {"first_seen_at": now},
                    "$inc": {"sync_count": 1},
                },
                upsert=True,
            )
        )
    col.bulk_write(ops, ordered=False)
    return result


# --------------------------------------------------------------------------- main
def run(cfg: Config, mongo: MongoClient | None = None, gh: GitHubClient | None = None) -> int:
    run_id = uuid.uuid4().hex[:12]
    started = time.monotonic()
    info("etl run started", run_id=run_id, owners=list(cfg.owners), authenticated=bool(cfg.github_token))

    mongo = mongo or MongoClient(cfg.mongo_uri, serverSelectionTimeoutMS=5000, appName="github-etl")
    db = mongo[cfg.mongo_db]
    col = db[cfg.collection]
    ensure_indexes(col)
    gh = gh or GitHubClient(cfg.github_token, cfg.http_timeout)

    total = LoadResult()
    for owner in cfg.owners:
        try:
            raw = list(gh.list_repos(owner, cfg.per_page, cfg.max_pages))
            res = load(col, (transform(r) for r in raw), run_id)
            info(
                "owner processed",
                run_id=run_id,
                owner=owner,
                fetched=res.fetched,
                inserted=res.inserted,
                updated=res.updated,
                unchanged=res.unchanged,
                github_rate_remaining=gh.rate_remaining,
            )
            for k in ("fetched", "inserted", "updated", "unchanged"):
                setattr(total, k, getattr(total, k) + getattr(res, k))
        except Exception as exc:  # keep going with the other owners, fail the run at the end
            total.errors.append(f"{owner}: {exc}")
            log.error("owner failed", exc_info=True, extra={"fields": {"run_id": run_id, "owner": owner}})

    docs_in_db = col.count_documents({})
    distinct_ids = len(col.distinct("repo_id"))
    status = "failed" if total.errors else "success"
    summary = {
        "run_id": run_id,
        "status": status,
        "fetched": total.fetched,
        "inserted": total.inserted,
        "updated": total.updated,
        "unchanged": total.unchanged,
        "documents_in_collection": docs_in_db,
        "distinct_repo_ids": distinct_ids,
        "duplicates": docs_in_db - distinct_ids,
        "duration_seconds": round(time.monotonic() - started, 2),
        "errors": total.errors,
    }
    db["etl_runs"].insert_one({**summary, "finished_at": datetime.now(timezone.utc)})
    (log.error if total.errors else log.info)("etl run finished", extra={"fields": summary})
    return 1 if total.errors else 0


def main() -> int:
    cfg = Config.from_env()
    setup_logging(cfg.log_level)
    try:
        return run(cfg)
    except Exception:
        log.critical("etl run aborted", exc_info=True)
        return 2


if __name__ == "__main__":
    sys.exit(main())
