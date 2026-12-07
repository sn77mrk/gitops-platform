from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_healthz_ok():
    r = client.get("/healthz")
    assert r.status_code == 200
    body = r.json()
    assert body["status"] == "ok"
    assert set(body) == {"status", "version", "environment"}


def test_environment_comes_from_env(monkeypatch):
    monkeypatch.setenv("APP_ENV", "prod")
    assert client.get("/healthz").json()["environment"] == "prod"


def test_order_id_must_be_integer():
    assert client.get("/orders/abc").status_code == 422
    assert client.get("/orders/7").json() == {"order_id": 7, "status": "created"}
