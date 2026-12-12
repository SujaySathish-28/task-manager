"""Logging configuration.

The service logs request timing and non-sensitive metadata only. Transcripts and
authentication headers/cookies are never logged.
"""

from __future__ import annotations

import logging

FORMAT = "%(asctime)s %(levelname)s %(name)s %(message)s"


def configure_logging(level: str) -> None:
    logging.basicConfig(level=level.upper(), format=FORMAT)
    # Reduce noise from underlying libraries without touching library code.
    for noisy_logger in ("uvicorn.access", "httpx"):
        logging.getLogger(noisy_logger).setLevel(logging.WARNING)