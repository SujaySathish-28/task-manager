import asyncio

from app.services import ai_intent, interpreter


def _configure(monkeypatch):
    monkeypatch.setattr(ai_intent.settings, "llm_provider", "openai")
    monkeypatch.setattr(ai_intent.settings, "llm_model", "test-model")
    monkeypatch.setattr(ai_intent.settings, "llm_api_key", "secret")
    monkeypatch.setattr(ai_intent.settings, "llm_api_url", "https://example.test/v1/chat/completions")


def _fake_client(monkeypatch, body, status=200):
    class _Response:
        status_code = status

        def raise_for_status(self):
            if status >= 400:
                raise ai_intent.httpx.HTTPStatusError("error", request=None, response=None)

        def json(self):
            return body

    class _Client:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *exc):
            return False

        async def post(self, url, json=None, headers=None):
            return _Response()

    monkeypatch.setattr(ai_intent.httpx, "AsyncClient", _Client)


def test_ai_plan_is_used_when_provider_returns_valid_json(monkeypatch):
    _configure(monkeypatch)
    _fake_client(
        monkeypatch,
        {
            "choices": [
                {"message": {"content": '{"action": "create_task", "title": "Study", "due_datetime": "2030-01-01T21:00:00+05:30", "priority": "High"}'}}
            ]
        },
    )
    plan = asyncio.run(ai_intent.classify_with_ai("create study", "Asia/Kolkata"))
    assert plan is not None
    assert plan.action == "create_task"
    assert plan.parameters["title"] == "Study"
    assert plan.parameters["priority"] == "High"
    assert plan.parameters["dueAt"].startswith("2030-01-01T21:00:00")


def test_ai_rejects_unknown_action(monkeypatch):
    _configure(monkeypatch)
    _fake_client(monkeypatch, {"choices": [{"message": {"content": '{"action": "drop_database", "title": "x"}'}}]})
    assert asyncio.run(ai_intent.classify_with_ai("delete everything", "Asia/Kolkata")) is None


def test_ai_unparseable_datetime_falls_back_to_rule_parsing(monkeypatch):
    _configure(monkeypatch)
    _fake_client(
        monkeypatch,
        {"choices": [{"message": {"content": '{"action": "create_task", "title": "Study", "due_datetime": "sometime"}'}}]},
    )
    plan = asyncio.run(ai_intent.classify_with_ai("Create Study for 9 PM today", "Asia/Kolkata"))
    assert plan is not None
    assert plan.parameters["dueAt"] and plan.parameters["dueAt"].endswith("+05:30")


def test_ai_returns_none_when_not_configured(monkeypatch):
    monkeypatch.setattr(ai_intent.settings, "llm_provider", "")
    monkeypatch.setattr(ai_intent.settings, "llm_model", "")
    monkeypatch.setattr(ai_intent.settings, "llm_api_key", "")
    monkeypatch.setattr(ai_intent.settings, "llm_api_url", "")
    assert asyncio.run(ai_intent.classify_with_ai("Create Study", "Asia/Kolkata")) is None


def test_ai_conversation_context_is_sent_to_provider(monkeypatch):
    _configure(monkeypatch)
    captured = {}

    class _Response:
        status_code = 200

        def raise_for_status(self):
            return None

        def json(self):
            return {"choices": [{"message": {"content": '{"action":"create_task","title":"Study DBMS"}'}}]}

    class _Client:
        def __init__(self, *args, **kwargs): pass
        async def __aenter__(self): return self
        async def __aexit__(self, *exc): return False
        async def post(self, url, json=None, headers=None):
            captured["messages"] = json["messages"]
            return _Response()

    monkeypatch.setattr(ai_intent.httpx, "AsyncClient", _Client)
    plan = asyncio.run(ai_intent.classify_with_ai("Set it for 8 PM", "UTC", "en", [{"role": "user", "content": "Create a DBMS study task tomorrow"}]))
    assert plan.action == "create_task"
    assert captured["messages"][-2]["content"] == "Create a DBMS study task tomorrow"
    assert captured["messages"][-1]["content"] == "Set it for 8 PM"


def test_ai_conversational_response_is_not_a_tool_action(monkeypatch):
    _configure(monkeypatch)
    _fake_client(monkeypatch, {"choices": [{"message": {"content": '{"action":"respond","assistant_response":"Hello. What would you like to work on?"}'}}]})
    plan = asyncio.run(ai_intent.classify_with_ai("Hello", "UTC", "en"))
    assert plan.action is None
    assert plan.assistant_response.startswith("Hello")


def test_interpreter_falls_back_to_rules_when_ai_errors(monkeypatch):
    monkeypatch.setattr(interpreter.settings, "llm_provider", "openai")
    monkeypatch.setattr(interpreter.settings, "llm_model", "test-model")
    monkeypatch.setattr(interpreter.settings, "llm_api_key", "secret")
    monkeypatch.setattr(interpreter.settings, "llm_api_url", "https://example.test/v1/chat/completions")

    async def boom(*args, **kwargs):
        raise RuntimeError("provider down")

    monkeypatch.setattr(interpreter, "classify_with_ai", boom)
    plan = asyncio.run(interpreter.interpret("Create a task named Study", "Asia/Kolkata"))
    assert plan.action == "create_task"
    assert plan.parameters["title"] == "Study"
