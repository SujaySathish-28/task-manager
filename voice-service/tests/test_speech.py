import asyncio
import io

import pytest
from fastapi import HTTPException
from starlette.datastructures import Headers, UploadFile

from app.services import speech

MAX_AUDIO_BYTES = 10 * 1024 * 1024


class _FakeSegment:
    def __init__(self, text: str) -> None:
        self.text = text


class _FakeInfo:
    def __init__(self, language: str | None = "hi", probability: float = 0.97) -> None:
        self.language = language
        self.language_probability = probability
        self.duration = 1.5
        self.duration_after_vad = 1.2


class _FakeModel:
    def __init__(self, segments, info: _FakeInfo) -> None:
        self._segments = segments
        self._info = info
        self.calls: list[dict] = []

    def transcribe(self, path, language=None, beam_size=5, vad_filter=True):
        self.calls.append({"path": path, "language": language, "beam_size": beam_size, "vad_filter": vad_filter})
        return iter(self._segments), self._info


def _upload(data: bytes = b"audio-bytes", filename: str = "clip.webm", content_type: str | None = "audio/webm") -> UploadFile:
    headers = Headers({"content-type": content_type}) if content_type else Headers({})
    return UploadFile(file=io.BytesIO(data), filename=filename, headers=headers)


def _install(monkeypatch, segments, info=None) -> _FakeModel:
    model = _FakeModel(segments, info or _FakeInfo())
    monkeypatch.setattr(speech, "_get_model", lambda: model)
    return model


def test_auto_detects_language_and_joins_segments(monkeypatch):
    model = _install(monkeypatch, [_FakeSegment("namaste"), _FakeSegment("world")])
    result = asyncio.run(speech.transcribe_audio(_upload()))
    assert result.text == "namaste world"
    assert result.language == "hi"
    assert result.language_name == "Hindi"
    assert result.language_probability == 0.97
    assert model.calls[0]["language"] is None, "auto-detection must not force a language"


def test_forced_language_is_passed_to_model(monkeypatch):
    model = _install(monkeypatch, [_FakeSegment("hello")])
    result = asyncio.run(speech.transcribe_audio(_upload(), "te"))
    assert model.calls[0]["language"] == "te"
    assert result.text == "hello"


def test_unsupported_forced_language_is_rejected(monkeypatch):
    model = _install(monkeypatch, [_FakeSegment("hello")])
    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(speech.transcribe_audio(_upload(), "xx"))
    assert excinfo.value.status_code == 422
    assert model.calls == [], "model must not run for an unsupported language"


def test_accepts_content_type_with_codecs(monkeypatch):
    _install(monkeypatch, [_FakeSegment("ok")])
    result = asyncio.run(speech.transcribe_audio(_upload(content_type="audio/webm;codecs=opus")))
    assert result.text == "ok"


def test_accepts_generic_type_with_known_extension(monkeypatch):
    _install(monkeypatch, [_FakeSegment("ok")])
    result = asyncio.run(speech.transcribe_audio(_upload(content_type="application/octet-stream", filename="clip.webm")))
    assert result.text == "ok"


def test_rejects_unsupported_format(monkeypatch):
    _install(monkeypatch, [_FakeSegment("ok")])
    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(speech.transcribe_audio(_upload(content_type="text/plain", filename="notes.txt")))
    assert excinfo.value.status_code == 415


def test_rejects_empty_upload(monkeypatch):
    _install(monkeypatch, [_FakeSegment("ok")])
    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(speech.transcribe_audio(_upload(data=b"")))
    assert excinfo.value.status_code == 422


def test_rejects_oversized_upload(monkeypatch):
    _install(monkeypatch, [_FakeSegment("ok")])
    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(speech.transcribe_audio(_upload(data=b"x" * (MAX_AUDIO_BYTES + 1))))
    assert excinfo.value.status_code == 413


def test_rejects_when_no_speech_detected(monkeypatch):
    _install(monkeypatch, [])
    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(speech.transcribe_audio(_upload()))
    assert excinfo.value.status_code == 422


def test_missing_model_dependency_surfaces_503(monkeypatch):
    def missing():
        raise HTTPException(status_code=503, detail="Speech model dependency is not installed.")

    monkeypatch.setattr(speech, "_get_model", missing)
    with pytest.raises(HTTPException) as excinfo:
        asyncio.run(speech.transcribe_audio(_upload()))
    assert excinfo.value.status_code == 503
