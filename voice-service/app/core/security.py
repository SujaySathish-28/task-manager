"""Authentication header forwarding.

The Express API authenticates with an HttpOnly `tm_session` cookie plus a
double-submit `tm_csrf` cookie paired with the `X-CSRF-Token` header.  The browser
sends those same cookies and headers directly to this service (same host,
credentials-enabled), so we forward them verbatim.  This service never reads or
validates the token itself and never accepts a user identity from speech.
"""

from __future__ import annotations

from fastapi import Request


def forwarded_auth_headers(request: Request) -> dict[str, str]:
    headers: dict[str, str] = {}
    cookie = request.headers.get("cookie")
    csrf = request.headers.get("x-csrf-token")
    if cookie:
        headers["Cookie"] = cookie
    if csrf:
        headers["X-CSRF-Token"] = csrf
    return headers