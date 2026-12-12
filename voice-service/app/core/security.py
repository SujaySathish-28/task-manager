"""Authentication header forwarding.

The Express API accepts either an HttpOnly `tm_session` cookie plus a
double-submit `tm_csrf` cookie with the `X-CSRF-Token` header, or an
`Authorization: Bearer <token>` header from the mobile app.  The client sends
its credentials to this service, so we forward them verbatim.  This service
never reads, stores, or validates the token itself and never accepts a user
identity from speech.
"""

from __future__ import annotations

from fastapi import Request

_FORWARDED_HEADERS = (
    ("cookie", "Cookie"),
    ("x-csrf-token", "X-CSRF-Token"),
    ("authorization", "Authorization"),
)


def forwarded_auth_headers(request: Request) -> dict[str, str]:
    headers: dict[str, str] = {}
    for source, target in _FORWARDED_HEADERS:
        value = request.headers.get(source)
        if value:
            headers[target] = value
    return headers