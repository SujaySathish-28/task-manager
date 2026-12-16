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
    main.dart                 Dependency wiring (Provider) and bootstrap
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

State uses `provider` with small `ChangeNotifier` controllers. There is no hidden persistence layer: session restore calls `GET /api/auth/me`, and every task/dashboard/profile read goes through the existing Express API.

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
