# Taskflow

A full-stack MERN Task Manager with cookie-based authentication, independent scheduled tasks and To-Do Lists, a real-data dashboard, a general AI voice assistant powered by ElevenLabs speech with an OpenAI-compatible LLM, and a Flutter Android companion with synced tasks and assistant personalization.

## 📲 Download the Android app (no emulator needed)

**[Download Taskflow Mobile APK (arm64, v1.0.2) →](https://github.com/SujaySathish-28/task-manager/releases/download/mobile-v1.0.2/Taskflow-Mobile.apk)**

Open the link on your Android phone, download the APK, and allow installing from unknown apps when prompted. The voice assistant and its models run fully on-device: tap **Continue offline** on the sign-in screen, then download the local models once from the **Assistant** screen (or let **Talk now** fetch them on first use). No voice server or cloud API is used.

The task backend is optional. To sync tasks and reminders, start `server` and either sign in or enter your computer's LAN URL in the app's **Server** settings:

1. Start the backend on your computer: `cd server && npm run dev`.
2. Connect your phone and computer to the same Wi-Fi/hotspot.
3. If your computer's IP is different from `http://10.55.3.75:5000/api`, tap the **Server** button on the sign-in screen and enter `http://<your-computer-ip>:5000/api`.

A stable mobile-internet connection alone is not enough for a LAN server: the phone must be able to reach the computer running `server`, or you must enter a deployed HTTPS backend URL in the app's **Server** settings.

## Structure

```text
task-manager/
  client/
    src/components/   Reusable layout, loading, and error UI
    src/pages/         Route-level screens
    src/context/       Shared authentication state
    src/hooks/         Speech recognition, voice recording, and UI hooks
    src/services/      Axios, auth, account, task, To-Do, dashboard, and voice clients
    src/utilities/     Frontend helpers
  server/
    config/            Environment and database setup
    controllers/       Request handlers
    middleware/        Error, auth, CSRF, and request middleware
    models/            User, Session, Task, To-Do, AssistantProfile, and VoiceCommand models
    routes/            Auth, dashboard, task, To-Do, assistant profile, and voice routes
    services/          Sessions, accounts, assistant profiles, and validated voice command execution
    utilities/         Backend validation, response, and timezone helpers
  voice-service/
    app/                FastAPI service entrypoint
    requirements.txt    Pinned Python dependencies
  mobile/
    lib/core/           Config, models, API client, secure storage, theme, widgets
    lib/features/       Auth, onboarding, dashboard, tasks, assistant, settings, home
    test/               Flutter unit, controller, and widget tests
    README.md           Android setup, API contracts, and mobile limitations
  WAKEWORD_SUMMARY.md   openWakeWord wake word: assets, licensing, tests, device checklist
```

## Install and configure

From the project root:

```powershell
cd server
Copy-Item .env.example .env
npm install
cd ../client
Copy-Item .env.example .env
npm install
cd ../voice-service
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r requirements.txt
Copy-Item .env.example .env
```

Update `server/.env` with your MongoDB connection string. For local MongoDB, `mongodb://127.0.0.1:27017/task-manager` works. For MongoDB Atlas, replace `MONGODB_URI` with the SRV connection string and allow your development IP in Atlas Network Access. Use a long random `AUTH_SECRET`. For a cross-site HTTPS deployment, set `COOKIE_SAME_SITE=none`, `NODE_ENV=production`, and serve both frontend and API over HTTPS. Never commit either `.env` file.

The Android app needs Flutter 3.50+, JDK 17, and Android SDK platform 37. It has no `.env` file; the API URL is supplied with `--dart-define` at build time. “Hey Jarvis” wake-word detection runs fully on-device through bundled openWakeWord models and needs no access key, download, or training. See [mobile/README.md](mobile/README.md) and [WAKEWORD_SUMMARY.md](WAKEWORD_SUMMARY.md).

## Run locally

Use three terminals:

```powershell
# terminal 1 - Express API
cd server
npm run dev
```

```powershell
# terminal 2 - React client
cd client
npm run dev
```

```powershell
# terminal 3 - FastAPI voice gateway
npm run dev:voice
```

Open `http://localhost:5173`. Verify the API at `http://localhost:5000/api/health`; it should return HTTP 200 JSON with `status: "ok"`. The client API base URL is controlled by `client/.env` using `VITE_API_URL`.

To run the Android app (emulator):

```powershell
cd mobile
flutter pub get
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:5000/api
```

For a physical device, replace `10.0.2.2` with the development machine's LAN address, or change the server URL from the **Server** button on the sign-in screen. Debug builds allow local HTTP; release builds require HTTPS. See [mobile/README.md](mobile/README.md) for device, NDK, and build details.

The client proxies `/voice-service` to `http://127.0.0.1:8001` in development, so browser cookies and CSRF checks work without cross-origin configuration. On this laptop port 8000 is used by Docker Desktop, which is why the voice service defaults to 8001.

For production server startup, run `npm start` inside `server`. Build the frontend with `npm run build` inside `client` and preview it with `npm run preview`.

## Voice service setup

```powershell
cd voice-service
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r requirements.txt
Copy-Item .env.example .env
python -m uvicorn app.main:app --reload --port 8001
```

Check `http://localhost:8001/health` or the proxied `http://localhost:5173/voice-service/health`. On macOS/Linux, activate with `source .venv/bin/activate`. The FastAPI service must not receive MongoDB credentials or modify application data directly. If port 8001 is also busy, change the port in both the run command and the Vite proxy target.

The React assistant is a general chat page. Type a message or record a clip; audio is transcribed by ElevenLabs and the turn is sent to FastAPI's `/voice/chat` endpoint. The backend sends the conversation to a configured OpenAI-compatible LLM (Groq by default) with an allowlisted set of task and To-Do tools. Task changes are executed through the authenticated Express API, and destructive actions (deleting a task, list, or item) return a one-time confirmation token instead of running immediately. Replies are spoken with ElevenLabs text-to-speech, falling back to the browser voice when ElevenLabs is unavailable or muted.

To enable the assistant, set these in `voice-service/.env`:

```env
LLM_PROVIDER=groq
LLM_API_URL=https://api.groq.com/openai/v1/chat/completions
LLM_MODEL=openai/gpt-oss-120b
LLM_API_KEY=<your-groq-key>
STT_PROVIDER=elevenlabs
TTS_PROVIDER=elevenlabs
ELEVENLABS_API_KEY=<your-elevenlabs-key>
ELEVENLABS_VOICE_ID=JBFqnCBsd6RMkjVDRZzb
```

The keys stay in Python and never enter the frontend bundle. Without `LLM_API_KEY` the page reports that the AI provider is not configured and `/voice/chat` returns HTTP 503; there is no rule-based fallback for general conversation. Never send provider keys through chat or commit them.

## Deployment configuration

Backend production variables:

```env
NODE_ENV=production
PORT=5000
MONGODB_URI=mongodb+srv://<user>:<password>@<cluster>/<database>?retryWrites=true&w=majority
CLIENT_URL=https://your-frontend.example.com
AUTH_SECRET=<at-least-32-character-random-secret>
COOKIE_SAME_SITE=none
SESSION_DAYS=7
AI_PROVIDER=
AI_API_KEY=
AI_API_URL=
AI_MODEL=
```

Frontend production variable:

```env
VITE_API_URL=https://your-api.example.com/api
VITE_VOICE_API_URL=/voice-service
```

Set `CLIENT_URL` to the exact frontend origin. `COOKIE_SAME_SITE=none` requires HTTPS and is appropriate when frontend and API are on different sites; local development uses `lax`. Never place `AUTH_SECRET`, `AI_API_KEY`, or MongoDB credentials in the client environment. Use a platform secret manager. Configure MongoDB Atlas Network Access for the backend’s outbound IP and create a least-privilege database user.

For deployment, build `client` with `npm run build` and serve its `dist` directory from a static host such as Azure Static Web Apps, Vercel, or Netlify. Deploy `server` as a Node service such as Azure App Service, Render, or Railway with `npm start`. Deploy `voice-service` with `uvicorn app.main:app --host 0.0.0.0 --port 8001` and reverse-proxy the frontend origin’s `/voice-service/*` path to it, stripping the `/voice-service` prefix. Keeping the voice service same-origin is required for the forwarded session cookies and CSRF header to work reliably. Terminate TLS at the platform, forward HTTPS traffic, and ensure the API’s `CLIENT_URL`, cookie settings, and frontend `VITE_API_URL`/`VITE_VOICE_API_URL` match the deployed origins. The API health check is `GET /api/health`; the voice health check is `GET /health` behind the proxy.

## Authentication API

All responses use `{ success, data, error, message }`. Browser requests use an HttpOnly `tm_session` cookie. The readable `tm_csrf` cookie is paired with the `X-CSRF-Token` header for state-changing requests; the React Axios client handles this automatically. Sessions are stored server-side and logout deletes the session record.

```http
GET  /api/auth/csrf
POST /api/auth/signup
POST /api/auth/login
POST /api/auth/mobile/signup
POST /api/auth/mobile/login
POST /api/auth/mobile/logout
GET  /api/auth/me
POST /api/auth/logout
```

Example signup and login payloads:

```json
{
  "name": "Ada Lovelace",
  "email": "ada@example.com",
  "password": "StrongPass123",
  "confirmPassword": "StrongPass123"
}
```

```json
{
  "email": "ada@example.com",
  "password": "StrongPass123"
}
```

Call `GET /api/auth/csrf` first for non-browser clients, retain both response cookies, and send the `tm_csrf` value as `X-CSRF-Token` on signup, login, and logout. The `/api/auth/me` endpoint derives identity exclusively from the verified session cookie.

The mobile endpoints return `{ user, token, tokenType: "Bearer", expiresAt }`. The opaque token is stored server-side in the existing `Session` collection and sent as `Authorization: Bearer <token>`. Auth middleware accepts either that header or the web cookie; CSRF validation is skipped only for bearer-token requests. Mobile logout deletes the session record. The Android app keeps the token in Keystore-backed secure storage and clears it on logout, 401, or failed restore.

## Assistant profile API

```http
GET   /api/assistant/profile
PATCH /api/assistant/profile
```

The protected assistant profile stores `displayName`, `wakeWordProfile` (currently only `jarvis`, which maps to the bundled “Hey Jarvis” model; legacy values are migrated), `voiceEnabled`, `voiceRepliesEnabled`, `voiceLanguage`, `notificationPreferences`, and `onboardingCompleted`. A display name is only a label; it never changes the spoken wake word. Profiles are created on first read with default values and are deleted with the owning account.

## To-Do Lists API

To-Do lists are a separate module and collection from scheduled tasks. Items never receive or require a due date and are not converted into `Task` documents. Every list and item request is scoped to the authenticated session owner.

```http
GET    /api/todolists
POST   /api/todolists
GET    /api/todolists/:id
PATCH  /api/todolists/:id
DELETE /api/todolists/:id

POST   /api/todolists/:listId/items
PATCH  /api/todolists/:listId/items/:itemId
DELETE /api/todolists/:listId/items/:itemId
```

List detail responses include `items` and `{ completed, total }` progress. Deleting a list deletes only its owned items. The React module lives at `/todo-lists` and `/todo-lists/:id`; scheduled tasks remain at `/tasks` and continue using `/api/tasks`.

## Dashboard and routing

Authenticated application routes are rendered inside the shared responsive layout:

```text
/                  Dashboard and live summary
/tasks             Scheduled task management
/todo-lists        To-Do list overview
/todo-lists/:id    Independent checklist items
/voice-assistant   AI assistant chat with voice input, confirmations, and spoken replies
/settings          Authenticated profile settings
```

The dashboard fetches `GET /api/dashboard`, a protected summary that returns task totals by status, today’s scheduled tasks, upcoming tasks, recently created tasks, and To-Do list progress. Dates are formatted in the browser’s local timezone. Loading skeletons, retryable errors, empty states, profile/logout controls, notifications, and responsive mobile navigation are handled by the shared UI shell. The Android app mirrors the dashboard and scheduled-task experience through the same protected API.

## Scheduled task API

```http
GET    /api/tasks?status=Pending&priority=High&search=study&dateFrom=2026-10-10&dateTo=2026-10-12
POST   /api/tasks
GET    /api/tasks/:id
PATCH  /api/tasks/:id
DELETE /api/tasks/:id
```

Task writes require the authenticated session and CSRF header. Every query includes the authenticated `userId`; IDs, enums, dates, title length, and request bodies are validated server-side. The Android app calls these same endpoints with bearer auth; its list view loads up to the first 100 matching tasks.

## AI assistant

The protected `/voice-assistant` route is a conversational chat page. Typed messages go through the same assistant turn as voice. The page keeps short conversation history, shows the detected transcript, auto-speaks replies (with mute and stop controls), offers suggestion prompts, and renders a confirmation card before any destructive change runs. **Start conversation** requests the microphone once and then stays hands-free: continuous voice activity detection keeps a 400 ms pre-roll, automatically sends the turn after 800 ms of silence, speaks the reply, and keeps listening. Speaking while the assistant is talking stops playback and starts a new turn, so there is no record or send button to press. The loop pauses while a confirmation is pending and resumes after it is confirmed or cancelled; **Stop conversation** and muting end it immediately. Headphones are recommended so speaker echo does not trigger an interruption.

```http
POST /voice/chat          JSON { transcript, history, timezone, language } or multipart file
POST /voice/chat/confirm  JSON { id }
POST /voice/transcribe    Multipart audio-only transcription
POST /voice/speak         ElevenLabs text-to-speech
POST /voice/command       Legacy command-preview endpoint kept for compatibility
```

The assistant exposes only allowlisted tools for tasks (`list`, `create`, `update`, `complete`, `delete`) and To-Do lists/items (`list`, `create`, `rename`, `delete`, `add item`, `update item`, `complete item`, `delete item`). The model supplies human titles and list names, never database IDs; FastAPI resolves them through the session-authenticated Express API. Delete operations create a pending confirmation that expires after five minutes and can be used once. Provider calls have a timeout and retry policy, and the reply is trimmed for speech. Requests are rate-limited by Express and FastAPI, and the browser never receives a provider key.

### Microphone troubleshooting

Microphone permission belongs to the exact browser origin. Use one origin consistently, preferably `http://localhost:5173`, and do not switch between it and `http://127.0.0.1:5173` without granting permission separately. When the browser shows a native permission prompt, choose **Allow** or **Block**; the page cannot dismiss that native prompt with JavaScript. If the prompt is hidden, close it or use the address-bar site settings to set **Microphone: Allow**, then reload the voice page.

## Automated testing

The server test suite uses Node’s built-in test runner. Unit tests do not touch MongoDB. Integration tests use `TEST_MONGODB_URI` or the isolated local database `task-manager-test`; they create unique users and clean their generated records.

```powershell
cd server
npm run test:unit
$env:TEST_MONGODB_URI="mongodb://127.0.0.1:27017/task-manager-test"
npm run test:integration
cd ../client
npm run lint
npm run build
cd ../mobile
flutter analyze
flutter test
flutter build apk --debug
```

The integration suite covers authentication, mobile bearer sessions, assistant profiles, password hashing, protected routes, dashboard access, task CRUD, To-Do CRUD and ownership, cascade deletion, voice preview/execution, and invalid voice actions. Do not point `TEST_MONGODB_URI` at production.

The Flutter suite has 40 passing tests covering auth/session, tasks and filters, model parsing, login validation, task tiles, device actions, and the wake-word controller. `flutter build apk --debug` produces `mobile/build/app/outputs/flutter-apk/app-debug.apk` and packages the openWakeWord assets plus ONNX Runtime; a debug APK has been built successfully but has not yet been exercised on a physical device or emulator.

FastAPI assistant settings are `LLM_PROVIDER`, `LLM_API_KEY`, `LLM_API_URL`, `LLM_MODEL`, `ASSISTANT_HISTORY_LIMIT`, `ASSISTANT_TOOL_ROUNDS`, `ASSISTANT_REPLY_MAX_CHARS`, and `ASSISTANT_PENDING_TTL_SECONDS` in `voice-service/.env`. The browser never receives the key. With no provider configured, the general assistant reports that it is unconfigured; the legacy `/voice/command` route still uses its finite deterministic parser. The assistant can return conversational replies, but only allowlisted task/To-Do tools are sent to Express. Provider output is validated against the Python schemas, and all execution is scoped through the authenticated Express session.

## Foundation checklist

- [ ] MongoDB is running or Atlas access is configured.
- [ ] `server/.env` and `client/.env` exist locally and are ignored by Git.
- [ ] `npm run dev` starts the API on port 5000.
- [ ] `GET /api/health` returns HTTP 200.
- [ ] `npm run dev` starts Vite on port 5173.
- [ ] The overview dashboard renders at `/`.
- [ ] An unknown frontend route renders the not-found page.
- [ ] `npm run build` completes in `client`.
- [ ] Signup validates fields and redirects to login with success feedback.
- [ ] Duplicate signup returns HTTP 409.
- [ ] Invalid credentials return HTTP 401.
- [ ] Login sets an HttpOnly session cookie and redirects to the dashboard.
- [ ] Refreshing the dashboard keeps the authenticated session.
- [ ] Logout invalidates the session and protected routes redirect to login.
- [ ] To-Do lists can be created, renamed, opened, and deleted independently.
- [ ] To-Do items can be added, edited, completed, reopened, and deleted.
- [ ] Empty-list progress is `0/0` and has a useful empty state.
- [ ] Invalid IDs return HTTP 400 and cross-user access returns HTTP 404.
- [ ] Deleting a list removes its items without changing scheduled tasks.
- [ ] `voice-service/.env` contains `LLM_API_KEY` and `ELEVENLABS_API_KEY` for the general assistant.
- [ ] `Start conversation` begins a hands-free loop and requires no per-message record/send clicks.
- [ ] Speaking while the assistant is replying interrupts playback and starts a new turn.
- [ ] Deleting a task, list, or item from the assistant shows a confirmation card before it runs.
- [ ] `mobile` starts with `--dart-define=API_BASE_URL=http://10.0.2.2:5000/api`.
- [ ] Mobile signup/login persists after restarting the app.
- [ ] Mobile dashboard, task create/edit/complete/delete, onboarding, and settings work against the local API.
- [ ] `flutter analyze`, `flutter test`, and `flutter build apk --debug` pass in `mobile`.

## Security controls

- Passwords use bcrypt hashes and are excluded from serialized user responses.
- Session tokens use server-side records and HttpOnly cookies; CSRF headers protect state-changing requests.
- The Android app stores its opaque bearer token in Keystore-backed secure storage, sends it only to the Taskflow API, and clears it on logout or 401. Mobile CSRF is skipped only for bearer-authenticated requests.
- Production requires a long `AUTH_SECRET` and HTTPS for cross-site cookies and Android release builds.
- Helmet headers, 32 KB JSON request limits, API/auth/voice rate limits, and strict validation are enabled.
- Task, list, item, dashboard, and voice queries are scoped to the authenticated session user.
- AI output is parsed as JSON and validated against an allowlist; it cannot submit database queries or arbitrary code.
- Application logs do not print passwords, cookies, API keys, or request bodies.

## Known limitations

- ElevenLabs speech-to-text and text-to-speech require valid API keys and network access; without them the assistant page shows a configuration warning.
- The legacy rule parser intentionally supports a finite command grammar and is only used by `/voice/command`; the chat page requires an LLM provider.
- Recorded audio is transcribed remotely by ElevenLabs, so voice turns depend on provider latency. Typed messages use the same assistant flow without audio.
- Hands-free mode uses browser-side voice activity detection rather than a full-duplex streaming provider. Each turn starts after 800 ms of silence, and speaker echo can occasionally interrupt playback; headphones give the most reliable experience.
- The Android app implements mobile auth, tasks, assistant voice turns, device actions, and on-device “Hey Jarvis” detection, but has had no on-device runtime testing yet (wake accuracy, microphone handoff, foreground-service behavior, and battery use are unverified). It still lacks To-Do lists, offline cache, and production signing, and fetches at most the first 100 matching tasks. See [mobile/README.md](mobile/README.md) and [WAKEWORD_SUMMARY.md](WAKEWORD_SUMMARY.md).
