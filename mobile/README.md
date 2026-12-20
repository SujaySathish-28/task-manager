# Taskflow Mobile

The Android companion to Taskflow, built with Flutter. It provides the existing Taskflow account and task data, a responsive dashboard and task manager, assistant onboarding/personalization, voice conversations, allowlisted device actions, alarms/reminders, and settings.

Wake-word detection uses bundled openWakeWord models for **“Hey Jarvis”** and runs fully on-device. It needs no access key, download, or training, and audio never leaves the phone. Listening is off until the user enables it from the Assistant screen. See [WAKEWORD_SUMMARY.md](../WAKEWORD_SUMMARY.md).

## Included

- Mobile login and signup against the existing Express/MongoDB backend.
- Session tokens stored with Android Keystore-backed `flutter_secure_storage`.
- Onboarding for assistant display name, wake-word profile, voice defaults, notification preferences, and microphone permission.
- Dashboard with real `GET /api/dashboard` data: status counts, today, upcoming, and recently added tasks.
- Task list with search, status/priority filters, create, edit, complete/reopen, and delete.
- Responsive shell: bottom navigation on phones, navigation rail on wider screens.
- Assistant screen with push-to-talk, continuous “Hey Jarvis” listening, typed chat, confirmations, contact/app/device actions, and on-device model status.
- Settings for assistant identity, voice/notification preferences, permissions, sign-out, and version info.
- Light and dark themes.

## Not yet included

- Custom or non-English wake words (only the bundled “Hey Jarvis” openWakeWord model ships).
- Daily summaries and general push notifications beyond assistant status.
- To-Do lists on mobile (the web app still has them).
- User profile editing, password changes, or account deletion.
- Offline cache or full task pagination beyond the first 100 results.
- A signed production release build.

## Architecture

```text
mobile/
  lib/
    main.dart                 Dependency wiring (Provider) and bootstrap;
                            wires LocalModelManager, offline repos, VoiceAssistantController
    app.dart                  MaterialApp + themes
    app_gate.dart             Auth/profile gate and auth-flow switching
    core/
      config/                 API base URL and app constants
      errors/                 User-safe ApiException
      models/                 User, TaskItem, AssistantProfile, dashboard models
      network/                ApiClient, response parsing, 401 handling
      storage/                Secure token store
      theme/                  Light/dark Material 3 theme
      utils/                  Date formatting, device timezone, wake words
      widgets/                Shared UI (orb, backdrop, states, permission tile)
    features/
      auth/                   Auth repository, controller, login/signup screens
      onboarding/             Assistant repository/controller and 3-step setup
      dashboard/              Dashboard repository and screen
      tasks/                  Task repository/controller, list, editor, tile
      assistant/              Voice assistant screen, controller, and device actions
      settings/               Synced assistant settings and sign-out
      home/                   Responsive navigation shell
      splash/                 Boot/profile loading screen
  test/                       Unit, controller, and widget tests
  android/                    Android host project
```

State uses `provider` with small `ChangeNotifier` controllers. Session restore calls `GET /api/auth/me`, and dashboard/profile reads go through the existing Express API. Tasks and reminders use local-first repositories that cache data in app-private JSON storage (`offline/offline_cache.json`), keep working without a connection, and queue mutations for replay when the server is reachable again. Alarms are stored locally on the device.

## Offline Tasks, Reminders, and Alarms

- Tasks, reminders, and alarms can be created, edited, completed, toggled, and deleted without a network or backend connection.
- Offline mutations are persisted immediately and replayed through `OfflineSyncService` when connectivity returns; local ids are rewritten to server ids after sync.
- Every reminder and task schedules local notifications **15 minutes and 5 minutes before** its due/remind time (reminders also notify at the reminder time). Recurring reminders schedule their upcoming occurrences.
- Alarms use a dedicated alarm notification channel with alarm audio attributes and full-screen intent support, request notification/exact-alarm/full-screen permissions when saved, and support dismiss and 5-minute snooze actions.
- Creating tasks, reminders, or alarms with the **local voice assistant** remains unavailable offline; the assistant keeps its honest refusal and continues to handle device actions such as opening apps/settings and calling contacts.

## Offline-First AI Voice Assistant

This section documents the on-device voice pipeline converted in this task. All models are **local-only**; no cloud keys or external downloads are required beyond what the app installs on first use.

### Pipeline Overview

```
Wake Word (openWakeWord Hey Jarvis)
       ↓
Microphone → Silero VAD (endpointing + speech/noise filtering)
       ↓
Whisper tiny.en int8 (STT) → Text transcript
       ↓
llama.cpp (GGUF Qwen2.5-0.5B-Instruct-Q4_K_M) → Intent parsing + action
       ↓
Piper TTS en_US-amy-low int8 → Audio playback
       ↓
Device actions (open app, call, Todo, Tasks, settings)
```

### Model Specifications

| Model | ID | Size (Archive/Extracted) | Location | Status |
|-------|----|--------------------------|----------|--------|
| **Wake word** | `wakeWord` | Bundled asset | Android native service | Ready (compiled into service) |
| **Voice activity detection** | `vad` | 643 KB (`silero_vad.onnx`) | [https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx) | `getApplicationSupportDirectory()/local_models/` | Ready on install |
| **Speech recognition** | `whisper` | 118 MB archive → 104 MB extracted (`sherpa-onnx-whisper-tiny.en`) | [https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-tiny.en.tar.bz2](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-tiny.en.tar.bz2) | `getApplicationSupportDirectory()/local_models/` | Download on demand (SHA-256 verified) |
| **Speech synthesis** | `piper` | 21 MB archive → 18.7 MB model + lexicon/tokens (`vits-piper-en_US-amy-low-int8`) | [https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-amy-low-int8.tar.bz2](https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-amy-low-int8.tar.bz2) | `getApplicationSupportDirectory()/local_models/` | Download on demand (SHA-256 verified) |
| **Language model** | `llm` | 398 MB GGUF (`Qwen2.5-0.5B-Instruct-Q4_K_M.gguf`) | [https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/Qwen2.5-0.5B-Instruct-Q4_K_M.gguf](https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/Qwen2.5-0.5B-Instruct-Q4_K_M.gguf) | `getApplicationSupportDirectory()/local_models/` | Download on demand (SHA-256 verified) |

**Total installed size**: ~530 MB for all downloadable models (wake word is bundled).

### Model Management

- `LocalModelManager` tracks install state for each model (`LocalModelState` / `LocalModelInstallStatus`)
- Models are verified by SHA-256 on first download into `getApplicationSupportDirectory()/local_models/`
- `LocalModelManager.filePath(id, relativePath)` returns the app-private path
- `LocalModelManager.isReady(id)` checks if a model is ready for use
- `LocalModelManager.specs` lists all model specs from `local_model_manifest.dart`

### Kotlin Integration

- `AssistantService` (Android native service) owns: microphone, wake word detection, playback
- `LocalAudioCapture.kt` provides WAV capture with endpointing (VAD)
- Contract: Dart → Kotlin via method channel (wake, capture, play, state)
- `AssistantService` handles the wake word → VAD → Whisper STT → LLM → TTS pipeline at the native level

### Flutter Frontend

- `VoiceAssistantController` owns: conversation state machine, phase management, action router, local pipeline state
- `VoiceAssistantPhase`: `off` → `starting` → `listening` → `capturing` → `thinking` → `speaking` → `waitingForFollowUp` → `error`
- `AssistantScreen`: UI (orb icon, status chip, push-to-talk, typed chat, confirmations)
- Action engine maps LLM JSON output → `PendingDeviceAction` / `PendingVoiceConfirmation`
- The production app wires `OnDeviceVoiceApi`, a fail-closed no-network stub, so the assistant can never fall back to the legacy cloud voice service
- `VoiceAssistantController` uses local inference whenever `LocalModelManager` is configured; in the production app it is always configured

### Backend (Unchanged)

- FastAPI + MongoDB for user data, tasks, reminders
- Voice service (FastAPI) unchanged; the mobile client no longer calls it for assistant chat or speech

### Build & Deployment

- **Debug APK**: `flutter build apk --debug --target-platform android-arm64 --split-per-abi` — includes openWakeWord ONNX assets and ONNX Runtime
- **Release**: ABI splits will be smaller; models stay outside APK, downloaded on demand
- **Android config**: compileSdk 37, JVM 17, desugaring 2.1.4, `onnxruntime-android:1.28.0`
- **Model paths**: `getApplicationSupportDirectory()/local_models/` (app-private)
- **Version**: 1.0.3+4

### Known Status

- ✅ `flutter analyze --no-pub`: **0 errors**
- ✅ `flutter test --no-pub`: **80/80 pass** (includes offline repository persistence/sync, notification id, on-device controller, and fail-closed voice API tests)
- ✅ **On-device verification** — On the connected arm64 phone, Whisper, Piper, and the GGUF LLM downloaded and verified on first use; typed and spoken commands were transcribed locally, answered by the local LLM, spoken by local Piper TTS, and device actions (open app, open Wi-Fi settings, call contact) executed. Calling a contact resolves it locally, asks for confirmation and phone permission, then opens the dialer and places the call.
- ⚠️ **Offline assistant limits** — The local assistant handles device actions (open app, open system setting, find/call contact, uninstall app). Task, reminder, alarm, and to-do creation through the voice assistant remain unavailable offline and the assistant is prompted to say so; use the Tasks, Reminders, and Alarms screens for full offline management.
- ⚠️ **16 KB page support** — wake-word ONNX Runtime classes now use the 1.28.0 AAR and its 16 KB-aligned JNI libraries, fixing wake-word startup failures on Android 15/16 devices with 16 KB pages. Native init errors are surfaced as an actionable message instead of leaving the service stuck.
- ⚠️ **ONNX Runtime JNI workaround** — `onnxruntime-android` 1.28.0's 16 KB-aligned `libonnxruntime4j_jni.so` is patched in `android/app/src/main/jniLibs/<abi>/` to require symbol version `VERS_1.28.2` so it resolves against sherpa_onnx's bundled `libonnxruntime.so`. Both the ELF version-need name and its matching GNU version hash (`vna_hash` in `.gnu.version_r`) must be updated: 1.28.2 defines `VERS_1.28.2` with hash `0x027bfe82`, whereas the unpatched 1.28.0 JNI libraries carried `VERS_1.28.0`'s hash (`0x027bfe80`), which made `OrtGetApiBase` fail to resolve at runtime with `UnsatisfiedLinkError`. All four ABIs are patched (`vna_hash = 0x027bfe82`; ELF64 for arm64-v8a/x86_64, ELF32 for armeabi-v7a/x86). Using the 1.28.0 JNI libraries avoids 4 KB-alignment load failures on 16 KB-page Android 15/16 devices. See `android/app/build.gradle.kts`.
- ✅ **Voice turn handoff fix (1.0.3)** — Android emits the `transcribing` state before the `audioCaptured` event during a voice turn. The Flutter controller previously treated the resulting `thinking` phase as "another turn is already running" and discarded the captured audio, so spoken commands never reached local Whisper and the native turn timed out. Spoken and wake-word turns now process the new capture, while typed-command mid-turn collisions remain guarded.
- ✅ **Release R8 keep rules (1.0.3)** — `android/app/proguard-rules.pro` keeps `ai.onnxruntime.**` from being renamed/stripped by R8. The ONNX Runtime JNI bridge resolves classes such as `TensorInfo` by name, so without this rule minified release builds aborted on the first wake-word inference (`java_class == null` in `convertToTensorInfo`).

### Troubleshooting

- **Network error on emulator**: verify the API is running on port 5000, base URL `http://10.0.2.2:5000/api`
- **Network error on physical phone**: tap **Server** button on sign-in screen, enter LAN address (e.g. `http://192.168.1.20:5000/api`)
- **Session expired on every launch**: API session may have expired (`SESSION_DAYS`) or token cleared; sign in again
- **Build fails asking for NDK 28.2.13676358**: install with `flutter doctor --android-sdk`
- **Build fails asking for Android SDK 37**: install platform 37, keep `compileSdk = 37` in `android/app/build.gradle.kts`
- **Gradle daemon disappears/OOM**: keep tuned memory values in `android/gradle.properties`, close memory-heavy apps, avoid raising `-Xmx` beyond available RAM

See the root [README](../README.md) for backend, web, voice-service, and deployment details.

## Backend integration

The mobile app reuses the existing backend and database. Two additive capabilities were added for it without changing browser behavior:

### Bearer mobile sessions

```http
POST /api/auth/mobile/signup
POST /api/auth/mobile/login
POST /api/auth/mobile/logout
GET  /api/auth/me
```

Login/signup return `{ user, token, tokenType: "Bearer", expiresAt }` inside the standard `{ success, data }` envelope. The opaque session token is stored server-side in the existing `Session` collection and sent by the app as:

```http
Authorization: Bearer <token>
```

`authMiddleware` accepts either the existing `tm_session` cookie or a bearer token. CSRF checks are skipped only for bearer-token requests; cookie-based browser requests still require `tm_csrf` + `X-CSRF-Token`. Signing out via the mobile endpoint deletes the session record. The app clears its secure token on logout, 401, or failed session restore.

### Assistant profile

```http
GET   /api/assistant/profile
PATCH /api/assistant/profile
```

The protected profile is one document per user (`AssistantProfile`). Fields:

- `displayName` — free-form label, 2–40 characters.
- `wakeWordProfile` — currently only `jarvis` (the bundled openWakeWord “Hey Jarvis” model); legacy values such as `magnus` are migrated to `jarvis`.
- `voiceEnabled`, `voiceRepliesEnabled`, `voiceLanguage`.
- `notificationPreferences` — `taskReminders`, `alarms`, `todoNudges`, `dailySummary`.
- `onboardingCompleted`.

A display name is only a label. The spoken wake word must have a matching detection model, so renaming the assistant (for example to “Orion”) never changes `wakeWordProfile`. The onboarding UI and API keep this distinction explicit.

## Local setup

Prerequisites:

- Flutter 3.50+ (Dart 3.14+).
- Android SDK with platform 37 (required by `permission_handler` 13), build-tools, and NDK `28.2.13676358`.
- JDK 17 (Temurin is fine).
- The Express API and MongoDB running from the repository root.

Start the backend from the repo root:

```powershell
cd server
npm run dev
```

Run the app from `mobile/`. The API URL is a build-time dart define; no `.env` file or secret ships with the app:

```powershell
flutter pub get
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:5000/api
```

`10.0.2.2` is the host machine from the Android emulator. For a physical device, use the development machine's LAN address, for example:

```powershell
flutter run --dart-define=API_BASE_URL=http://192.168.1.20:5000/api
```

You can also change the API URL inside the app from the **Server** button on the sign-in screen. That override is saved on the device. A physical phone must be able to reach the computer running `server` (same Wi-Fi/hotspot or a deployed HTTPS backend); mobile internet alone cannot reach a server bound to your laptop.

Ensure the phone and computer are on the same network and the firewall allows port 5000. Debug builds allow cleartext HTTP through `android/app/src/debug/AndroidManifest.xml`. Release builds must use an HTTPS endpoint; cleartext is not enabled in the main manifest.

If the pinned NDK is missing, install it with the current Android CLI:

```powershell
android sdk install "ndk/28.2.13676358"
```

`android/app/build.gradle.kts` pins `compileSdk = 37`. `android/gradle.properties` uses a 3 GB Gradle heap and a 1.5 GB Kotlin daemon heap so builds complete on 8 GB development machines.

## Verification

From `mobile/`:

```powershell
flutter analyze
flutter test
flutter build apk --debug
```

Current verification status:

- `flutter analyze --no-fatal-infos` — no errors/warnings; three pre-existing info lints in alarms/reminders screens.
- `flutter test` — 40 tests pass (auth/session, task controller, model parsing, login widget, task tile, device actions, wake-word controller).
- `flutter build apk --debug` — succeeds; artifact at `build/app/outputs/flutter-apk/app-debug.apk`. The debug APK bundles all three ABIs, the openWakeWord ONNX assets, and ONNX Runtime (~216 MB); release ABI splits will be smaller.
- Voice service — 90/90 pytest tests pass. Backend unit tests — 23/23 pass.
- Backend integration suite still requires local MongoDB. Wake-word detection, microphone handoff, and foreground-service behavior have not yet been exercised on a physical device or emulator.

Backend commands, from the repo root:

```powershell
npm run test:unit --prefix server
$env:TEST_MONGODB_URI="mongodb://127.0.0.1:27017/task-manager-test"
npm run test:integration --prefix server
```

## Security notes

- The mobile session token lives only in Android secure storage and an in-memory controller; it is never logged or written to SharedPreferences.
- The mobile app uses no wake-word access key and no provider keys. Wake-word models are bundled assets; the app talks only to the existing authenticated Express API and the voice-service.
- A 401 on a token-bearing request clears the local session and returns the user to sign-in.
- Cookie/CSRF protections for the web client are unchanged; CSRF is bypassed only when a valid bearer token is used.
- Debug builds permit cleartext HTTP for local development only. Production must use HTTPS.

## Troubleshooting

- **Network error on the emulator:** verify the API is running on port 5000 and the base URL is `http://10.0.2.2:5000/api`.
- **Network error on a physical phone:** tap the **Server** button on the sign-in screen and enter the computer's LAN address (for example `http://192.168.1.20:5000/api`), or rebuild with `--dart-define=API_BASE_URL=http://192.168.1.20:5000/api`. Keep the API running, connect both devices to the same Wi-Fi/hotspot, check the Windows firewall, and do not use `10.0.2.2` or `127.0.0.1` on a real phone.
- **Session expired on every launch:** the API session may have expired (`SESSION_DAYS`) or the token was cleared; sign in again.
- **Build fails asking for NDK 28.2.13676358:** install it with the command above.
- **Build fails asking for Android SDK 37:** install platform 37 and keep `compileSdk = 37` in `android/app/build.gradle.kts`.
- **Gradle daemon disappears/OOM:** keep the tuned memory values in `android/gradle.properties`, close memory-heavy apps, and avoid raising `-Xmx` beyond available RAM.

See the root [README](../README.md) for backend, web, voice-service, and deployment details.
