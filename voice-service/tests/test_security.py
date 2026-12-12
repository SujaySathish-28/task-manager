"""Tests for credential forwarding to the Express API."""

from starlette.requests import Request

from app.core.security import forwarded_auth_headers


def build_request(**headers: str) -> Request:
    raw_headers = [
        (key.lower().replace("_", "-").encode("latin-1"), value.encode("latin-1"))
        for key, value in headers.items()
    ]
    return Request(
        {
            "type": "http",
            "method": "POST",
            "path": "/voice/chat",
            "headers": raw_headers,
        }
    )


def test_forwards_mobile_bearer_token():
    headers = forwarded_auth_headers(
        build_request(authorization="Bearer mobile-session-token")
    )
    assert headers == {"Authorization": "Bearer mobile-session-token"}


def test_forwards_browser_cookie_and_csrf_headers():
    headers = forwarded_auth_headers(
        build_request(
            cookie="tm_session=abc; tm_csrf=xyz",
            x_csrf_token="xyz",
        )
    )
    assert headers == {
        "Cookie": "tm_session=abc; tm_csrf=xyz",
        "X-CSRF-Token": "xyz",
    }


def test_ignores_empty_and_unrelated_headers():
    headers = forwarded_auth_headers(
        build_request(authorization="", x_request_id="req-1")
    )
    assert headers == {}
