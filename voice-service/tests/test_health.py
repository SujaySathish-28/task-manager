from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_health_returns_ok():
    response = client.get("/health")
    assert response.status_code == 200
    body = response.json()
    assert body == {
        "status": "ok",
        "service": "taskflow-voice-service",
        "aiConfigured": False,
        "assistantConfigured": False,
        "llmProvider": None,
        "sttConfigured": True,
        "sttProvider": "local",
        "ttsConfigured": False,
        "ttsProvider": None,
    }


def test_health_does_not_require_auth():
    response = client.get("/health")
    assert response.headers.get("set-cookie") is None