"""Registry of allowlisted Android device actions.

The AI model can only choose a registered action name and validated
human-friendly arguments (an app name, contact name, or settings key).  No
package names, phone numbers, file paths, or URLs are accepted from the model:
the Android app resolves those on-device using official launcher, contacts,
dialer, package-installer and settings intents.

Future integrations (calendar, email, WhatsApp drafting, navigation, music,
files, smart home, third-party apps) can register another
:class:`DeviceActionSpec` here.  The registry supplies the model-facing tool
schema while the mobile/native layer enforces permissions and confirmation.
"""

from __future__ import annotations

import secrets
from dataclasses import dataclass
from typing import Any, Callable, Literal

from pydantic import BaseModel, ConfigDict, Field, ValidationError

SYSTEM_SETTING_VALUES: tuple[str, ...] = (
    "settings",
    "wifi",
    "bluetooth",
    "location",
    "sound",
    "display",
    "battery",
    "data_usage",
    "airplane_mode",
    "nfc",
    "device_info",
    "security",
    "accessibility",
    "apps",
    "notifications",
    "date_time",
    "language",
    "storage",
)

_SETTING_LABELS = {
    "settings": "Settings",
    "wifi": "Wi-Fi settings",
    "bluetooth": "Bluetooth settings",
    "location": "Location settings",
    "sound": "Sound settings",
    "display": "Display settings",
    "battery": "battery settings",
    "data_usage": "data usage settings",
    "airplane_mode": "airplane mode settings",
    "nfc": "NFC settings",
    "device_info": "device info settings",
    "security": "security settings",
    "accessibility": "accessibility settings",
    "apps": "app settings",
    "notifications": "notification settings",
    "date_time": "date and time settings",
    "language": "language settings",
    "storage": "storage settings",
}


class DeviceActionError(ValueError):
    """Raised when a device action name or its arguments are invalid."""


class _DeviceArgs(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class OpenApplicationArgs(_DeviceArgs):
    app_name: str = Field(min_length=1, max_length=100)


class ContactNameArgs(_DeviceArgs):
    contact_name: str = Field(min_length=1, max_length=100)


class UninstallApplicationArgs(_DeviceArgs):
    app_name: str = Field(min_length=1, max_length=100)


class OpenSystemSettingArgs(_DeviceArgs):
    setting: Literal[
        "settings",
        "wifi",
        "bluetooth",
        "location",
        "sound",
        "display",
        "battery",
        "data_usage",
        "airplane_mode",
        "nfc",
        "device_info",
        "security",
        "accessibility",
        "apps",
        "notifications",
        "date_time",
        "language",
        "storage",
    ]


@dataclass(frozen=True, slots=True)
class DeviceActionSpec:
    """One allowlisted on-device action exposed to the AI model."""

    name: str
    description: str
    args_model: type[BaseModel]
    parameters: dict[str, Any]
    requires_confirmation: bool
    permissions: tuple[str, ...]
    describe: Callable[[Any], str]
    category: str = "android"


@dataclass(slots=True)
class DeviceAction:
    """Validated action handed to the Android app for execution."""

    id: str
    action: str
    arguments: dict[str, Any]
    description: str
    requires_confirmation: bool
    permissions: tuple[str, ...] = ()
    category: str = "android"

    def to_payload(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "action": self.action,
            "category": self.category,
            "arguments": self.arguments,
            "description": self.description,
            "requiresConfirmation": self.requires_confirmation,
            "permissions": list(self.permissions),
        }


def _schema(properties: dict[str, Any], required: list[str]) -> dict[str, Any]:
    return {
        "type": "object",
        "properties": properties,
        "required": required,
        "additionalProperties": False,
    }


def _app_name_schema() -> dict[str, Any]:
    return {
        "type": "string",
        "description": "Application name as the user said it, not a package ID.",
    }


def _contact_name_schema() -> dict[str, Any]:
    return {
        "type": "string",
        "description": "Contact name as the user said it. Resolved on-device; never ask for the phone number.",
    }


class DeviceActionRegistry:
    """Extensible registry of validated device actions."""

    def __init__(self) -> None:
        self._specs: dict[str, DeviceActionSpec] = {}

    def register(self, spec: DeviceActionSpec) -> None:
        if spec.name in self._specs:
            raise ValueError(f"device action already registered: {spec.name}")
        self._specs[spec.name] = spec

    def get(self, name: str) -> DeviceActionSpec | None:
        return self._specs.get(name)

    def is_registered(self, name: str) -> bool:
        return name in self._specs

    def names(self) -> tuple[str, ...]:
        return tuple(self._specs)

    def tool_definitions(self) -> list[dict[str, Any]]:
        return [
            {
                "type": "function",
                "function": {
                    "name": spec.name,
                    "description": spec.description,
                    "parameters": spec.parameters,
                },
            }
            for spec in self._specs.values()
        ]

    def execute(self, name: str, arguments: Any) -> DeviceAction:
        spec = self._specs.get(name)
        if spec is None:
            raise DeviceActionError("unsupported device action")
        if not isinstance(arguments, dict):
            raise DeviceActionError("invalid arguments: expected an object")
        try:
            validated = spec.args_model.model_validate(arguments)
        except ValidationError as exc:
            first = exc.errors()[0] if exc.errors() else {}
            message = str(first.get("msg", "invalid arguments"))
            raise DeviceActionError(f"invalid arguments: {message}") from exc
        try:
            description = spec.describe(validated)
        except Exception:  # noqa: BLE001 - description is display-only
            description = f"Run {spec.name}."
        return DeviceAction(
            id=secrets.token_urlsafe(12),
            action=spec.name,
            arguments=validated.model_dump(),
            description=description,
            requires_confirmation=spec.requires_confirmation,
            permissions=spec.permissions,
            category=spec.category,
        )


device_action_registry = DeviceActionRegistry()

device_action_registry.register(
    DeviceActionSpec(
        name="open_application",
        description=(
            "Open an installed application on the user's Android device by its visible "
            "name. This does not require confirmation."
        ),
        args_model=OpenApplicationArgs,
        parameters=_schema({"app_name": _app_name_schema()}, ["app_name"]),
        requires_confirmation=False,
        permissions=(),
        describe=lambda args: f"Open {args.app_name}.",
    )
)

device_action_registry.register(
    DeviceActionSpec(
        name="find_contact",
        description=(
            "Look up a contact by name on the user's Android device and return their "
            "phone number. Requires the device Contacts permission."
        ),
        args_model=ContactNameArgs,
        parameters=_schema({"contact_name": _contact_name_schema()}, ["contact_name"]),
        requires_confirmation=False,
        permissions=("contacts",),
        describe=lambda args: f"Look up {args.contact_name} in contacts.",
    )
)

device_action_registry.register(
    DeviceActionSpec(
        name="initiate_call",
        description=(
            "Find a contact by name on the user's Android device and prepare a call. "
            "The user must confirm in the app, then the Android dialer opens; a call is "
            "never placed silently."
        ),
        args_model=ContactNameArgs,
        parameters=_schema({"contact_name": _contact_name_schema()}, ["contact_name"]),
        requires_confirmation=True,
        permissions=("contacts",),
        describe=lambda args: f"Find {args.contact_name} and prepare a call.",
    )
)

device_action_registry.register(
    DeviceActionSpec(
        name="uninstall_application",
        description=(
            "Prepare to uninstall an installed app by its visible name. The user must "
            "confirm in the app and Android's own uninstall confirmation screen; the app "
            "is never removed silently."
        ),
        args_model=UninstallApplicationArgs,
        parameters=_schema({"app_name": _app_name_schema()}, ["app_name"]),
        requires_confirmation=True,
        permissions=(),
        describe=lambda args: f"Prepare to uninstall {args.app_name}.",
    )
)

device_action_registry.register(
    DeviceActionSpec(
        name="open_system_setting",
        description=(
            "Open an Android system settings screen. This only opens the screen for the "
            "user and never toggles Wi-Fi, Bluetooth, or other protected settings directly."
        ),
        args_model=OpenSystemSettingArgs,
        parameters=_schema(
            {
                "setting": {
                    "type": "string",
                    "enum": list(SYSTEM_SETTING_VALUES),
                    "description": "Which supported settings screen to open.",
                }
            },
            ["setting"],
        ),
        requires_confirmation=False,
        permissions=(),
        describe=lambda args: f"Open {_SETTING_LABELS.get(args.setting, 'settings')}.",
    )
)


def is_device_action(name: str) -> bool:
    return device_action_registry.is_registered(name)


def device_tool_definitions() -> list[dict[str, Any]]:
    return device_action_registry.tool_definitions()


def execute_device_action(name: str, arguments: Any) -> DeviceAction:
    return device_action_registry.execute(name, arguments)
