"""Runs the real load path (bulk_write + unique index) against MongoDB.

Enabled only when TEST_MONGODB_URI is set (CI starts a MongoDB service container).
"""
import os
import uuid

import pytest
from pymongo import MongoClient
from pymongo.errors import DuplicateKeyError

import ETL
from tests.test_etl import raw_repo

URI = os.getenv("TEST_MONGODB_URI")
pytestmark = pytest.mark.skipif(not URI, reason="TEST_MONGODB_URI not set")


@pytest.fixture
def col():
    client = MongoClient(URI, serverSelectionTimeoutMS=5000)
    db = client[f"etl_test_{uuid.uuid4().hex[:8]}"]
    c = db["repositories"]
    ETL.ensure_indexes(c)
    yield c
    client.drop_database(db.name)


def test_upsert_is_idempotent_on_real_mongodb(col):
    ETL.load(col, [ETL.transform(raw_repo(1, stars=1))], "r1")
    res = ETL.load(col, [ETL.transform(raw_repo(1, stars=2))], "r2")
    assert (res.inserted, res.updated) == (0, 1)
    assert col.count_documents({}) == 1
    assert col.find_one({"repo_id": 1})["sync_count"] == 2


def test_unique_index_rejects_duplicates(col):
    col.insert_one({"repo_id": 42})
    with pytest.raises(DuplicateKeyError):
        col.insert_one({"repo_id": 42})
