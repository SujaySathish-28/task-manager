# Taskflow

A full-stack MERN Task Manager with cookie-based authentication, independent scheduled tasks and To-Do Lists, a real-data dashboard, and server-validated voice commands with browser speech recognition.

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
    middleware/        Error and request middleware
    models/            User, Session, Task, To-Do, and VoiceCommand models
    routes/            Auth, dashboard, task, To-Do, and voice routes
    services/          Sessions, accounts, and validated voice command execution
    utilities/         Backend validation, response, and timezone helpers
  voice-service/
    app/                FastAPI service entrypoint
    requirements.txt    Pinned Python dependencies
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

The React assistant listens continuously using the browser Web Speech API, displays interim text live, and sends each finalized phrase to FastAPI. FastAPI tries the configured OpenAI-compatible intent provider, then its rule parser fallback; it returns an action preview, and only a user-confirmed action is forwarded to authenticated Express. The optional `/voice/transcribe` endpoint accepts MediaRecorder audio and uses the cached CPU faster-whisper model. The main live interaction uses browser recognition for lower latency; recorded audio is the Python transcription fallback.

To enable broad multilingual interpretation, set these in `voice-service/.env`:

```env
LLM_PROVIDER=openai-compatible
LLM_API_URL=https://api.openai.com/v1/chat/completions
LLM_MODEL=gpt-4o-mini
LLM_API_KEY=<your-provider-key>
```

The key stays in Python and never enters the frontend bundle. Without these settings, the assistant reports that it is using the finite rule-based fallback; it does not claim to understand arbitrary natural language. Never send provider keys through chat or commit them.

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
/voice-assistant   Live speech, transcription, previews, and confirmed voice actions
/settings          Authenticated profile settings
```

The dashboard fetches `GET /api/dashboard`, a protected summary that returns task totals by status, today’s scheduled tasks, upcoming tasks, recently created tasks, and To-Do list progress. Dates are formatted in the browser’s local timezone. Loading skeletons, retryable errors, empty states, profile/logout controls, notifications, and responsive mobile navigation are handled by the shared UI shell.

## Scheduled task API

```http
GET    /api/tasks?status=Pending&priority=High&search=study&dateFrom=2026-10-10&dateTo=2026-10-12
POST   /api/tasks
GET    /api/tasks/:id
PATCH  /api/tasks/:id
DELETE /api/tasks/:id
```

Task writes require the authenticated session and CSRF header. Every query includes the authenticated `userId`; IDs, enums, dates, title length, and request bodies are validated server-side.

## Voice assistant

The protected `/voice-assistant` route uses the browser Web Speech API when available. Recognition starts only after the microphone button is pressed, runs continuously with interim transcript updates, and submits each finalized phrase as a conversation turn. The assistant pauses listening while interpreting/speaking and resumes after a clarification or completed operation; a pending action waits for explicit user confirmation. The page handles permission, unsupported-browser, silence, network, and startup timeout errors. The SpeechSynthesis API reads conversational responses and verified operation results. A MediaRecorder-to-Whisper clip mode is also available as a Python transcription fallback.

The voice page sends finalized transcripts to FastAPI `POST /voice/command`; recorded audio can use `POST /voice/transcribe`. The first command response is preview-only. A second request must submit the validated command with `confirmed: true`; Express remains responsible for session validation, ownership, and database changes. Destructive actions always require explicit confirmation. Raw speech never directly modifies data, and audio is written only to a temporary file and removed after transcription.

```http
POST /voice/command
POST /voice/transcribe (multipart file upload)
```

The service supports rule-based fallback when no provider is configured. Provider JSON is validated against the allowed action schema, provider calls have a timeout, requests are rate-limited, command IDs prevent duplicate retries, and missing timezone/date information produces clarification rather than a silent guess. Provider-generated actions are not trusted for user identity or object ownership.

### Microphone troubleshooting

Microphone permission belongs to the exact browser origin. Use one origin consistently, preferably `http://localhost:5173`, and do not switch between it and `http://127.0.0.1:5173` without granting permission separately. When the browser shows a native permission prompt, choose **Allow** or **Block**; the page cannot dismiss that native prompt with JavaScript. If the prompt is hidden, close it or use the address-bar site settings to set **Microphone: Allow**, then reload the voice page. The voice panel times out unresolved requests and always provides a manual command input fallback, which still uses the authenticated `/api/voice/command` flow.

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
```

The integration suite covers authentication, password hashing, protected routes, dashboard access, task CRUD, To-Do CRUD and ownership, cascade deletion, voice preview/execution, and invalid voice actions. Do not point `TEST_MONGODB_URI` at production.

FastAPI provider settings are `LLM_PROVIDER`, `LLM_API_KEY`, `LLM_API_URL`, and `LLM_MODEL` in `voice-service/.env`. The browser never receives the key. With no provider configured, Python and Express use their finite deterministic fallback parsers; broad paraphrased English requires a configured provider. FastAPI can return conversational (non-tool) responses, but only allowlisted task/To-Do actions are sent to Express. Provider output is validated against the Python and Express schemas, and all execution is scoped through the authenticated Express session.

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

## Security controls

- Passwords use bcrypt hashes and are excluded from serialized user responses.
- Sessions use server-side records and HttpOnly cookies; CSRF headers protect state-changing requests.
- Production requires a long `AUTH_SECRET` and HTTPS for cross-site cookies.
- Helmet headers, 32 KB JSON request limits, API/auth/voice rate limits, and strict validation are enabled.
- Task, list, item, dashboard, and voice queries are scoped to the authenticated session user.
- AI output is parsed as JSON and validated against an allowlist; it cannot submit database queries or arbitrary code.
- Application logs do not print passwords, cookies, API keys, or request bodies.

## Known limitations

- Browser speech recognition and speech synthesis vary by browser and usually work best in Chromium browsers over HTTPS.
- The rule parser intentionally supports a finite command grammar; connect and test a configured provider for broader language understanding.
- The voice assistant depends on browser speech recognition for live conversation; recorded audio falls back to Python Whisper and is slower on CPU-only laptops.
