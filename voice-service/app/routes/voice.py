import json

from fastapi import APIRouter, File, Form, Request, UploadFile

from ..config import settings
from ..schemas import TranscriptionResponse, VoiceCommandRequest
from ..services.intent import parse_transcript
from ..services.languages import language_name, normalize_language
from ..services.speech import transcribe_audio
from ..services.task_client import forward_command

router = APIRouter(prefix="/api/voice", tags=["voice"])


def _with_metadata(payload: dict, metadata: dict[str, object]) -> dict:
    """Merge non-sensitive metadata (transcript, language) into a response payload."""
    if not isinstance(payload, dict):
        return payload
    data = payload.get("data")
    if isinstance(data, dict):
        for key, value in metadata.items():
            data.setdefault(key, value)
    else:
        for key, value in metadata.items():
            payload.setdefault(key, value)
    return payload


@router.post("/transcribe", response_model=TranscriptionResponse)
async def transcribe(
    file: UploadFile = File(...),
    language: str | None = Form(default=None),
) -> TranscriptionResponse:
    result = await transcribe_audio(file, language)
    confidence = result.language_probability
    return TranscriptionResponse(
        success=True,
        transcript=result.text,
        language=result.language,
        languageName=result.language_name,
        languageProbability=confidence,
        languageConfidence=confidence,
        duration=result.duration,
    )


@router.post("/command")
async def command(request: Request, file: UploadFile | None = File(default=None)) -> dict:
    content_type = request.headers.get("content-type", "")
    detected_language: str | None = None
    detected_language_name: str | None = None
    if content_type.startswith("multipart/form-data"):
        form = await request.form()
        transcript = str(form.get("transcript") or "")
        timezone = str(form.get("timezone") or settings.user_timezone)
        confirmed = str(form.get("confirmed") or "false").lower() == "true"
        command_id = str(form.get("command_id") or "") or None
        requested_language = str(form.get("language") or "") or None
        submitted_command = json.loads(str(form["command"])) if form.get("command") else None
        if file is not None:
            transcription = await transcribe_audio(file, requested_language)
            transcript = transcription.text
            detected_language = transcription.language
            detected_language_name = transcription.language_name
    else:
        body = VoiceCommandRequest.model_validate(await request.json())
        transcript = body.transcript or ""
        timezone = body.timezone or settings.user_timezone
        confirmed = body.confirmed
        command_id = body.command_id
        submitted_command = body.command
        detected_language = normalize_language(body.language)
    if not transcript and not submitted_command:
        return {"success": False, "error": {"message": "Transcript or command is required."}}
    detected_language_name = detected_language_name or language_name(detected_language)
    metadata = {"transcript": transcript or None, "language": detected_language, "languageName": detected_language_name}
    parsed_result = None if submitted_command else parse_transcript(transcript, timezone)
    if parsed_result:
        parameters = parsed_result.parameters
        action = parsed_result.intent
        target = "task" if action in {"create_task", "update_task", "complete_task", "delete_task", "get_task"} else "tasks" if action == "list_tasks" else "todo_list" if action == "create_todo_list" else "todo_item"
        parsed = {"action": action, "target": target, "title": parameters.get("title"), "description": parameters.get("description"), "dueDateTime": parameters.get("dueAt"), "priority": parameters.get("priority", "Medium"), "status": parameters.get("status", "Pending"), "targetItemId": parameters.get("targetItemId"), "listName": parameters.get("listName"), "needsClarification": bool(parsed_result.clarificationQuestion), "clarificationQuestion": parsed_result.clarificationQuestion}
    else:
        parsed = submitted_command
    if parsed_result and parsed_result.clarificationQuestion:
        return {"success": True, "data": {"command": parsed, "needsClarification": True, "requiresConfirmation": False, "result": None, **metadata}, "message": parsed_result.clarificationQuestion}
    result = await forward_command(request, {"transcript": transcript or None, "command": parsed, "confirmed": confirmed, "commandId": command_id, "timezone": timezone, "language": detected_language})
    return _with_metadata(result, metadata)