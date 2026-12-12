from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, model_validator


# The set of task/To-Do operations Express executes.  Kept in lockstep with
# ``server/utilities/voiceCommandValidation.js``.
AllowedAction = Literal[
    "create_task",
    "list_tasks",
    "get_task",
    "update_task",
    "complete_task",
    "delete_task",
    "create_todo_list",
    "list_todo_lists",
    "rename_todo_list",
    "delete_todo_list",
    "add_todo_item",
    "update_todo_item",
    "complete_todo_item",
    "delete_todo_item",
    "list_todo_items",
]

AllowedTarget = Literal["task", "tasks", "todo_list", "todo_lists", "todo_item", "todo_items"]

ACTION_TARGETS: dict[str, tuple[str, ...]] = {
    "create_task": ("task",),
    "list_tasks": ("tasks",),
    "get_task": ("task",),
    "update_task": ("task",),
    "complete_task": ("task",),
    "delete_task": ("task",),
    "create_todo_list": ("todo_list",),
    "list_todo_lists": ("todo_lists",),
    "rename_todo_list": ("todo_list",),
    "delete_todo_list": ("todo_list",),
    "add_todo_item": ("todo_item",),
    "update_todo_item": ("todo_item",),
    "complete_todo_item": ("todo_item",),
    "delete_todo_item": ("todo_item",),
    "list_todo_items": ("todo_items",),
}


class TranscriptionResponse(BaseModel):
    """Result of a speech-to-text request."""

    success: bool = True
    transcript: str
    language: str | None = None
    languageName: str | None = None
    # Whisper reports a 0..1 probability for the detected language. Exposed under
    # both names: ``languageConfidence`` reads naturally and ``languageProbability``
    # is kept for existing callers.
    languageProbability: float | None = None
    languageConfidence: float | None = None
    duration: float | None = None
    provider: str | None = None


class SpeechRequest(BaseModel):
    """Text to speak through the configured TTS provider."""

    text: str = Field(min_length=1, max_length=600)
    language: str | None = Field(default=None, max_length=20)


class VoiceCommandRequest(BaseModel):
    """Inbound command body from the React client."""

    model_config = ConfigDict(populate_by_name=True)

    transcript: str | None = Field(default=None, max_length=2000)
    confirmed: bool = False
    command_id: str | None = Field(default=None, alias="commandId", max_length=100)
    timezone: str | None = Field(default=None, max_length=100)
    language: str | None = Field(default=None, max_length=20)
    command: dict[str, Any] | None = None
    context: list[dict[str, str]] = Field(default_factory=list, max_length=12)


class ChatTurn(BaseModel):
    """One prior turn in the general assistant conversation."""

    role: Literal["user", "assistant"]
    content: str = Field(min_length=1, max_length=2000)


class AssistantChatRequest(BaseModel):
    """Inbound general-assistant chat turn from the React client."""

    model_config = ConfigDict(populate_by_name=True)

    transcript: str | None = Field(default=None, max_length=2000)
    history: list[ChatTurn] = Field(default_factory=list, max_length=20)
    timezone: str | None = Field(default=None, max_length=100)
    language: str | None = Field(default=None, max_length=20)


class AssistantConfirmRequest(BaseModel):
    """Confirmation for a pending destructive assistant action."""

    id: str = Field(min_length=1, max_length=200)


class TaskPayload(BaseModel):
    title: str | None = None
    description: str | None = None
    status: str | None = None
    priority: str | None = None
    dueDateTime: str | None = None
    tags: list[str] | None = None

    @model_validator(mode="after")
    def _trim_strings(self) -> "TaskPayload":
        if self.title is not None and isinstance(self.title, str):
            self.title = self.title.strip() or None
        if self.description is not None and isinstance(self.description, str):
            self.description = self.description.strip() or None
        return self


class IntentCommand(BaseModel):
    """Strict schema for a structured command sent to Express.

    Used to validate both AI-provider output and the commands this service builds
    before forwarding them.  It mirrors the Express validator so an invalid plan
    can never reach the task API.
    """

    action: AllowedAction
    target: AllowedTarget
    title: str | None = None
    description: str | None = None
    dueDateTime: str | None = None
    priority: str | None = None
    status: str | None = None
    targetItemId: str | None = None
    listName: str | None = None
    dateFrom: str | None = None
    dateTo: str | None = None
    needsClarification: bool = False
    clarificationQuestion: str | None = None

    @model_validator(mode="after")
    def _validate(self) -> "IntentCommand":
        if self.target not in ACTION_TARGETS[self.action]:
            raise ValueError("action and target do not match")
        if self.priority is not None and self.priority not in {"Low", "Medium", "High"}:
            raise ValueError("priority must be Low, Medium, or High")
        if self.status is not None and self.status not in {"Pending", "In Progress", "Completed"}:
            raise ValueError("status is invalid")
        if self.dueDateTime is not None:
            from datetime import datetime

            try:
                datetime.fromisoformat(self.dueDateTime.replace("Z", "+00:00"))
            except ValueError as exc:
                raise ValueError("dueDateTime must be ISO-8601") from exc
        if not self.needsClarification:
            if self.action in {"create_task", "update_task", "complete_task", "delete_task", "get_task"} and not (
                self.title or self.targetItemId
            ):
                raise ValueError("a task title or target ID is required")
            if self.action == "create_todo_list" and not self.listName:
                raise ValueError("a To-Do list name is required")
            if self.action in {"rename_todo_list", "delete_todo_list", "list_todo_items"} and not self.listName:
                raise ValueError("a To-Do list name is required")
            if self.action in {"add_todo_item", "update_todo_item", "complete_todo_item", "delete_todo_item"} and not (
                self.title and self.listName
            ):
                raise ValueError("an item title and list name are required")
        return self

    def to_payload(self) -> dict[str, Any]:
        return self.model_dump(exclude_none=False)


class AIIntent(BaseModel):
    """Schema the AI provider must return (JSON object)."""

    model_config = ConfigDict(extra="ignore")

    action: AllowedAction | Literal["respond"]
    assistant_response: str | None = Field(default=None, max_length=1200)
    title: str | None = None
    description: str | None = None
    due_datetime: str | None = None
    priority: str | None = None
    status: str | None = None
    list_name: str | None = None
    target_item_id: str | None = None
    date_from: str | None = None
    date_to: str | None = None
    needs_clarification: bool = False
    clarification_question: str | None = None
