"""Multilingual speech-to-text with automatic language detection.

Uses faster-whisper with a multilingual model and lets the model detect the
spoken language unless a caller explicitly forces one.  Audio is limited in size,
validated by media type, written to a temporary file, and always cleaned up.

Model inference is CPU-bound, so it is dispatched to a worker thread to keep the
FastAPI event loop responsive.  The transcript itself is never logged; only
non-sensitive metadata is.
"""

from __future__ import annotations

import asyncio
import logging
import tempfile
import threading
import time
from dataclasses import dataclass
from pathlib import Path

import httpx
from fastapi import HTTPException, UploadFile
from starlette.concurrency import run_in_threadpool

from ..config import settings
from .elevenlabs_client import get_client as get_elevenlabs_client
from .languages import SUPPORTED_LANGUAGES, language_name, normalize_language

logger = logging.getLogger(__name__)

MAX_AUDIO_BYTES = 10 * 1024 * 1024
MAX_AUDIO_READ = MAX_AUDIO_BYTES + 1

# Media types we accept. The browser records ``audio/webm;codecs=opus``, so
# parameters are stripped before comparison.
ALLOWED_AUDIO_TYPES = {
    "audio/webm",
    "audio/ogg",
    "audio/wav",
    "audio/x-wav",
    "audio/mpeg",
    "audio/mp3",
    "audio/mp4",
    "audio/m4a",
    "audio/x-m4a",
    "audio/flac",
    "audio/x-flac",
    "audio/aac",
}
ALLOWED_AUDIO_SUFFIXES = {
    ".webm",
    ".ogg",
    ".oga",
    ".opus",
    ".wav",
    ".mp3",
    ".m4a",
    ".mp4",
    ".flac",
    ".aac",
}
# Some browsers send a generic content type; we fall back to the file extension.
GENERIC_AUDIO_TYPES = {"", "application/octet-stream", "binary/octet-stream"}

# Single, lazily created model shared by all requests. The lock prevents two
# concurrent first requests from loading (and downloading) the model twice.
_model = None
_model_lock = threading.Lock()


@dataclass(slots=True)
class TranscriptionResult:
    """Outcome of a transcription request, including detected language metadata."""

    text: str
    language: str | None = None
    language_name: str | None = None
    language_probability: float | None = None
    duration: float | None = None
    duration_after_vad: float | None = None
    provider: str = "local"


def parse_media_type(content_type: str | None) -> str:
    """Strip parameters such as ``;codecs=opus`` from a content type."""
    return (content_type or "").split(";", 1)[0].strip().lower()


def _validate_media_type(content_type: str | None, suffix: str) -> None:
    media_type = parse_media_type(content_type)
    if media_type in ALLOWED_AUDIO_TYPES:
        return
    if media_type in GENERIC_AUDIO_TYPES and suffix in ALLOWED_AUDIO_SUFFIXES:
        return
    raise HTTPException(status_code=415, detail="Unsupported audio format.")


def resolve_language(explicit: str | None) -> str | None:
    """Resolve the language used for transcription.

    Precedence: the per-request value, then ``WHISPER_LANGUAGE``, then auto-detect
    (``None``).  An explicitly supplied but unknown code is rejected so callers get
    deterministic behaviour instead of a silent guess.
    """
    candidate = explicit if explicit is not None else settings.whisper_language
    if not candidate:
        return None
    code = normalize_language(candidate)
    if code not in SUPPORTED_LANGUAGES:
        raise HTTPException(status_code=422, detail=f"Unsupported language: {candidate}.")
    return code


def _load_model():
    """Load and cache the Whisper model, surfacing download/load failures as 503.

    Guarded by a lock so concurrent first requests share a single model instance.
    """
    global _model
    if _model is not None:
        return _model
    with _model_lock:
        if _model is not None:
            return _model
        try:
            from faster_whisper import WhisperModel
        except ImportError as exc:
            raise HTTPException(status_code=503, detail="Speech model dependency is not installed.") from exc
        logger.info(
            "Loading speech model %s on %s (%s)",
            settings.whisper_model,
            settings.whisper_device,
            settings.whisper_compute_type,
        )
        try:
            _model = WhisperModel(
                settings.whisper_model,
                device=settings.whisper_device,
                compute_type=settings.whisper_compute_type,
            )
        except Exception as exc:  # download, disk, or device errors
            logger.exception("Failed to load speech model %s: %s", settings.whisper_model, type(exc).__name__)
            raise HTTPException(
                status_code=503,
                detail="The speech model could not be loaded or downloaded.",
            ) from exc
    return _model


# Backwards compatibility: existing unit tests mock `_get_model` to return a
# pre-instantiated fake model directly.
def _get_model():
    return _load_model()


def _transcribe_with_model(model, path: str, forced_language: str | None):
    """Run the blocking transcription and materialise all segments.

    faster-whisper decodes lazily while iterating the returned generator, so the
    iteration must happen here (inside the worker thread) rather than in the
    event loop.
    """
    segments, info = model.transcribe(
        path,
        language=forced_language,
        beam_size=settings.whisper_beam_size,
        vad_filter=settings.whisper_vad_filter,
    )
    text = " ".join(segment.text.strip() for segment in segments).strip()
    return text, info


async def _transcribe_with_elevenlabs(
    content: bytes,
    suffix: str,
    media_type: str,
    forced_language: str | None,
) -> TranscriptionResult:
    """Transcribe with ElevenLabs Scribe v2, optimised for short voice commands."""
    if not settings.elevenlabs_configured:
        raise HTTPException(status_code=503, detail="ElevenLabs is not configured.")

    data = {
        "model_id": settings.elevenlabs_stt_model,
        "tag_audio_events": "false",
    }
    if forced_language:
        data["language_code"] = forced_language
    filename = f"audio{suffix or '.webm'}"
    files = {"file": (filename, content, media_type or "application/octet-stream")}

    started = time.perf_counter()
    try:
        response = await get_elevenlabs_client().post(
            "/v1/speech-to-text",
            data=data,
            files=files,
        )
    except httpx.TimeoutException as exc:
        raise HTTPException(status_code=504, detail="ElevenLabs transcription timed out.") from exc
    except httpx.HTTPError as exc:
        raise HTTPException(status_code=502, detail="ElevenLabs transcription failed.") from exc

    if response.status_code >= 400:
        logger.warning("ElevenLabs STT returned HTTP %s", response.status_code)
        raise HTTPException(status_code=502, detail="ElevenLabs transcription failed.")

    try:
        payload = response.json()
    except ValueError as exc:
        raise HTTPException(status_code=502, detail="ElevenLabs returned an invalid response.") from exc

    transcript = str(payload.get("text") or "").strip()
    if not transcript:
        raise HTTPException(status_code=422, detail="No speech was detected.")

    detected = normalize_language(payload.get("language_code") or forced_language)
    probability = payload.get("language_probability")
    duration = payload.get("audio_duration_secs")
    logger.info(
        "ElevenLabs transcribed %.1fs of audio in %.0f ms; language=%s",
        duration or 0.0,
        (time.perf_counter() - started) * 1000,
        detected or "unknown",
    )
    return TranscriptionResult(
        text=transcript,
        language=detected,
        language_name=language_name(detected),
        language_probability=float(probability) if probability is not None else None,
        duration=float(duration) if duration is not None else None,
        provider="elevenlabs",
    )


def _write_temporary(content: bytes, suffix: str) -> str:
    """Write the upload to a uniquely named temp file and return its path."""
    temporary = tempfile.NamedTemporaryFile(delete=False, suffix=suffix)
    try:
        temporary.write(content)
    except Exception:
        temporary.close()
        Path(temporary.name).unlink(missing_ok=True)
        raise
    temporary.close()
    return temporary.name


def _looks_like_decode_error(exc: Exception) -> bool:
    """Detect decoder-level failures (corrupt or unsupported audio bytes)."""
    module = type(exc).__module__ or ""
    name = type(exc).__name__
    return module.startswith("av.") or name in {"InvalidDataError", "FFmpegError"}


async def _read_audio(upload: UploadFile) -> bytes:
    if not upload.filename:
        raise HTTPException(status_code=422, detail="Audio filename is required.")
    suffix = Path(upload.filename).suffix.lower()
    _validate_media_type(upload.content_type, suffix)
    content = await upload.read(MAX_AUDIO_READ)
    if not content:
        raise HTTPException(status_code=422, detail="Audio upload is empty.")
    if len(content) > MAX_AUDIO_BYTES:
        raise HTTPException(status_code=413, detail="Audio upload is too large.")
    return content


async def _transcribe_local(content: bytes, suffix: str, forced_language: str | None) -> TranscriptionResult:
    """Local faster-whisper fallback."""
    try:
        temporary_path = _write_temporary(content, suffix)
    except OSError as exc:
        raise HTTPException(status_code=500, detail="Could not store the uploaded audio.") from exc

    started = time.perf_counter()
    try:
        # If tests monkeypatched `_get_model` to return a prebuilt fake model,
        # use it directly (and do not go through the real loading path).
        try:
            model = _get_model()
        except HTTPException:
            raise
        except Exception as exc:
            logger.exception("Speech model could not be loaded: %s", type(exc).__name__)
            raise HTTPException(status_code=503, detail="The speech model could not be loaded or downloaded.") from exc

        try:
            transcript, info = await asyncio.wait_for(
                run_in_threadpool(_transcribe_with_model, model, temporary_path, forced_language),
                timeout=settings.transcription_timeout_seconds,
            )
        except asyncio.TimeoutError as exc:
            logger.warning("Speech transcription exceeded %.1fs", settings.transcription_timeout_seconds)
            raise HTTPException(status_code=504, detail="Speech transcription timed out.") from exc

        if not transcript:
            raise HTTPException(status_code=422, detail="No speech was detected.")

        detected = normalize_language(getattr(info, "language", None))
        probability = getattr(info, "language_probability", None)
        logger.info(
            "Local transcription completed in %.0f ms; language=%s (p=%s)",
            (time.perf_counter() - started) * 1000,
            detected or "unknown",
            probability,
        )
        return TranscriptionResult(
            text=transcript,
            language=detected,
            language_name=language_name(detected),
            language_probability=probability,
            duration=getattr(info, "duration", None),
            duration_after_vad=getattr(info, "duration_after_vad", None),
            provider="local",
        )
    except HTTPException:
        raise
    except Exception as exc:
        if _looks_like_decode_error(exc):
            logger.warning("Audio could not be decoded: %s", type(exc).__name__)
            raise HTTPException(status_code=422, detail="The uploaded audio could not be decoded.") from exc
        logger.exception("Speech transcription failed: %s", type(exc).__name__)
        raise HTTPException(status_code=502, detail="Speech transcription failed.") from exc
    finally:
        Path(temporary_path).unlink(missing_ok=True)


async def transcribe_audio(upload: UploadFile, language: str | None = None) -> TranscriptionResult:
    """Transcribe an uploaded audio file with ElevenLabs, falling back locally."""
    suffix = Path(upload.filename or "").suffix.lower() or ".webm"
    media_type = parse_media_type(upload.content_type)
    content = await _read_audio(upload)
    forced_language = resolve_language(language)

    if settings.stt_provider.strip().lower() == "elevenlabs" and settings.elevenlabs_configured:
        try:
            return await _transcribe_with_elevenlabs(content, suffix, media_type, forced_language)
        except HTTPException as exc:
            logger.warning("ElevenLabs STT unavailable (%s); falling back to local Whisper", exc.status_code)
        except Exception as exc:  # noqa: BLE001 - local model keeps voice usable
            logger.warning("ElevenLabs STT failed (%s); falling back to local Whisper", type(exc).__name__)

    return await _transcribe_local(content, suffix, forced_language)
