import asyncio

import pytest
from fastapi import HTTPException

from app.config import settings
from app.services import tts


class _Response:
    status_code = 200
    content = b"mp3-audio"


class _Client:
    def __init__(self):
        self.calls = []

    async def post(self, url, params=None, json=None):
        self.calls.append({"url": url, "params": params, "json": json})
        return _Response()


def _configure(monkeypatch):
    client = _Client()
    monkeypatch.setattr(settings, "tts_provider", "elevenlabs")
    monkeypatch.setattr(settings, "elevenlabs_api_key", "test-key")
    monkeypatch.setattr(settings, "elevenlabs_voice_id", "voice-id")
    monkeypatch.setattr(settings, "elevenlabs_tts_model", "eleven_flash_v2_5")
    monkeypatch.setattr(settings, "elevenlabs_tts_model_multilingual", "eleven_v4_turbo")
    monkeypatch.setattr(settings, "elevenlabs_output_format", "mp3_44100_128")
    monkeypatch.setattr(settings, "elevenlabs_optimize_streaming_latency", 3)
    monkeypatch.setattr(tts, "get_client", lambda: client)
    return client


def test_clean_text_removes_markdown():
    assert tts._clean_text("**Done** — `Study` #task") == "Done — Study task"


def test_flash_model_is_used_for_supported_languages():
    assert tts._model_for("en") == ("eleven_flash_v2_5", None)
    assert tts._model_for("hi") == ("eleven_flash_v2_5", None)
    assert tts._model_for("ta") == ("eleven_flash_v2_5", None)


def test_turbo_fallback_is_used_for_unsupported_languages(monkeypatch):
    monkeypatch.setattr(settings, "elevenlabs_tts_model_multilingual", "eleven_v4_turbo")
    assert tts._model_for("kn") == ("eleven_v4_turbo", "kn")
    assert tts._model_for("te") == ("eleven_v4_turbo", "te")


def test_synthesize_uses_flash_stream_and_low_latency_options(monkeypatch):
    client = _configure(monkeypatch)
    result = asyncio.run(tts.synthesize_speech("Create **Study**", "en"))
    assert result.audio == b"mp3-audio"
    assert result.model == "eleven_flash_v2_5"
    call = client.calls[0]
    assert call["url"] == "/v1/text-to-speech/voice-id/stream"
    assert call["params"]["optimize_streaming_latency"] == 3
    assert call["params"]["output_format"] == "mp3_44100_128"
    assert call["json"]["text"] == "Create Study"
    assert call["json"]["model_id"] == "eleven_flash_v2_5"
    assert "language_code" not in call["json"]
    assert call["json"]["voice_settings"]["use_speaker_boost"] is False


def test_synthesize_sets_language_for_turbo_fallback(monkeypatch):
    client = _configure(monkeypatch)
    asyncio.run(tts.synthesize_speech("ನಮಸ್ಕಾರ", "kn"))
    call = client.calls[0]
    assert call["json"]["model_id"] == "eleven_v4_turbo"
    assert call["json"]["language_code"] == "kn"


def test_synthesize_rejects_non_free_tier_model(monkeypatch):
    _configure(monkeypatch)
    monkeypatch.setattr(settings, "elevenlabs_tts_model", "eleven_v3")
    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(tts.synthesize_speech("Hello", "en"))
    assert excinfo.value.status_code == 503


def test_synthesize_rejects_empty_and_oversized_text(monkeypatch):
    _configure(monkeypatch)
    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(tts.synthesize_speech("   ", "en"))
    assert excinfo.value.status_code == 422
    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(tts.synthesize_speech("x" * (tts.MAX_TTS_CHARS + 1), "en"))
    assert excinfo.value.status_code == 422


def test_synthesize_reports_provider_failure(monkeypatch):
    class _BadClient:
        async def post(self, *args, **kwargs):
            raise RuntimeError("network down")

    _configure(monkeypatch)
    monkeypatch.setattr(tts, "get_client", lambda: _BadClient())
    with pytest.raises(RuntimeError):
        asyncio.run(tts.synthesize_speech("Hello", "en"))
