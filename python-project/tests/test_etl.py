from datetime import datetime, timezone

import mongomock
import pytest

import ETL


def raw_repo(repo_id=1, stars=10, name="repo-a"):
    return {
        "id": repo_id,
        "name": name,
        "full_name": f"octo/{name}",
        "html_url": f"https://github.com/octo/{name}",
        "description": "demo",
        "language": "Python",
        "default_branch": "main",
        "visibility": "public",
        "fork": False,
        "archived": False,
        "stargazers_count": stars,
        "watchers_count": stars,
        "forks_count": 1,
        "open_issues_count": 0,
        "size": 10,
        "topics": ["b", "a"],
        "created_at": "2020-01-01T00:00:00Z",
        "updated_at": "2024-01-01T00:00:00Z",
        "pushed_at": "2024-01-01T00:00:00Z",
        "owner": {"login": "octo"},
        "license": {"spdx_id": "MIT"},
        "private_field_we_do_not_store": "x",
    }


@pytest.fixture(autouse=True)
def mongomock_bulk_shim(monkeypatch):
    # mongomock's bulk_write is not compatible with pymongo>=4.9 (UpdateOne "sort" arg).
    # Replay the same UpdateOne operations one by one; a real-MongoDB run is covered
    # by tests/test_integration.py in CI.
    def bulk_write(self, ops, ordered=True):
        for op in ops:
            self.update_one(op._filter, op._doc, upsert=op._upsert)

    monkeypatch.setattr(mongomock.collection.Collection, "bulk_write", bulk_write)


@pytest.fixture
def col():
    c = mongomock.MongoClient()["db"]["repositories"]
    ETL.ensure_indexes(c)
    return c


def test_transform_keeps_whitelisted_fields_and_parses_dates():
    doc = ETL.transform(raw_repo())
    assert doc["repo_id"] == 1
    assert doc["owner"] == "octo"
    assert doc["license"] == "MIT"
    assert doc["topics"] == ["a", "b"]
    assert doc["created_at"] == datetime(2020, 1, 1, tzinfo=timezone.utc)
    assert "private_field_we_do_not_store" not in doc


def test_first_run_inserts(col):
    res = ETL.load(col, [ETL.transform(raw_repo(1)), ETL.transform(raw_repo(2, name="b"))], "run1")
    assert (res.inserted, res.updated, res.unchanged) == (2, 0, 0)
    assert col.count_documents({}) == 2


def test_rerun_updates_in_place_without_duplicates(col):
    ETL.load(col, [ETL.transform(raw_repo(1, stars=10))], "run1")
    first = col.find_one({"repo_id": 1})

    res = ETL.load(col, [ETL.transform(raw_repo(1, stars=99))], "run2")
    assert (res.inserted, res.updated, res.unchanged) == (0, 1, 0)

    res = ETL.load(col, [ETL.transform(raw_repo(1, stars=99))], "run3")
    assert (res.inserted, res.updated, res.unchanged) == (0, 0, 1)

    assert col.count_documents({}) == 1
    doc = col.find_one({"repo_id": 1})
    assert doc["_id"] == first["_id"]          # same document, updated in place
    assert doc["stargazers_count"] == 99
    assert doc["sync_count"] == 3
    assert doc["first_seen_at"] == first["first_seen_at"]
    assert doc["last_run_id"] == "run3"


def test_duplicate_ids_within_one_batch_are_collapsed(col):
    res = ETL.load(col, [ETL.transform(raw_repo(1)), ETL.transform(raw_repo(1))], "run1")
    assert res.fetched == 1
    assert col.count_documents({}) == 1


class FakeGitHub:
    rate_remaining = "59"

    def __init__(self, repos, fail_for=()):
        self.repos, self.fail_for = repos, fail_for

    def list_repos(self, owner, per_page, max_pages):
        if owner in self.fail_for:
            raise RuntimeError("boom")
        return iter(self.repos)


def test_run_success_and_summary():
    mongo = mongomock.MongoClient()
    cfg = ETL.Config(mongo_uri="mongodb://unused", owners=("octo",))
    assert ETL.run(cfg, mongo=mongo, gh=FakeGitHub([raw_repo(1), raw_repo(2, name="b")])) == 0
    assert ETL.run(cfg, mongo=mongo, gh=FakeGitHub([raw_repo(1), raw_repo(2, name="b")])) == 0
    runs = list(mongo["github_etl"]["etl_runs"].find().sort("finished_at", 1))
    assert runs[0]["inserted"] == 2 and runs[1]["unchanged"] == 2
    assert runs[1]["duplicates"] == 0
    assert mongo["github_etl"]["repositories"].count_documents({}) == 2


def test_run_returns_nonzero_when_an_owner_fails():
    mongo = mongomock.MongoClient()
    cfg = ETL.Config(mongo_uri="mongodb://unused", owners=("octo", "broken"))
    assert ETL.run(cfg, mongo=mongo, gh=FakeGitHub([raw_repo(1)], fail_for=("broken",))) == 1
