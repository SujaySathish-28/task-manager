"""Taskflow voice gateway. Express remains the only owner of task data."""

import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from .config import settings
from .core.errors import register_exception_handlers
from .core.middleware import RequestLoggingMiddleware
from .routes.health import router as health_router
from .routes.voice import router as voice_router
from .services.elevenlabs_client import close_client as close_elevenlabs
from .services.task_client import close_client

logging.basicConfig(level=getattr(logging, settings.log_level.upper(), logging.INFO))


@asynccontextmanager
async def lifespan(_app: FastAPI):
    yield
    await close_elevenlabs()
    await close_client()


app = FastAPI(title=settings.app_name, version="1.0.0", lifespan=lifespan)
app.add_middleware(RequestLoggingMiddleware)
app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origins,
    allow_credentials=True,
    allow_methods=["GET", "POST", "OPTIONS"],
    allow_headers=["Content-Type", "X-CSRF-Token"],
)
register_exception_handlers(app)
app.include_router(health_router)
app.include_router(voice_router, prefix="/voice")
