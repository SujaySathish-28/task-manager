import json

from fastapi import APIRouter, File, Form, HTTPException, Request, UploadFile
from fastapi.responses import JSONResponse, Response
from pydantic import ValidationError

from ..config import settings
from ..schemas import (
    AssistantChatRequest,
    AssistantConfirmRequest,
    ChatTurn,
    IntentCommand,
    SpeechRequest,
    TranscriptionResponse,
    VoiceCommandRequest,
)
from ..services.assistant import chat_with_assistant, confirm_pending
from ..services.intent import IntentPlan
from ..services.interpreter import interpret
from ..services.languages import language_name, normalize_language
from ..services.responses import build_message, error_message
from ..services.speech import transcribe_audio
from ..services.task_client import forward_command
from ..services.tts import synthesize_speech

router = APIRouter(tags=["voice"])


def _with_metadata(payload: dict, metadata: dict[str, object]) -> dict:
    """Merge non-sensitive metadata (transcript, language) into a response payload."""
    if not isinstance(payload, dict):
        return payload
    payload.update(metadata)
    data = payload.get("data")
    if isinstance(data, dict):
        for key, value in metadata.items():
            data.setdefault(key, value)
    return payload


def _has_dates(parameters: dict | None) -> bool:
    parameters = parameters or {}
    return bool(parameters.get("dateFrom") or parameters.get("dateTo"))


def _command_from_plan(plan) -> dict:
    """Map an :class:`IntentPlan` onto the Express command contract."""
    parameters = plan.parameters or {}
    payload = {
        "action": plan.action,
        "target": plan.target,
        "title": parameters.get("title"),
        "description": parameters.get("description"),
        "dueDateTime": parameters.get("dueAt"),
        "priority": parameters.get("priority"),
        "status": parameters.get("status"),
        "targetItemId": parameters.get("targetItemId"),
        "listName": parameters.get("listName"),
        "needsClarification": plan.needs_clarification,
        "clarificationQuestion": plan.clarification,
    }
    if _has_dates(parameters):
        payload["dateFrom"] = parameters.get("dateFrom")
        payload["dateTo"] = parameters.get("dateTo")
    return IntentCommand.model_validate(payload).to_payload()


def _plan_from_command(command: dict, language: str | None) -> IntentPlan:
    """Rebuild a minimal plan from a client-confirmed command so responses localize."""
    parameters = {"title": command.get("title")}
    if command.get("dueDateTime"):
        parameters["dueAt"] = command["dueDateTime"]
    if command.get("listName"):
        parameters["listName"] = command["listName"]
    return IntentPlan(
        action=command.get("action"),
        target=command.get("target"),
        parameters=parameters,
        language=language,
        requires_confirmation=str(command.get("action", "")).startswith("delete_"),
    )


@router.post("/transcribe", response_model=TranscriptionResponse)
async def transcribe(file: UploadFile = File(...), language: str | None = Form(default=None)) -> TranscriptionResponse:
    transcription = await transcribe_audio(file, normalize_language(language))
    return TranscriptionResponse(
        transcript=transcription.text,
        language=transcription.language,
        languageName=transcription.language_name,
        languageProbability=transcription.language_probability,
        languageConfidence=transcription.language_probability,
        duration=transcription.duration,
        provider=transcription.provider,
    )


@router.post("/speak")
async def speak(payload: SpeechRequest) -> Response:
    speech = await synthesize_speech(payload.text, normalize_language(payload.language))
    return Response(
        content=speech.audio,
        media_type=speech.media_type,
        headers={
            "Cache-Control": "no-store",
            "X-TTS-Provider": speech.provider,
            "X-TTS-Model": speech.model,
        },
    )


@router.post("/chat")
async def chat(request: Request, file: UploadFile | None = File(default=None)) -> dict:
    """General assistant turn: optional audio, conversation history, and tools."""
    content_type = request.headers.get("content-type", "")
    transcript = ""
    history: list[ChatTurn] = []
    timezone = settings.user_timezone
    requested_language: str | None = None
    detected_language: str | None = None
    detected_language_name: str | None = None

    if content_type.startswith("multipart/form-data"):
        form = await request.form()
        transcript = str(form.get("transcript") or "").strip()
        timezone = str(form.get("timezone") or settings.user_timezone)
        requested_language = normalize_language(str(form.get("language") or "") or None)
        raw_history = form.get("history")
        if raw_history:
            try:
                parsed_history = json.loads(str(raw_history))
                history = [ChatTurn.model_validate(turn) for turn in parsed_history]
            except (ValueError, TypeError, ValidationError) as exc:
                raise HTTPException(status_code=422, detail="Invalid conversation history.") from exc
        if file is not None:
            transcription = await transcribe_audio(file, requested_language)
            transcript = transcription.text
            detected_language = transcription.language
            detected_language_name = transcription.language_name
    else:
        try:
            body = AssistantChatRequest.model_validate(await request.json())
        except (ValidationError, ValueError) as exc:
            raise HTTPException(status_code=422, detail="Invalid chat request.") from exc
        transcript = (body.transcript or "").strip()
        history = body.history
        timezone = body.timezone or settings.user_timezone
        requested_language = normalize_language(body.language)

    if not transcript:
        raise HTTPException(status_code=422, detail="A transcript is required.")

    result = await chat_with_assistant(transcript, history, timezone, requested_language, request)
    language = result.language or detected_language or requested_language
    language_label = detected_language_name or language_name(language)
    pending = None
    if result.pending is not None:
        pending = {
            "id": result.pending.id,
            "tool": result.pending.tool,
            "description": result.pending.description,
        }
    device_action = result.device_action
    if device_action is not None and hasattr(device_action, "to_payload"):
        device_action = device_action.to_payload()
    requires_confirmation = pending is not None or bool(
        isinstance(device_action, dict) and device_action.get("requiresConfirmation")
    )
    data = {
        "reply": result.reply,
        "language": language,
        "languageName": language_label,
        "transcript": transcript,
        "actions": result.actions or [],
        "pendingConfirmation": pending,
        "pendingDeviceAction": device_action,
        "needsClarification": False,
        "requiresConfirmation": requires_confirmation,
    }
    return {"success": True, "data": data, "message": result.reply}


@router.post("/chat/confirm")
async def chat_confirm(payload: AssistantConfirmRequest, request: Request) -> dict:
    """Execute a destructive action the user explicitly confirmed."""
    outcome = await confirm_pending(payload.id, request)
    return {
        "success": True,
        "data": {"reply": outcome.summary, "action": outcome.action},
        "message": outcome.summary,
    }


@router.post("/command")
async def command(request: Request, file: UploadFile | None = File(default=None)) -> dict:
    content_type = request.headers.get("content-type", "")
    transcript = ""
    submitted_command = None
    timezone = settings.user_timezone
    confirmed = False
    command_id = None
    detected_language: str | None = None
    detected_language_name: str | None = None
    requested_language: str | None = None
    context: list[dict[str, str]] = []

    if content_type.startswith("multipart/form-data"):
        form = await request.form()
        transcript = str(form.get("transcript") or "")
        timezone = str(form.get("timezone") or settings.user_timezone)
        confirmed = str(form.get("confirmed") or "false").lower() == "true"
        command_id = str(form.get("commandId") or form.get("command_id") or "") or None
        requested_language = normalize_language(str(form.get("language") or "") or None)
        if form.get("context"):
            context = json.loads(str(form["context"]))
        if form.get("command"):
            submitted_command = json.loads(str(form["command"]))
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
        requested_language = normalize_language(body.language)
        detected_language = requested_language
        context = body.context

    if not transcript and not submitted_command:
        return {"success": False, "error": {"message": "Transcript or command is required."}}

    detected_language_name = detected_language_name or language_name(detected_language)
    metadata = {
        "transcript": transcript or None,
        "language": detected_language,
        "languageName": detected_language_name,
    }

    try:
        plan = None
        if submitted_command is not None:
            try:
                command_payload = IntentCommand.model_validate(submitted_command).to_payload()
            except Exception:  # noqa: BLE001 - reject client-forged commands
                return {"success": False, "error": {"message": "That command is not supported."}, **metadata}
            plan = _plan_from_command(command_payload, detected_language)
        else:
            plan = await interpret(transcript, timezone, detected_language, context)
            if plan.assistant_response:
                reply = plan.assistant_response
                return {
                    "success": True,
                    "data": {
                        "command": None,
                        "assistantResponse": reply,
                        "needsClarification": False,
                        "requiresConfirmation": False,
                        "result": None,
                        **metadata,
                    },
                    "message": reply,
                }
            if plan.unsupported or plan.needs_clarification:
                question = plan.clarification or "I could not identify a supported command."
                return {
                    "success": True,
                    "data": {
                        "command": None,
                        "needsClarification": True,
                        "requiresConfirmation": False,
                        "result": None,
                        "clarification": {"question": question},
                        **metadata,
                    },
                    "message": question,
                }
            command_payload = _command_from_plan(plan)

        if not confirmed:
            return {
                "success": True,
                "data": {
                    "command": command_payload,
                    "needsClarification": False,
                    "requiresConfirmation": True,
                    "result": None,
                    **metadata,
                },
                "message": "Please review and confirm this action.",
            }

        forwarded = await forward_command(
            request,
            {
                "transcript": transcript or None,
                "command": command_payload,
                "confirmed": confirmed,
                "commandId": command_id,
                "timezone": timezone,
                "language": detected_language,
            },
        )
    except HTTPException as exc:
        message = error_message(detected_language, exc.status_code, str(exc.detail))
        return JSONResponse(
            status_code=exc.status_code,
            content={"success": False, "error": {"message": str(exc.detail)}, "message": message, **metadata},
        )

    merged = _with_metadata(forwarded, metadata)
    localized = build_message(plan, forwarded, timezone, detected_language) if plan else None
    if localized and isinstance(merged, dict):
        merged["message"] = localized
    return merged
