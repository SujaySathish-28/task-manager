from app.services.languages import (
    SUPPORTED_LANGUAGES,
    is_supported,
    language_name,
    normalize_language,
)


def test_normalize_language_handles_common_shapes():
    assert normalize_language("EN") == "en"
    assert normalize_language("hi-IN") == "hi"
    assert normalize_language("te_IN") == "te"
    assert normalize_language("  Kn  ") == "kn"
    assert normalize_language("") is None
    assert normalize_language(None) is None


def test_language_name_resolves_and_falls_back():
    assert language_name("hi") == "Hindi"
    assert language_name("kn-IN") == "Kannada"
    assert language_name("xx") == "XX"
    assert language_name(None) == "Unknown"


def test_is_supported_matches_curated_set():
    assert is_supported("te") is True
    assert is_supported("EN") is True
    assert is_supported("xx") is False
    assert is_supported("") is False


def test_supported_languages_cover_requested_locales():
    for code in ("en", "hi", "kn", "te"):
        assert code in SUPPORTED_LANGUAGES