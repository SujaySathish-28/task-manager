# Taskflow

A full-stack MERN Task Manager with cookie-based authentication, independent scheduled tasks and To-Do Lists, a real-data dashboard, and server-validated voice commands with browser speech recognition.

## Structure

```text
task-manager/
  client/
    src/components/   Reusable layout, loading, and error UI
    src/pages/         Route-level screens
    src/context/       Shared React state for future features
    src/hooks/         Reusable React hooks for future features
    src/services/      Axios, auth, task, To-Do, dashboard, and voice clients
    src/utilities/     Frontend helpers for future features
  server/
    config/            Environment and database setup
    controllers/       Request handlers
    middleware/        Error and request middleware
    models/            User, Session, Task, To-Do, and VoiceCommand models
    routes/            Auth, dashboard, task, To-Do, and voice routes
    services/          Sessions and validated voice command execution
    utilities/         Backend helpers for future features
  voice-service/
    app/
      main.py            FastAPI app factory and ASGI entrypoint
      config.py          Environment-driven settings
      core/              Logging, error handling, security, request middleware
      routes/            Health and voice HTTP routes
      services/          Speech recognition, language metadata, intent, Express client
      schemas/           Pydantic request/response models
    tests/               Pytest suite (health, speech, language, API)
    requirements.txt     Pinned Python dependencies
    .env.example         Configuration template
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
```

Update `server/.env` with your MongoDB connection string. For local MongoDB, `mongodb://127.0.0.1:27017/task-manager` works. For MongoDB Atlas, replace `MONGODB_URI` with the SRV connection string and allow your development IP in Atlas Network Access. Use a long random `AUTH_SECRET`. For a cross-site HTTPS deployment, set `COOKIE_SAME_SITE=none`, `NODE_ENV=production`, and serve both frontend and API over HTTPS. Never commit either `.env` file.

## Run locally

Use two terminals:

```powershell
# terminal 1
cd server
npm run dev
```

```powershell
# terminal 2
cd client
npm run dev
```

Open `http://localhost:5173`. Verify the API at `http://localhost:5000/api/health`; it should return HTTP 200 JSON with `status: "ok"`. The client API base URL is controlled by `client/.env` using `VITE_API_URL`.

For production server startup, run `npm start` inside `server`. Build the frontend with `npm run build` inside `client` and preview it with `npm run preview`.

## Voice service (FastAPI) setup

The independent FastAPI service provides multilingual speech-to-text with automatic language detection (`POST /voice/transcribe`) and a `/voice/command` endpoint that forwards an authenticated command to the existing Express API. It never connects to MongoDB directly. The default `WHISPER_MODEL=small` is multilingual; the English-only `*.en` models must not be used. Leave `WHISPER_LANGUAGE` empty to auto-detect the spoken language on every request, or set it to a supported ISO 639-1 code (for example `hi`, `kn`, `te`) to force a language. Command interpretation and execution remain in the authenticated Express service, so no task-management logic is duplicated.

```powershell
# Windows (PowerShell)
cd voice-service
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install --upgrade pip
python -m pip install -r requirements.txt
Copy-Item .env.example .env
python -m uvicorn app.main:app --reload --port 8000
```

```bash
# Linux / macOS
cd voice-service
python3 -m venv .venv
source .venv/bin/activate
python -m pip install --upgrade pip
python -m pip install -r requirements.txt
cp .env.example .env
python -m uvicorn app.main:app --reload --port 8000
```

Check `http://localhost:8000/health`; it must return HTTP 200 `{"status":"ok"}`. Run the unit tests with `python -m pytest` from `voice-service`. The FastAPI service must not receive MongoDB credentials or modify application data directly. It binds port `8000` and runs as a separate process, so it does not affect the Express server on port `5000`.

Phase status: React/Vite, Express, MongoDB, environment examples, README, and the FastAPI voice service with multilingual speech recognition and language detection are implemented and verified. The existing project uses secure cookie sessions rather than JWT; migrating that working authentication contract is intentionally deferred to the authentication phase rather than silently replacing it during setup.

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
```

Set `CLIENT_URL` to the exact frontend origin. `COOKIE_SAME_SITE=none` requires HTTPS and is appropriate when frontend and API are on different sites; local development uses `lax`. Never place `AUTH_SECRET`, `AI_API_KEY`, or MongoDB credentials in the client environment. Use a platform secret manager. Configure MongoDB Atlas Network Access for the backend’s outbound IP and create a least-privilege database user.

For deployment, build `client` with `npm run build` and serve its `dist` directory from a static host such as Azure Static Web Apps, Vercel, or Netlify. Deploy `server` as a Node service such as Azure App Service, Render, or Railway with `npm start`. Terminate TLS at the platform, forward HTTPS traffic, and ensure the API’s `CLIENT_URL`, cookie settings, and frontend `VITE_API_URL` match the deployed origins. The health check is `GET /api/health` and should be used for readiness checks.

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
/voice-assistant   Prepared UI location for future voice commands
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

The protected `/voice-assistant` route uses the browser Web Speech API when available. Recognition starts only after the microphone button is pressed, uses a single utterance with interim and final transcript handling, and is aborted on stop or unmount. The page reports permission, unsupported-browser, silence, network, and timeout errors. The SpeechSynthesis API reads listening/confirmation feedback when available.

The voice page sends a transcript to `POST /api/voice/command` for server-side interpretation. The first request returns a structured preview. A second request must submit that validated command with `confirmed: true`; deletes always require explicit confirmation. Raw or parsed speech never bypasses ownership or directly executes database queries, and no audio is stored. Test manually in Chrome or Edge by allowing the microphone, speaking “Create a task named Study,” confirming the preview, stopping during listening, clearing the transcript, denying permission, and trying an unsupported browser.

```http
POST /api/voice/command
```

The route supports rule-based fallback commands when no AI provider is configured. Provider JSON is validated against the allowed action schema, provider calls have a timeout, requests are rate-limited, command IDs prevent duplicate retries, and missing timezone/date information produces clarification rather than a silent guess.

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
cd ../voice-service
.\.venv\Scripts\Activate.ps1
python -m pytest
```

The voice-service suite runs without downloading a model: it injects a fake transcriber to verify audio validation, language handling, and the HTTP contract.

The integration suite covers authentication, password hashing, protected routes, dashboard access, task CRUD, To-Do CRUD and ownership, cascade deletion, voice preview/execution, and invalid voice actions. Do not point `TEST_MONGODB_URI` at production.

To enable a server-side OpenAI-compatible provider, set `AI_PROVIDER`, `AI_API_KEY`, `AI_API_URL`, and `AI_MODEL` in `server/.env`. The browser never receives the key. When those values are absent, the server uses its deterministic rule parser for supported commands. The server validates provider JSON against the allowed action schema, scopes every execution through the authenticated user, and stores command IDs briefly to prevent duplicate retries.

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
- The current Settings page displays profile information but does not yet edit account settings.
- Existing React effect lint warnings remain in data-fetching pages; they do not block the production build or current tests.
