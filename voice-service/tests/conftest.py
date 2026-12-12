import pytest

from app.config import settings


@pytest.fixture(autouse=True)
def offline_providers(monkeypatch):
    """Keep unit tests deterministic and free of network calls."""
    monkeypatch.setattr(settings, "llm_provider", "")
    monkeypatch.setattr(settings, "llm_model", "")
    monkeypatch.setattr(settings, "llm_api_key", "")
    monkeypatch.setattr(settings, "llm_api_url", "")
    monkeypatch.setattr(settings, "stt_provider", "local")
    monkeypatch.setattr(settings, "tts_provider", "")
    monkeypatch.setattr(settings, "elevenlabs_api_key", "")
