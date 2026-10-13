"""FastAPI application entry point.

Run with: ``uvicorn app.main:app --reload --port 8000`` from the voice-service
directory.  The service runs as an independent process on its own port and does
not share the Express server's resources.
"""

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from .config import settings
from .core.errors import register_exception_handlers
from .core.logging import configure_logging
from .core.middleware import RequestLoggingMiddleware
from .routes.health import router as health_router
from .routes.voice import router as voice_router


def create_app() -> FastAPI:
    configure_logging(settings.log_level)
    app = FastAPI(title="Taskflow Voice Service", version="0.3.0")
    app.add_middleware(
        CORSMiddleware,
        allow_origins=settings.cors_origins,
        allow_credentials=True,
        allow_methods=["GET", "POST"],
        allow_headers=["Content-Type", "X-CSRF-Token"],
    )
    app.add_middleware(RequestLoggingMiddleware)
    register_exception_handlers(app)
    app.include_router(health_router)
    app.include_router(voice_router, prefix="/api/voice")
    app.include_router(voice_router, prefix="/voice")
    return app


app = create_app()