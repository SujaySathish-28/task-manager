from pydantic import AliasChoices, Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    app_name: str = "Taskflow Voice Service"
    voice_service_port: int = 8000
    client_url: str = "http://localhost:5173"
    cors_origins_raw: str = "http://localhost:5173,http://127.0.0.1:5173"
    backend_api_base_url: str = Field(
        default="http://localhost:5000/api",
        validation_alias=AliasChoices("BACKEND_API_BASE_URL", "EXPRESS_API_BASE_URL"),
    )
    # Keep the existing environment variable compatible with the project template.
    express_api_base_url: str = "http://localhost:5000/api"
    user_timezone: str = "Asia/Kolkata"
    whisper_model: str = "base"
    whisper_device: str = "cpu"
    whisper_compute_type: str = "int8"
    whisper_language: str | None = None
    whisper_beam_size: int = 3
    whisper_vad_filter: bool = True
    transcription_timeout_seconds: float = 90.0
    request_timeout_seconds: float = 20.0
    llm_provider: str = ""
    llm_model: str = ""
    llm_api_key: str = ""
    llm_api_url: str = ""
    llm_reasoning_effort: str = "low"
    llm_max_completion_tokens: int = 700
    ai_timeout_seconds: float = 12.0
    ai_max_retries: int = 1
    assistant_history_limit: int = 12
    assistant_tool_rounds: int = 4
    assistant_reply_max_chars: int = 900
    assistant_pending_ttl_seconds: int = 300
    stt_provider: str = "local"
    elevenlabs_api_key: str = ""
    elevenlabs_stt_model: str = "scribe_v2"
    elevenlabs_tts_model: str = "eleven_flash_v2_5"
    elevenlabs_tts_model_multilingual: str = "eleven_v4_turbo"
    elevenlabs_voice_id: str = "JBFqnCBsd6RMkjVDRZzb"
    elevenlabs_output_format: str = "mp3_44100_128"
    elevenlabs_timeout_seconds: float = 20.0
    elevenlabs_optimize_streaming_latency: int = 3
    tts_provider: str = ""
    log_level: str = "INFO"

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    @property
    def cors_origins(self) -> list[str]:
        origins = [origin.strip() for origin in self.cors_origins_raw.split(",") if origin.strip()]
        if self.client_url not in origins:
            origins.append(self.client_url)
        return origins

    @property
    def llm_endpoint(self) -> str:
        configured = self.llm_api_url.strip()
        if configured:
            return configured
        if self.llm_provider.strip().lower() == "groq":
            return "https://api.groq.com/openai/v1/chat/completions"
        return ""

    @property
    def ai_configured(self) -> bool:
        provider = self.llm_provider.strip().lower()
        return (
            provider in {"openai", "openai-compatible", "groq"}
            and bool(self.llm_model and self.llm_api_key)
            and self.llm_endpoint.startswith(("https://", "http://"))
        )

    @property
    def elevenlabs_configured(self) -> bool:
        return bool(self.elevenlabs_api_key.strip())

    @property
    def stt_configured(self) -> bool:
        if self.stt_provider.strip().lower() == "elevenlabs":
            return self.elevenlabs_configured
        return True

    @property
    def tts_configured(self) -> bool:
        return (
            self.tts_provider.strip().lower() == "elevenlabs"
            and self.elevenlabs_configured
            and bool(self.elevenlabs_voice_id.strip())
        )

    @property
    def backend_base_url(self) -> str:
        return self.backend_api_base_url.rstrip("/")


settings = Settings()