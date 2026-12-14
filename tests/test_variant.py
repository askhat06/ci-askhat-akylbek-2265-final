"""Tests for the changes made for this deployment's variant (Exam seating, GCP)."""

import json
import logging

import pytest
from fastapi.testclient import TestClient

from app.logs import JsonFormatter
from app.main import create_app, trace_from_header
from app.security import check_password
from app.storage import GCSStorage

GOOD_KEY = "x" * 40


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRET_KEY", GOOD_KEY)
    monkeypatch.setenv("DB_URL", "sqlite://")
    monkeypatch.setenv("STORAGE_BACKEND", "local")
    monkeypatch.setenv("BUCKET", str(tmp_path / "uploads"))
    monkeypatch.setenv("PASSWORD_MIN_LENGTH", "12")
    monkeypatch.setenv("PASSWORD_REQUIRE_SYMBOL", "false")
    with TestClient(create_app()) as c:
        yield c


def test_variant_password_policy_min12_no_symbol(client):
    ok = client.post("/api/admin/check-password", json={"password": "ExamSeating2026"}).json()
    assert ok["ok"] is True
    assert ok["require_symbol"] is False
    assert "has_symbol" not in ok["rules"]
    short = client.post("/api/admin/check-password", json={"password": "Exam2026abc"}).json()  # 11 chars
    assert short["ok"] is False
    assert short["rules"]["min_length"] is False


def test_symbol_rule_still_available():
    assert check_password("ExamSeating2026", require_symbol=True)["rules"]["has_symbol"] is False
    assert check_password("ExamSeating2026!", require_symbol=True)["ok"] is True


def test_generated_db_passwords_match_policy():
    # Terraform random_password: length 24, upper+lower+numeric, no specials.
    sample = "Q7mT2vXkP9rLw4ZbN8cHd3Fs"
    assert check_password(sample, min_length=12, require_symbol=False)["ok"] is True


def test_attachments_use_prefix(client, tmp_path):
    item_id = client.post("/api/items", json={"title": "Room 101 seating plan"}).json()["id"]
    client.post(f"/api/items/{item_id}/attachment", files={"file": ("plan.csv", b"seat,student", "text/csv")})
    stored = list((tmp_path / "uploads").rglob("*"))
    files = [p for p in stored if p.is_file()]
    assert len(files) == 1
    assert files[0].relative_to(tmp_path / "uploads").parts[:3] == ("attachments", "items", str(item_id))


def test_attachment_url_local_falls_back_to_api(client):
    item_id = client.post("/api/items", json={"title": "x"}).json()["id"]
    assert client.get(f"/api/items/{item_id}/attachment/url").status_code == 404
    client.post(f"/api/items/{item_id}/attachment", files={"file": ("a.txt", b"hi", "text/plain")})
    body = client.get(f"/api/items/{item_id}/attachment/url").json()
    assert body == {"url": f"/api/items/{item_id}/attachment", "signed": False, "expires_in": None}


def test_request_id_from_load_balancer_trace(client):
    r = client.get("/healthz", headers={"X-Cloud-Trace-Context": "105445aa7843bc8bf206b12000100000/1;o=1"})
    assert r.headers["x-request-id"] == "105445aa7843bc8bf206b12000100000"
    assert client.get("/healthz", headers={"x-request-id": "abc"}).headers["x-request-id"] == "abc"


def test_trace_header_parsing():
    assert trace_from_header(None) is None
    assert trace_from_header("bad value with spaces/1") is None
    assert trace_from_header("abc123/7;o=1") == "abc123"


def test_json_log_has_severity():
    record = logging.LogRecord("campus", logging.WARNING, __file__, 1, "hello", None, None)
    data = json.loads(JsonFormatter().format(record))
    assert data["severity"] == "WARNING"


class _Blob:
    def __init__(self, behaviour):
        self.behaviour = behaviour

    def exists(self):
        if isinstance(self.behaviour, Exception):
            raise self.behaviour
        return self.behaviour


class _Bucket:
    def __init__(self, behaviour):
        self.behaviour = behaviour
        self.keys = []

    def blob(self, key):
        self.keys.append(key)
        return _Blob(self.behaviour)


@pytest.mark.parametrize(("behaviour", "expected"), [(False, True), (True, True), (PermissionError("403"), False)])
def test_gcs_readiness_probe_is_object_level(behaviour, expected):
    storage = GCSStorage.__new__(GCSStorage)  # skip the real client
    storage.prefix = "attachments/"
    storage.bucket = _Bucket(behaviour)
    assert storage.check() is expected
    assert storage.bucket.keys == ["attachments/.readyz"]
