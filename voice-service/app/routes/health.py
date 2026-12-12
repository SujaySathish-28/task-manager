from fastapi import APIRouter

from ..config import settings

router = APIRouter(tags=["health"])


@router.get("/health")
def health() -> dict[str, str | bool | None]:
    return {
        "status": "ok",
        "service": "taskflow-voice-service",
        "aiConfigured": settings.ai_configured,
        "assistantConfigured": settings.ai_configured,
        "llmProvider": settings.llm_provider.strip().lower() or None,
        "sttConfigured": settings.stt_configured,
        "sttProvider": settings.stt_provider.strip().lower() or "local",
        "ttsConfigured": settings.tts_configured,
        "ttsProvider": settings.tts_provider.strip().lower() or None,
    }