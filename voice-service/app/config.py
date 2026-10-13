from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """Application configuration loaded from environment variables (and `.env`).

    Secrets and infrastructure URLs are never exposed to the browser; the React
    client only receives the voice-service origin.
    """

    app_name: str = "taskflow-voice-service"
    voice_service_port: int = 8000
    environment: str = "development"
    client_url: str = "http://localhost:5173"
    additional_client_urls: str = ""
    # Backend Express API base URL (use BACKEND_URL or EXPRESS_API_BASE_URL)
    backend_url: str = "http://localhost:5000"
    express_api_base_url: str = "http://localhost:5000/api"

    @property
    def backend_api_base_url(self) -> str:
        # Prefer BACKEND_URL if set differently; normalize to /api
        base = self.backend_url.rstrip("/")
        if base.endswith("/api"):
            return base
        return f"{base}/api"
    request_timeout_seconds: float = 15.0
    user_timezone: str = "UTC"
    log_level: str = "INFO"
    # Wall-clock limit for a single transcription (model loading excluded, since
    # the first run may download weights).
    transcription_timeout_seconds: float = 120.0

    # Multilingual model. The English-only `*.en` variants do not support
    # language detection and must not be used.
    whisper_model: str = "small"
    whisper_device: str = "cpu"
    whisper_compute_type: str = "int8"
    # Empty string means auto-detect the spoken language per request.
    whisper_language: str = ""
    whisper_beam_size: int = 5
    whisper_vad_filter: bool = True

    # Reserved for the AI intent-parsing phase; currently unused.
    llm_provider: str = ""
    llm_model: str = ""
    llm_api_key: str = ""
    llm_api_url: str = ""

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    @property
    def cors_origins(self) -> list[str]:
        """Trusted browser origins for CORS.

        Uses `CLIENT_URL` plus optional comma-separated `ADDITIONAL_CLIENT_URLS`.
        Local development origins are appended only in development so production
        never accepts unexpected origins.
        """
        origins = [origin.strip() for origin in self.additional_client_urls.split(",") if origin.strip()]
        if self.client_url not in origins:
            origins.append(self.client_url)
        if self.environment == "development":
            for dev_origin in ("http://localhost:5173", "http://127.0.0.1:5173"):
                if dev_origin not in origins:
                    origins.append(dev_origin)
        return origins


settings = Settings()