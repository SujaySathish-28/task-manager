# On-device wake word (openWakeWord)

This document describes the migration of Taskflow's Android wake word from
Picovoice Porcupine to [openWakeWord](https://github.com/dscripka/openWakeWord).
Only the **“Hey Jarvis”** model ships in this build. Detection is fully offline:
there is no access key, no cloud call, and no first-run training/download.

## 1. What changed

| Area | Before (Porcupine) | After (openWakeWord) |
|---|---|---|
| Engine | `ai.picovoice:porcupine-android:4.0.2` | `com.microsoft.onnxruntime:onnxruntime-android:1.28.0` |
| Built-in keyword | `jarvis` only | `Hey Jarvis` only |
| Other profiles | `magnus`, `nova`, `friday`, `athena` trained once on-device | Not bundled; requests are normalized to Jarvis |
| Credentials | `PORCUPINE_ACCESS_KEY` required for custom profiles | None; nothing to configure |
| Provisioning | `provisionModel` MethodChannel + training API | Removed; `WakeWordModelStore` only verifies bundled assets |
| Network | Key validation/training could reach Picovoice | No network access for wake word |
| Model files | SDK keyword files / user-trained `.ppn` | Three ONNX files in the APK assets |

The backend assistant profile now accepts only `jarvis` as `wakeWordProfile`.
Existing documents with `magnus`, `nova`, `friday`, or `athena` are migrated to
`jarvis` on read/update. The Flutter client also normalizes legacy local values
so older installs keep working.

A display name is still independent of the wake word: renaming the assistant
does not change the spoken phrase.

## 2. Architecture

```text
AssistantService (foreground microphone service)
  └── OpenWakeWordEngine
        ├── AudioRecord 16 kHz mono PCM (80 ms / 1280-sample chunks)
        ├── melspectrogram.onnx   (last 1760 samples → mel frames)
        ├── embedding_model.onnx  (76-frame mel window → 96-d embedding)
        └── hey_jarvis_v0.1.onnx  (16 embedding window → score)
              threshold + 2.5 s cooldown → wake event
  └── SpeechRecognizer (starts only after the wake engine releases the mic)
```

- `OpenWakeWordEngine.kt` is a minimal, session-reusing adaptation of the
  openWakeWord streaming pipeline and its Apache-2.0 Android ports. Models are
  loaded once, reused across turns, and fully released when listening stops.
- Audio never leaves the device. Wake detection, speech recognition, the
  local LLM, and Piper speech synthesis all run on-device; no audio or
  transcript is uploaded.
- The wake engine and `SpeechRecognizer` never hold the microphone at the same
  time: on detection the service stops the engine (which stops/releases its
  `AudioRecord`), waits 250 ms, then starts speech capture. After the turn it
  restarts the engine.
- Sensitivity (0.1–0.9) maps to a detector threshold (`0.5` at the default
  `0.5` sensitivity, down to `0.3` at maximum sensitivity).
- `WakeWordModelStore.kt` verifies the bundled assets and reports
  `builtIn` / `unavailable` status. There is no network or key handling.
- `AssistantBridge.kt` no longer exposes `provisionModel` and no longer takes
  an `accessKey`. `startListening` and `modelStatus` remain, without secrets.
- Flutter `WakeWordModelStatus` is now `unknown | builtIn | unavailable`;
  provisioning UI, error strings, and the access-key plumbing were removed.
  `wakeWordStatus.dart` shows “Built in — runs fully on-device”.

### Bundled model assets

| Asset | Size | SHA-256 |
|---|---|---|
| `assets/openwakeword/melspectrogram.onnx` | 1.1 MB | `ba2b0e0f8b7b875369a2c89cb13360ff53bac436f2895cced9f479fa65eb176f` |
| `assets/openwakeword/embedding_model.onnx` | 1.3 MB | `70d164290c1d095d1d4ee149bc5e00543250a7316b59f31d056cff7bd3075c1f` |
| `assets/openwakeword/hey_jarvis_v0.1.onnx` | 1.3 MB | `94a13cfe60075b132f6a472e7e462e8123ee70861bc3fb58434a73712ee0d2cb` |

They are copied from openWakeWord v0.5.1 and are not modified at build time.

## 3. Licensing and attribution

- openWakeWord code/training pipeline: **Apache-2.0**.
- The pre-trained model weights (`hey_jarvis_v0.1.onnx`, plus the shared
  feature extractors): **CC BY-NC-SA 4.0**, attributed to David Scripka and
  openWakeWord contributors. They are intended for personal, non-commercial
  use. Commercial distribution requires independently confirming model
  licensing or shipping custom-compatible weights.
- ONNX Runtime for Android: **MIT**.
- Attribution lives next to the assets in
  `mobile/android/app/src/main/assets/openwakeword/NOTICE.txt` and is packaged
  into the APK.

## 4. Configuration

There is no new key or environment variable.

- `--dart-define=PORCUPINE_ACCESS_KEY=…` is gone; remove it from local scripts
  and CI.
- Only the existing `API_BASE_URL` and `VOICE_API_URL` defines are needed.
- Android dependency: `com.microsoft.onnxruntime:onnxruntime-android:1.28.0`
  (no telemetry provider, no extra permissions). It requires JDK 17 for the
  Gradle build, already a project prerequisite.
- **ONNX Runtime native packaging:** `sherpa_onnx` already bundles
  `libonnxruntime.so` 1.28.2 (exporting `VERS_1.28.2` symbols), so Gradle's
  `pickFirsts` keeps that runtime while the ONNX Runtime Java API and JNI
  bridge come from `onnxruntime-android:1.28.0`. The AAR's JNI libraries are
  copied to `src/main/jniLibs/<abi>/` and their ELF version-need entries are
  retargeted from `VERS_1.28.0` to `VERS_1.28.2`. Retargeting the version
  name string alone is not enough: ELF loaders also check the `vna_hash`
  field in `.gnu.version_r`, which must equal the GNU symbol-version hash of
  the version name. The 1.28.2 runtime defines `VERS_1.28.2` with hash
  `0x027bfe82`, while the 1.28.0 JNI libraries originally carried
  `VERS_1.28.0`'s hash (`0x027bfe80`). Leaving the old hash made `dlopen`
  fail to resolve `OrtGetApiBase`, causing `UnsatisfiedLinkError` at runtime
  on all Android versions. All four ABI libraries (arm64-v8a, armeabi-v7a,
  x86, x86_64) are patched to `vna_hash = 0x027bfe82` (ELF64 for 64-bit
  ABIs, ELF32 for 32-bit ABIs). The 1.28.0 JNI libraries keep 16 KB
  (`0x4000`) LOAD alignment, required on Android 15/16 devices with 16 KB
  pages; the older 1.20.0 JNI libraries used 4 KB alignment and could fail to
  load with `UnsatisfiedLinkError`. Native init/inference failures are caught
  as `Throwable` and surfaced as `wakeWordUnavailable` /
  `wakeWordInferenceFailed` instead of leaving the service stuck.
- Release builds can use ABI splits or `ndk.abiFilters` to trim the three
  packaged ONNX Runtime ABIs.

## 5. Files

Created:
- `mobile/android/app/src/main/kotlin/com/taskflow/taskflow_mobile/OpenWakeWordEngine.kt`
- `mobile/android/app/src/main/assets/openwakeword/*.onnx`
- `mobile/android/app/src/main/assets/openwakeword/NOTICE.txt`
- `WAKEWORD_SUMMARY.md`

Rewritten/modified:
- `WakeWordModelStore.kt` — bundled model status/resolution only.
- `AssistantService.kt` — engine lifecycle, mic handoff, sensitivity,
  restart-after-turn, error reporting.
- `AssistantBridge.kt` — no access key/provisioning.
- `mobile/android/app/build.gradle.kts` — ONNX Runtime dependency.
- Flutter: `app_config.dart`, `voice_platform.dart`,
  `voice_assistant_controller.dart`, `wake_word_status.dart`,
  `wake_word_profiles.dart`, `assistant_profile.dart`, `assistant_screen.dart`,
  `settings_screen.dart`, `onboarding_screen.dart`, and related tests.
- Server: `assistantValidation.js`, `AssistantProfile.js`,
  `assistantProfileService.js` (Jarvis-only + legacy normalization), tests.
- `DeviceActions.kt` — two latent compile errors fixed while running the first
  full Kotlin compile (correct notification-settings action + extras, and
  launcher `componentName.packageName`).

Nothing in auth, tasks, reminders, alarms, dashboard, or the voice-service
conversation flow was rewritten.

## 6. Verification

| Check | Command | Result |
|---|---|---|
| Flutter tests | `cd mobile && flutter test` | **40/40 passed** |
| Flutter analyze | `cd mobile && flutter analyze --no-fatal-infos` | No errors/warnings; same 3 pre-existing info lints |
| Node unit tests | `cd server && npm run test:unit` | **23/23 passed** |
| Voice service | `/tmp/voice-venv/bin/python -m pytest -q` | **90/90 passed** |
| Android debug build | `flutter build apk --debug` | **Succeeded**; assets and `libonnxruntime.so` packaged |

The Android build on this Linux workstation used a local JDK 17 and a Linux
Android SDK because the Windows `local.properties` SDK path contains
Windows-only binaries. `local.properties` was restored afterwards. The debug
APK is large because it bundles all three ABIs plus the ONNX Runtime shared
libraries; a release split will be smaller.

## 7. Limitations / not yet verified

- No physical device or emulator run was available. Not yet verified on-device:
  live wake detection accuracy, false-positive rate in noisy rooms,
  microphone handoff to `SpeechRecognizer`, foreground-service behavior with
  screen off, and battery impact.
- Thresholds are based on openWakeWord defaults; real-world tuning may be
  needed. Sensitivity is exposed, but there is no per-device calibration UI.
- Only English “Hey Jarvis” is bundled. No custom wake words.
- Pre-trained weights are CC BY-NC-SA 4.0 (non-commercial); see §3.
- `SETTINGS` “notifications” now opens Taskflow's Android notification
  settings (`ACTION_APP_NOTIFICATION_SETTINGS`), the only public action for
  that screen.
- Debug APK size (216 MB) includes three ABIs and debug Flutter artifacts.

### On-device checklist

- [ ] Enable listening, say “Hey Jarvis”, confirm the tone and capture start.
- [ ] Confirm normal speech does not trigger the wake word repeatedly.
- [ ] Confirm the assistant hears the command after the handoff.
- [ ] Background the app with the screen off; confirm listening continues.
- [ ] Move away from the phone and check reasonable range.
- [ ] Disable the microphone permission; confirm the error is actionable.
- [ ] Reboot the phone; confirm the resume notification appears and nothing
      records automatically.
