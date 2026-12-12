# Taskflow audit and remediation plan

## Baseline

- `npm run lint --prefix client`: passes.
- `npm run test:unit --prefix server`: 14/14 passes.
- `npm test --prefix client`: 97 pass, 16 fail - all in `client/src/test/VoiceAssistant.test.jsx`.
- Voice service cannot use port 8000 on this laptop: Docker Desktop (`com.docker.backend`) owns it.
- `voice-service/.env` is missing.
- Root `dev:voice` runs from the repository root with global Python, so `app.main` and `voice-service/.env` are not found.

## P0 - correctness and runability

### 1. Voice assistant tests are red

- `client/src/test/VoiceAssistant.test.jsx` only mocks `interpretVoiceCommand` and `interpretVoiceAudio`; the page also imports `getVoiceServiceHealth` and `transcribeVoiceAudio`.
- Tests target old UI copy ("Interpret command", "Confirm and execute", "Start listening").
- Tests expect behavior that is not implemented: refreshing tasks after a command and speaking the detected language.
- `VoiceAssistant.jsx` stores the `speechSynthesisSupported` function in state instead of calling it.
- `useSpeechRecognition` leaves `mountedRef` false after React StrictMode's development double-effect, so live recognition never starts in development.

Fix: update mocks and assertions, implement task refresh and language-aware speech, fix synthesis detection, and reset the mounted ref in the effect setup.

### 2. Voice task updates reset existing fields

`validateVoiceCommand` always returns `priority: "Medium"` and `status: "Pending"`, and `update_task` writes both fields. A high-priority or in-progress task rescheduled by voice is reset.

Fix: keep omitted fields as `null` in the validator, apply defaults only in the `create_task` branch, and add regression tests.

### 3. Voice-service startup

- Root script must run inside `voice-service`.
- Use `voice-service/.venv` explicitly.
- On this laptop use port 8001 and point the client at it.
- Do not force English in `WHISPER_LANGUAGE`.

## P1 - validation and production readiness

### 4. Validation gaps

- Signup has no maximum name length and does not require string fields.
- Task description has no 2000-character maximum.
- Voice title allows 200 characters while `Task.title` allows 160.
- Password fields have no maximum; bcrypt truncates beyond 72 bytes.
- Mongoose validation/cast errors return 500 instead of 422.

Fix: validate types and lengths before database writes and map database validation errors to 422.

### 5. Dashboard "today" uses UTC

`dashboardController` starts the day at UTC midnight. Send the browser timezone and compute local day boundaries on the server.

### 6. Production voice authentication

Cookie forwarding only works when the client, API, and voice service share a site. Use a same-origin reverse proxy for the voice service in production, or configure shared cookies and HTTPS. Document the requirement.

### 7. Language consistency

The UI, speech recognition, and speech synthesis hardcode English while the README claims multilingual support. Use the language returned by the interpreter, allow a configurable recognition language, and let Whisper auto-detect.

### 8. Idempotency race

`executeOnce` checks for an existing `commandId`, then executes, then records the result. Concurrent confirmations can execute twice. Reserve the command before executing and add a concurrent test.

## P2 - documentation and hygiene

- Update stale README statements about Settings and `/voice-assistant`.
- Document voice-service setup and `VITE_VOICE_API_URL`.
- Add `.pytest_cache/` to `.gitignore`.
- Remove the empty/mismatched root `package-lock.json`.
- Ensure untracked account features, tests, and CI workflow are included when committing.

## Verification

```powershell
npm run lint --prefix client
npm run test:unit --prefix server
npm test --prefix client -- --run
npm run test:integration --prefix server
cd voice-service; .\.venv\Scripts\python.exe -m pytest -q
npm run build --prefix client
```

Then start all three services and verify:

- API: `http://localhost:5000/api/health`
- Voice: `http://localhost:8001/health`
- Client: `http://localhost:5173`
