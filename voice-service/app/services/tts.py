"""Low-latency text-to-speech through ElevenLabs.

Flash v2.5 is used for its supported languages because it has the lowest
latency.  Languages outside that set (for example Kannada, Telugu and Marathi)
use v4 Turbo, which still supports the full 90+ language set.
"""

from __future__ import annotations

import logging
import re
import time
from dataclasses import dataclass

import httpx
from fastapi import HTTPException

from ..config import settings
from .elevenlabs_client import get_client
from .languages import normalize_language

logger = logging.getLogger(__name__)

# Languages supported by eleven_multilingual_v2 / eleven_flash_v2_5.
FLASH_LANGUAGES = {
    "ar",
    "bg",
    "cs",
    "da",
    "de",
    "el",
    "en",
    "es",
    "fi",
    "fil",
    "fr",
    "hi",
    "hr",
    "hu",
    "id",
    "it",
    "ja",
    "ko",
    "ms",
    "nl",
    "no",
    "pl",
    "pt",
    "ro",
    "ru",
    "sk",
    "sv",
    "ta",
    "tr",
    "uk",
    "vi",
    "zh",
}

MAX_TTS_CHARS = 600

# Free-plan-friendly, low-cost API models only. Both are priced at the Flash
# rate ($0.04 / 1k characters, roughly 0.5 credits per character on the 10k
# credit free plan). Avoid eleven_v4 / eleven_v3 / multilingual_v2 here: they
# cost twice as much and would exhaust the free quota much sooner.
FREE_TIER_MODELS = {
    "eleven_flash_v2_5": 0.5,
    "eleven_v4_turbo": 0.5,
}


@dataclass(slots=True)
class SpeechResult:
    audio: bytes
    media_type: str = "audio/mpeg"
    model: str = ""
    provider: str = "elevenlabs"


def _clean_text(text: str) -> str:
    """Remove markdown noise that should not be read aloud."""
    cleaned = re.sub(r"```.*?```", " ", text, flags=re.DOTALL)
    cleaned = re.sub(r"[*_#`>]+", " ", cleaned)
    cleaned = re.sub(r"\s{2,}", " ", cleaned)
    return cleaned.strip()


def _model_for(language: str | None) -> tuple[str, str | None]:
    code = normalize_language(language)
    if code and code not in FLASH_LANGUAGES:
        return settings.elevenlabs_tts_model_multilingual, code
    return settings.elevenlabs_tts_model, None


async def synthesize_speech(text: str, language: str | None = None) -> SpeechResult:
    """Generate spoken audio, raising an HTTPException when it cannot be produced."""
    if not settings.tts_configured:
        raise HTTPException(status_code=503, detail="ElevenLabs text-to-speech is not configured.")

    spoken = _clean_text(text or "")
    if not spoken:
        raise HTTPException(status_code=422, detail="Text is required for speech.")
    if len(spoken) > MAX_TTS_CHARS:
        raise HTTPException(status_code=422, detail="Text is too long for speech.")

    model, language_code = _model_for(language)
    if model not in FREE_TIER_MODELS:
        logger.error("Refusing non-free-tier TTS model %s", model)
        raise HTTPException(status_code=503, detail="The configured speech model is not free-tier eligible.")
    payload = {
        "text": spoken,
        "model_id": model,
        "voice_settings": {
            "stability": 0.35,
            "similarity_boost": 0.65,
            "style": 0,
            "use_speaker_boost": False,
        },
    }
    if language_code:
        payload["language_code"] = language_code

    params = {
        "output_format": settings.elevenlabs_output_format,
        "optimize_streaming_latency": settings.elevenlabs_optimize_streaming_latency,
    }
    started = time.perf_counter()
    try:
        response = await get_client().post(
            f"/v1/text-to-speech/{settings.elevenlabs_voice_id}/stream",
            params=params,
            json=payload,
        )
    except httpx.TimeoutException as exc:
        raise HTTPException(status_code=504, detail="ElevenLabs speech generation timed out.") from exc
    except httpx.HTTPError as exc:
        raise HTTPException(status_code=502, detail="ElevenLabs speech generation failed.") from exc

    if response.status_code >= 400:
        logger.warning("ElevenLabs TTS returned HTTP %s", response.status_code)
        raise HTTPException(status_code=502, detail="ElevenLabs speech generation failed.")
    if not response.content:
        raise HTTPException(status_code=502, detail="ElevenLabs returned empty audio.")

    logger.info(
        "ElevenLabs speech generated in %.0f ms (%s, %s chars, ~%.0f credits)",
        (time.perf_counter() - started) * 1000,
        model,
        len(spoken),
        len(spoken) * FREE_TIER_MODELS[model],
    )
    return SpeechResult(audio=response.content, model=model)
