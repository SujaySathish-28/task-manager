# Phase 5 — Android Device Control & Advanced Assistant Capabilities

Phase 5 builds on the Phase 4 AI tool-calling pipeline. The AI model can now request allowlisted Android device actions; the Android app resolves the user's human-friendly words (app name, contact name, settings screen) on-device, enforces permissions and confirmations, and uses official Android intents.

No task/authentication/database APIs were rewritten. The Node/Express backend and MongoDB models are unchanged.

---

## 1. Implemented capabilities

### Application management
- Lists launchable apps on-device through Android's `LauncherApps` service for the current user.
- Resolves a spoken/typed app name by exact label first, then partial label. Package IDs are never accepted from the AI model.
- Handles:
  - **Not installed** → conversational reply: `I couldn't find an app named "…" on this device.`
  - **Ambiguous name** → asks the user to say the full name, listing matching apps.
  - **Cannot open / no launcher activity** → friendly failure message.
- Opens the app with an explicit launcher `Intent` (`ACTION_MAIN` + `CATEGORY_LAUNCHER`).

### Contacts and calling
- `READ_CONTACTS` is declared in the manifest and requested only when a contact lookup/call is requested (or via the new Contacts access tile on the Assistant screen).
- Searches `ContactsContract.CommonDataKinds.Phone` by display name on the device, returning contact ID, name, number, and phone type label.
- Duplicate/ambiguous names show a picker card so the user selects the right contact/number. The selected number is resolved in the app, never sent to the AI backend.
- Calling always requires confirmation in the app first, then opens the Android dialer via `ACTION_DIAL` with the `tel:` URI pre-filled. The user still presses the call button in the dialer; no `CALL_PHONE` permission is requested and calls are never placed silently.
- `find_contact` can also look up and read out a contact's number without preparing a call.

### Application uninstall flow
- Resolves the requested app name to an installed launchable app.
- Verifies it is uninstallable: refuses Taskflow itself and system apps (`ApplicationInfo.FLAG_SYSTEM`).
- Requires confirmation in the assistant UI, then launches Android's own uninstall confirmation screen via `ACTION_DELETE` + `package:` URI.
- The app is never removed silently or through unauthorized methods; the assistant says Android is asking the user to confirm.

### System settings
- Allowlisted settings keys map to standard Android `Settings.ACTION_*` screens:
  `settings`, `wifi`, `bluetooth`, `location`, `sound`, `display`, `battery`, `data_usage`, `airplane_mode`, `nfc`, `device_info`, `security`, `accessibility`, `apps`, `notifications`, `date_time`, `language`, `storage`.
- Only opens the settings screen; it does not toggle protected radios/settings directly. The user interacts with the system UI.
- Unsupported keys and unavailable OEM screens return a friendly error.

### Future integration architecture
- Backend `DeviceActionRegistry` (`voice-service/app/services/device_actions.py`) exposes each device capability as a `DeviceActionSpec` with:
  - unique action name,
  - description,
  - Pydantic argument schema (strict `extra="forbid"`),
  - JSON-schema tool definition for the LLM,
  - confirmation requirement,
  - permission labels (e.g. `contacts`),
  - category (default `android`) and response description builder.
- New backend modules (Calendar, Email drafting, WhatsApp drafting, Navigation, Music, Files, Smart Home, third-party apps) can register a spec without modifying intent recognition, conversation history, or `/voice/chat` plumbing. The registry's `tool_definitions()` is merged automatically into the model tools, and `execute_tool()` dispatches registered device actions automatically.
- On-device execution follows the same pattern: add a method to `DeviceActions.kt`, expose it through `AssistantBridge.kt`, `VoicePlatform`, and handle it in `VoiceAssistantController` with the same confirmation/permission UI and native-result speech flow.
- New permissions must be declared in `AndroidManifest.xml`, requested at runtime via `VoicePermissions`, and enforced again natively.

---

## 2. Architecture and communication flow

```
Microphone / typed text
        │
        ▼
Flutter VoiceAssistantController
        │  POST /voice/chat (transcript, history, timezone, language)
        ▼
voice-service (FastAPI)
        │  LLM chat completion with tool definitions
        │  ├─ task/To-Do tools → existing Express API (unchanged)
        │  └─ device actions → DeviceActionRegistry validates args
        │       returns queued_on_device, does not execute on device
        ▼
/voice/chat response: { reply, pendingConfirmation?, pendingDeviceAction? }
        │
        ▼
VoiceAssistantController
        │  MethodChannel('com.taskflow.taskflow_mobile/assistant')
        ▼
AssistantBridge.kt
        │
        ▼
DeviceActions.kt  (LauncherApps / ContactsContract / ACTION_DIAL /
        │          ACTION_DELETE / Settings intents)
        ▼
Android system UI / app launch / dialer / uninstall dialog / settings screen
        │
        ▼
Native result map or PlatformException → assistant conversational turn
        ▼
POST /voice/speak → ElevenLabs audio → native MediaPlayer playback
```

Key boundary rules:
- The LLM only supplies an allowlisted action name plus human-friendly app/contact name or setting key. It cannot supply package IDs, phone numbers, contact IDs, URLs, file paths, or arbitrary intents.
- `open_application` and `open_system_setting` execute immediately after the reply and speak the native result.
- `initiate_call` and `uninstall_application` require an in-app confirmation card; calls then open the dialer, and uninstalls open Android's package-installer dialog.
- `find_contact` and `initiate_call` require Contacts permission; denial is shown in the conversation and no contact search occurs.
- Only one device action is prepared per assistant turn; server-side destructive task confirmations and device actions cannot be pending together.
- A new device action clears any previous pending confirmation/card.

---

## 3. Files created

| File | Purpose |
|---|---|
| `mobile/android/app/src/main/kotlin/com/taskflow/taskflow_mobile/DeviceActions.kt` | Native allowlisted device actions: launcher app resolution/opening, uninstall validation + `ACTION_DELETE`, contacts query, `ACTION_DIAL`, settings allowlist. |
| `mobile/lib/core/widgets/contacts_permission_tile.dart` | Contacts permission status/request tile for the Assistant screen. |
| `voice-service/app/services/device_actions.py` | `DeviceActionRegistry`, specs, strict Pydantic argument models, tool definition generation, payload conversion. |
| `voice-service/tests/test_device_actions.py` | Registry/validation/route/assistant integration tests for device actions. |
| `PHASE5_SUMMARY.md` | This documentation. |

## 4. Files modified

| File | Change |
|---|---|
| `mobile/android/app/src/main/AndroidManifest.xml` | Added `READ_CONTACTS`; added `<queries>` for launcher, `DIAL` (`tel:`), and `DELETE` (`package:`). No `QUERY_ALL_PACKAGES`, no `CALL_PHONE`. |
| `mobile/android/app/src/main/kotlin/com/taskflow/taskflow_mobile/AssistantBridge.kt` | Added MethodChannel methods `openApplication`, `findUninstallableApplication`, `requestUninstall`, `searchContacts`, `dialNumber`, `openSystemSetting`; maps `DeviceActionException` to platform errors. |
| `mobile/lib/features/assistant/data/voice_api.dart` | Added `PendingDeviceAction` model and parsing of `pendingDeviceAction` in chat results; confirmation validation accepts either pending confirmation or pending device action. |
| `mobile/lib/features/assistant/data/voice_platform.dart` | Added `DeviceAppInfo`, `ContactCandidate`, six platform methods with MethodChannel implementation, and `ensureContacts()` permission request. |
| `mobile/lib/features/assistant/presentation/voice_assistant_controller.dart` | Device action handling/state, contact resolution/picker, call/uninstall confirmation, native-result conversation turns and speech, contacts permission flow, clearing pending device state on new turns/reset. |
| `mobile/lib/features/assistant/presentation/assistant_screen.dart` | Added device confirmation card, contact choices card, Contacts permission tile, updated example prompt. |
| `mobile/test/voice_assistant_controller_test.dart` | Extended fakes for platform permissions/device methods; added 11 tests covering open app, missing app, settings, call confirm/dial, duplicates, permission denial, missing contact, find contacts, uninstall flow, system-app refusal, unknown action. |
| `voice-service/app/services/assistant_tools.py` | Added `device_action` to `ToolOutcome`; merged device tool definitions; dispatches registered device actions with queued response. |
| `voice-service/app/services/assistant.py` | Extended system prompt with device-action rules; collects at most one device action per turn; returns it on `AssistantReply`. |
| `voice-service/app/routes/voice.py` | Exposes `pendingDeviceAction` in `/voice/chat` and sets `requiresConfirmation` for confirmation-required device actions. |

No Node/Express server files, MongoDB models, auth logic, or existing Phase 1–4 endpoints were removed or rewritten.

---

## 5. Installation and configuration

### Android / Flutter
No new Dart packages or Gradle dependencies were added for Phase 5. The later openWakeWord wake-word migration adds ONNX Runtime and bundled models; see [WAKEWORD_SUMMARY.md](WAKEWORD_SUMMARY.md). Use the existing project setup:

```bash
cd mobile
flutter pub get
flutter run \
  --dart-define=API_BASE_URL=http://10.0.2.2:5000/api \
  --dart-define=VOICE_API_URL=http://10.0.2.2:8000
```

- `READ_CONTACTS` is requested at runtime when needed. Users can also review/allow it from the Contacts access tile on the Assistant screen.
- Android 11+ package visibility is satisfied through `<queries>` for launcher apps, dial, and package delete; `QUERY_ALL_PACKAGES` is intentionally not requested.
- Physical devices must use the development machine's LAN address (or HTTPS in production) for `API_BASE_URL` / `VOICE_API_URL`.

### Voice service
No new Python dependencies or environment variables were added. Use the existing setup:

```bash
cd voice-service
python -m venv .venv
source .venv/bin/activate          # Windows: .venv\Scripts\activate
pip install -r requirements.txt
uvicorn app.main:app --reload --port 8000
```

### Existing environment variables used (no new ones)
- `mobile` build-time `--dart-define`: `API_BASE_URL`, `VOICE_API_URL`. Wake-word detection uses bundled openWakeWord models and needs no key (see [WAKEWORD_SUMMARY.md](WAKEWORD_SUMMARY.md)).
- `voice-service/.env`: existing LLM settings (`LLM_PROVIDER`, `LLM_MODEL`, `LLM_API_KEY`, `LLM_API_URL`, optional assistant tuning values), `ELEVENLABS_API_KEY`, `BACKEND_API_BASE_URL` / `EXPRESS_API_BASE_URL`, and existing speech/TTS options.
- Device actions require no API key and send no installed-app/contact data to the voice-service.
- Never commit `.env` files or keys.

---

## 6. Testing

### Automated tests run in this phase

| Area | Command | Result |
|---|---|---|
| Flutter/Dart | `cd mobile && flutter test` | **40/40 passed** |
| Flutter analyze | `cd mobile && flutter analyze --no-fatal-infos` | No errors/warnings; only 3 pre-existing info-level lints in alarms/reminders screens |
| Voice service Python | `cd voice-service && python -m pytest -q` | **90/90 passed** (75 existing + 15 new device-action tests) |
| Node server unit | `cd server && npm run test:unit` | **23/23 passed** |

Note: `server` integration tests require a running local MongoDB at `127.0.0.1:27017`; they could not connect in this environment. No server code was changed.

Note: Android/Kotlin compilation (`./gradlew :app:compileDebugKotlin`) could not be completed in this environment because Gradle could not resolve the Flutter Gradle plugin's Kotlin compiler dependency (offline cache miss, then DNS failure for Maven Central). The Android build and on-device checklist below still need to be run before release.

### Android manual test checklist (device/emulator)
1. Build/install with Dart defines above and grant Microphone permission.
2. **Open app:** say/type “Open YouTube” (or another installed app) → app launches and assistant says “Opening …”. Try a missing app (`Open NotARealApp`) → conversational not-found message. Try an ambiguous name (e.g. “Open Gallery” if multiple) → asks for full name.
3. **Settings:** “Open Wi-Fi settings”, “Open Bluetooth settings”, “Open settings” → correct screen opens. Protected radios are not toggled by the assistant.
4. **Calling:**
   - Deny Contacts permission → assistant explains permission is needed; no contact lookup.
   - Grant Contacts permission → “Call <contact>” shows confirmation card with resolved number; cancelling does nothing; confirming opens dialer pre-filled with the number. User must press call in dialer.
   - Duplicate contact name → picker lists each name/number; selecting one shows call confirmation.
   - Missing contact → says contact was not found, no dialer.
5. **Find contact:** “Find <contact>” reads/lists matching contact(s) without opening dialer.
6. **Uninstall:**
   - “Uninstall <user app>” → verification passes, confirmation card warns Android prompt appears; continuing opens Android's uninstall dialog; canceling in Android leaves app installed.
   - System app → refused with explanation; no uninstall intent launched.
7. **Regression checks:** existing login/logout, task CRUD, To-Do lists, reminders, alarms, notifications, wake-word listening, push-to-talk, and spoken task replies still work.

---

## 7. Known limitations / Android restrictions

- Device actions only work in the Android app; other platforms are rejected safely by the controller.
- App/contact/settings resolution relies on the device locale and OEM behavior. App labels that differ by language or duplicate labels may require the user to say the full name. Apps without a launcher activity cannot be opened or uninstalled by name.
- Contact search matches display name substrings (case-insensitive SQLite `LIKE`), returns up to 12 entries, and only exposes phone numbers. It does not resolve email-only contacts. Work/profile and OEM contact providers may behave differently.
- Calls open the system dialer (`ACTION_DIAL`); the user still taps call. Direct `CALL_PHONE` is intentionally not used.
- Uninstall flow only prepares and launches Android's confirmation UI (`ACTION_DELETE`). Android does not report back whether the user completed uninstall, so the assistant says it is asking for confirmation rather than claiming removal.
- System apps (including preloaded/updated system apps) are rejected by the uninstall verification.
- Settings actions only open supported `Settings.ACTION_*` screens. The assistant cannot toggle Wi-Fi/Bluetooth/NFC/airplane mode directly, and some OEMs may not provide a particular settings activity (friendly error returned).
- Contact lookups and installed-app names are resolved on-device only; they are never uploaded to the AI provider.
- Future modules (Calendar, Email, WhatsApp, Navigation, Music, Files, Smart Home, third-party apps) are supported by the registry/permission framework but not implemented in Phase 5.

---

## 8. Regression confirmation

- Existing task, auth, dashboard, reminder, alarm, onboarding, settings, assistant profile, and wake-word/voice flows were untouched or extended backwards-compatibly.
- All existing Flutter tests and all existing Python voice-service tests still pass; Node unit tests pass.
- No existing APIs or database models were replaced.
- Flutter analyze shows no new warnings/errors (only the 3 pre-existing info lints).

Ready for review/approval before any next phase.
