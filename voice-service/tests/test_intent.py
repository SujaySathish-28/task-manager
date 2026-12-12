from app.services.intent import parse_transcript
from app.services.responses import build_message

TZ = "Asia/Kolkata"


def test_create_with_time_and_title():
    plan = parse_transcript("Create a task named Study for 9 PM today.", TZ)
    assert plan.action == "create_task"
    assert plan.parameters["title"] == "Study"
    assert plan.parameters["dueAt"]
    assert plan.parameters["dueAt"].endswith("+05:30")
    assert "T21:00:00" in plan.parameters["dueAt"]


def test_polite_natural_english_create_keeps_clean_title_and_priority():
    plan = parse_transcript(
        "Could you please create a task for preparing the quarterly report tomorrow at 4 PM with high priority?",
        "America/Los_Angeles",
        "en",
    )
    assert plan.action == "create_task"
    assert plan.parameters["title"].lower() == "preparing the quarterly report"
    assert plan.parameters["priority"] == "High"
    assert plan.parameters["dueAt"].endswith("-07:00") or plan.parameters["dueAt"].endswith("-08:00")


def test_status_question_maps_to_get_task():
    plan = parse_transcript("Have I completed Study?", TZ)
    assert plan.action == "get_task"
    assert plan.target == "task"
    assert plan.parameters["title"] == "Study"


def test_delete_requires_confirmation():
    plan = parse_transcript("Delete Study", TZ)
    assert plan.action == "delete_task"
    assert plan.requires_confirmation is True


def test_list_tomorrow_produces_a_day_range():
    plan = parse_transcript("What tasks do I have tomorrow?", "Asia/Kolkata")
    assert plan.action == "list_tasks"
    assert plan.parameters.get("dateFrom")
    assert plan.parameters.get("dateTo")


def test_rule_fallback_lists_todo_lists():
    plan = parse_transcript("Show me my To-Do lists", TZ, "en")
    assert plan.action == "list_todo_lists"
    assert plan.target == "todo_lists"


def test_unsupported_command_is_flagged():
    plan = parse_transcript("play some music", "Asia/Kolkata")
    assert plan.unsupported is True
    assert plan.clarification


def test_hindi_create_is_detected_and_titled():
    plan = parse_transcript("आज शाम 9 बजे Study का task बनाओ।", "Asia/Kolkata")
    assert plan.action == "create_task"
    assert plan.parameters["title"] == "Study"
    assert plan.language == "hi"


def test_responses_render_in_english_and_hindi():
    plan = parse_transcript("Create a task named Study for 9 PM today.", TZ)
    forwarded = {
        "data": {
            "command": {"title": "Study", "dueDateTime": plan.parameters["dueAt"]},
            "result": {"message": "ok", "data": {"task": {"title": "Study", "dueDateTime": plan.parameters["dueAt"]}}},
        }
    }
    english = build_message(plan, forwarded, TZ, "en")
    hindi = build_message(plan, forwarded, TZ, "hi")
    assert "Study" in english and "created" in english
    assert "Study" in hindi and "बन" in hindi


def test_status_message_reflects_verified_status():
    plan = parse_transcript("Have I completed Study?", TZ)
    done = {"data": {"result": {"data": {"task": {"title": "Study", "status": "Completed"}}}}}
    pending = {"data": {"result": {"data": {"task": {"title": "Study", "status": "Pending"}}}}}
    assert build_message(plan, done, TZ, "en").startswith("Yes")
    assert build_message(plan, pending, TZ, "en").startswith("No")


def test_delete_confirmation_prompt_is_localized():
    plan = parse_transcript("Delete Study", TZ)
    forwarded = {"data": {"requiresConfirmation": True, "command": {"title": "Study"}}}
    assert "Study" in build_message(plan, forwarded, TZ, "en")
    assert "Study" in build_message(plan, forwarded, TZ, "hi")
