from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, model_validator


AllowedIntent = Literal[
    "create_task",
    "list_tasks",
    "get_task",
    "update_task",
    "complete_task",
    "delete_task",
    "create_todo_list",
    "list_todo_lists",
    "add_todo_item",
    "list_todo_items",
    "complete_todo_item",
    "delete_todo_item",
]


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


class VoiceCommandRequest(BaseModel):
    """Inbound command body from the React client."""

    model_config = ConfigDict(populate_by_name=True)

    transcript: str | None = Field(default=None, max_length=2000)
    confirmed: bool = False
    command_id: str | None = Field(default=None, alias="commandId", max_length=100)
    timezone: str | None = Field(default=None, max_length=100)
    language: str | None = Field(default=None, max_length=20)
    command: dict[str, Any] | None = None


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


class VoiceCommandResult(BaseModel):
    """Structured interpretation produced by the intent parser."""

    success: bool
    transcript: str | None = None
    intent: AllowedIntent | None = None
    parameters: dict[str, Any] = {}
    requiresConfirmation: bool = False
    clarificationQuestion: str | None = None
    message: str | None = None
    data: dict[str, Any] | None = None