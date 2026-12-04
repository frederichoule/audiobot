# Handoff: AudioBot

The state of the project on **2026-12-03**, for a new session continuing the work. Read this first, then `README.md` (how to use the tools, and Phase 0 findings). The original plan is kept outside the repo.

## What we're building

A Mac menu bar app that records online meetings and produces:

1. a transcript with **real speaker names**, and
2. an **English summary**: key points, decisions, and action items with owners.

The meetings run in a browser (Google Meet, Teams web, Zoom web) and sometimes in Gather. They are in French and English, often mixed within a sentence. The tool is for the user's own use: no App Store, no sandbox.

## Done on 2026-12-04: app icon

- The user picked direction **A, "Voice to text"** (waveform bars that become transcript lines, coral and off-white on ink) out of four on a logo canvas.
- `Assets/AppIcon.svg` is the source (macOS grid: 824 plate at 100 from the edges), `Assets/AppIcon-16.svg` the same mark redrawn on whole pixels for 16x16. `scripts/make-icon.sh` renders `Assets/AppIcon.icns` (needs `rsvg-convert`); `build-app.sh` copies it, `CFBundleIconFile` = AppIcon. macOS 27 shows it with its own edge highlight, without the grey "legacy icon" frame.
- The menu bar shows the same mark (`MenuBarLabel.glyph`, drawn in code as an 18 pt template), faded while starting or saving; the red dot and clock while recording are unchanged.

## Done on 2026-12-04: exported stays exported

- The user's notes system picks up the exported files from the export folder and empties it. The green dot used to need the file still there, so it vanished on the next reload. Now **`export.json` alone marks a meeting exported** (`MeetingRow.exported`); `MeetingRow.exportFile` is the file only while it's still there (for "Show Export in Finder"). `ExportState` compares with the hash saved at export, so **Exported** / **Update Export** still work after the file is gone ("Exported" is then greyed out, since there's no file to show).

## Done on 2026-12-03 (evening): export, look, summary staleness

- **Export is its own action** (the user's request): the toolbar's **Export** button or the list's right-click exports any meeting (not only summarized ones) as one Markdown file in the Settings folder, asking for the folder the first time. A green dot in the list marks exported meetings; the button shows **Exported** or **Update Export** (`ExportState`, by re-rendering and comparing hashes). Generating a summary in the app no longer exports; `audiobot-cli summarize` still does when there's a folder.
- **Current macOS look:** `scripts/build-app.sh` re-stamps the SDK version (see Gotchas) — it fixed the toolbar/sidebar misalignment.
- **Renaming a meeting no longer marks its summary out of date** (the title still goes into the summary prompt).

## Done on 2026-12-03 (afternoon): one window for recording and meetings

Built and checked; README "Using the app" describes it for the user.

- **Decided with the user:**
  - Stop saves; nothing goes to the cloud until **Transcribe** is clicked.
  - A speaker is named for the whole voice, or for one block only.
  - A play bar under all tabs; clicking a block plays from it.
  - Each Generate also writes a Markdown file (front matter, summary, notes, transcript) to the folder picked in Settings. *(Changed later on 2026-12-03: exporting is now its own one-click action, see below.)*
  - AudioBot shows in the Dock while the window is open.
  - **One window** (the user's idea): the recording window became the main window. Compact while recording (list hidden, floating), the same window after Stop with the tabs unlocked. Hidden from screen sharing **only while recording** (`sharingType = .none` also blocked the user's own screenshots; changed at their request).
  - Screenshots: every 2 s, only while the others talk; the unused ones are deleted after naming (asked and approved).
- **Checked:**
  - 62 tests.
  - `audiobot-cli summarize` on the 2026-12-03 13:05 meeting: a good summary in 28 s, and the Markdown file.
  - Window captures (with `--capturable-window`): the three tabs on that meeting and on the 64-min one (628 blocks), the recording mode, the switch after Stop, the widths (compact 400, with list 960, each remembered).
- **Not checked yet (needs clicks, by the user):**
  - Transcribe from the app on a new recording; the first use may show one Keychain prompt for the app ("Always Allow").
  - Naming a voice, one block, "Name the Speakers Again".
  - Generate / Regenerate, the out-of-date banner, Copy as Markdown, choosing the export folder.
  - Playback and click-to-play.
  - Editing the title of a past meeting (renames the folder) and Move to Trash.
- **Known small things:** imported Anarlog meetings show "Untitled note" as their title.

## Decisions already made

| Topic | Decision |
|---|---|
| Speech-to-text | **ElevenLabs Scribe v3** (`scribe_v3`) only. AssemblyAI and Gladia stay in the code but are not evaluated |
| Languages | Auto-detect by default. Hints are optional (`--languages fr,en`) |
| LLM | Claude `claude-opus-5-5` over raw HTTP (no Swift SDK). `anthropic-version: 2026-10-21`, structured outputs, server-side refusal fallback |
| Audio capture | Mic and meeting audio on separate tracks: "Me" is always the user. The meeting track is split by voice |
| Screenshots | Whole screen, at most one every 2 s, and only while the meeting audio has sound (plus 1 s). Claude reads ~6 per voice to spot the speaking indicator. On the 2026-12-03 meeting this kept every moment the naming step can use, with half the screenshots |
| Echo cancellation | **Off by default**: it turns down the meeting audio by ~8 dB. The merge step drops echoed lines instead |
| Summary | Always in English |
| Output | In-app library (the one window), plus one Markdown file per exported meeting in the folder picked in Settings |
| Timing | Everything runs after the meeting. No live captions |
| Start | Auto-detect a meeting and ask "Record?"; manual start as backup (only manual exists so far) |
| Name hints | Screenshots, participant list (typed in the app, or imported), conversation cues, calendar (not yet), voiceprints (not yet) |
| "Me" | Always the user, from settings. Falls back to the Mac account's full name. Never given to another speaker |

## Where things are

| Path | What |
|---|---|
| `~/Projects/audiobot` | The repo: a Swift package, **public** at github.com/frederichoule/audiobot. Keep private information out of it: no real names, meeting titles or content, keys, or local paths outside the project |
| `~/Library/Application Support/AudioBot/meetings/<yyyy-MM-dd-HHmm[-title]>/` | One folder per meeting (layout in the README). It holds 8 meetings imported from Anarlog, fully processed |
| `~/Library/Application Support/AudioBot/settings.json` | The user's name and nicknames, and their people. Shared by the app and the CLI |
| Keychain, service `com.audiobot.api-keys` | `anthropic` and `elevenlabs` keys. Environment variables (`ANTHROPIC_API_KEY`, `ELEVENLABS_API_KEY`) take precedence |
| `~/Library/Application Support/hyprnote/sessions/<id>/audio.mp3` | Anarlog recordings: stereo, mic left, meeting right. Read meeting details only through `/Applications/Anarlog.app/Contents/MacOS/anarlog-cli --json …`, as Anarlog's `AGENTS.md` asks |

### Code map (about 7,100 lines)

- `Sources/AudioBotCore/`
  - **Recording/**
    - `RecordingSession.swift`: starts the three captures on one clock; `setParticipants()` and `setTitle()` save to meta.json immediately; `takeLevels()` for the live meter.
    - `MicRecorder.swift`: AVAudioEngine, optional echo cancellation.
    - `SystemAudioTap.swift`: Core Audio process tap, global or per app.
    - `ScreenSampler.swift`: ScreenCaptureKit JPEGs, at most every `RecordingOptions.screenshotInterval` (2 s), only while `AlignedAudioWriter.hadSound` says the meeting track had sound in the last second; leaves out AudioBot's own windows.
    - `AlignedAudioWriter.swift`: mono 16 kHz CAF, padded so the file follows the clock.
    - `AudioEncoder.swift`: CAF to m4a.
    - `AudioProcesses.swift`: Core Audio process list (for auto-detect later).
  - **Transcription/**
    - `ElevenLabsProvider.swift`: the one in use. `formFields()` holds the language-hint rules.
    - AssemblyAI and Gladia providers, kept but unused.
    - `HTTP.swift`: retries and multipart.
  - **Pipeline/**
    - `MeetingPipeline.swift`: transcribe, merge, screenshots (then `pruneUnusedFrames`), resolve. Each step is cached on disk and skipped when done. `MeetingPipeline.standard(...)` builds it from the settings and keys (used by the app and the CLI); `Summarizer.generate` and `MarkdownExporter.exportSaved` are here too.
    - `MeetingContent.swift`: everything about one meeting read from its folder (meta, transcript, resolver names, the user's edits, notes, summary); the named transcript; the summary's inputs.
    - `TrackMerger.swift`: interleaves "Me" with A/B/…, drops echoes.
    - `FramePicker.swift`, `SpeakerNamer.swift`, `SpeakerVoting.swift`: screenshot votes.
  - **Claude/**
    - `AnthropicClient.swift`: set `AUDIOBOT_DEBUG_CLAUDE_DIR` to dump raw answers.
    - `FrameAnalyzer.swift`: one screenshot to the active speaker.
    - `SpeakerResolver.swift`: final names from the whole transcript plus all hints. Validated in code; retried once if an answer is incomplete. The user's voice names come in as `confirmedNames` (facts).
    - `Summarizer.swift`: the English summary (structured output). Raise `promptVersion` when the prompt changes.
  - **Model/**
    - `MeetingFolder.swift` (meeting folder and `MeetingMeta` with its stable `uid`; `retitled`, `updateMeta`, `notes.md`, `pruneFrames`, `provider`).
    - `SpeakerEdits.swift`: the user's names (`speaker-edits-<provider>.json`), `SpeakerNaming` (block > voice > resolver > "Speaker A"), `NamedTranscript`, `Hashing`.
    - `Summary.swift`: `MeetingSummary`, `SummaryInputs` (out-of-date reasons), `SummaryFile` (`summary.json`).
    - `Transcript.swift`.
    - `Settings.swift`: `Person`, `AppSettings` (me, people, export folder), `ParticipantList`.
  - **Library/** `MeetingLibrary.swift`: scans the meeting folders into `MeetingRow`s (fills in missing uids).
  - **Export/** `MarkdownExporter.swift`: the `.md` file (one fixed shape, documented in README), `ExportRecord` (`export.json`), `ExportState`; replaces its own earlier file, leaves one the user edited.
  - **Import/** `AnarlogImport.swift`.
  - **Util/** `Secrets.swift` (Keychain), `Util.swift`.
- `Sources/AudioBotApp/`: the menu bar app (SwiftUI `MenuBarExtra`, `.menu` style) and its one window.
  - `AppController.swift`: owns the models and the window (`AppController.shared`); `AppDelegate` (quit saves a recording, asks before cutting a job); the test launch arguments.
  - `RecorderModel.swift`: recording state, the session, timer, `LevelHistory`, settings.
  - `LibraryModel.swift`: the list, the selection (by uid), tab and list state; `OpenMeeting` (typed fields saved through the session while live, through `updateMeta` after; speaker edits); `FolderWatcher` (FSEvents).
  - `JobCenter.swift`: transcribe / name again / summarize, one per meeting, off the main thread.
  - `PlayerModel.swift`: AVPlayer on a composition of both tracks; the block being heard.
  - `MainWindow.swift`: the window controller (Dock policy, floating while recording, compact/full widths) and the main view, list, recording strip, status bar, play bar.
  - `MeetingTab.swift`, `TranscriptTab.swift`, `SummaryTab.swift`, `Components.swift` (chips, people editor, flow layout, level graph, speaker colors), `MenuView.swift`, `SettingsView.swift` (with export folder and API keys).
  - `Info.plist`: LSUIElement, usage strings.
- `Sources/audiobot-cli/AudioBotCLI.swift`, the commands:
  - Recording and processing: `record`, `process`, `import-anarlog`.
  - Single steps: `transcribe`, `merge`, `name-speakers`, `resolve-speakers`, `participants`.
  - Debugging: `analyze-frame`, `processes`, `windows`.
  - Summary: `summarize`, `export`. Clean-up: `prune-frames`.
  - Setup: `keys`, `settings` (`me`, `person`, `forget`).
- `Tests/AudioBotCoreTests/`: 65 tests (swift-testing). Everything that doesn't need permissions or the network.
- `scripts/build-app.sh`: builds `build/AudioBot.app`, signed with the user's "Apple Development" certificate, which keeps the app's permissions across rebuilds.
- `scripts/build-cli.sh`: builds the CLI and signs it the same way, so the Keychain's "Always Allow" survives rebuilds. Run it after `swift build`/`swift test`, which leave the CLI ad-hoc signed.
- `scripts/synthetic-meeting/run.sh <dir>`: a fake 53 s bilingual meeting with known speakers and Meet-style screenshots. An end-to-end test for a few cents.

## Build, run, test

```sh
swift build && swift test                 # 65 tests, all passing on 2026-12-04
scripts/build-cli.sh                      # re-sign the CLI after a build (Keychain prompts otherwise)
scripts/build-app.sh && open build/AudioBot.app
.build/debug/audiobot-cli process ~/Library/Application\ Support/AudioBot/meetings/<folder> --show 40
```

## Status by plan phase

- **Phase 0 (validation): done for ElevenLabs and naming.**
  - Recording is tested on this Mac.
  - Scribe v3 and the speaker naming ran on the synthetic meeting and on 8 real Anarlog meetings (3.8 h). 16 of 19 voices were named. Results and quirks are in the README findings.
  - Not yet tested on a real AudioBot recording with screenshots: Meet, Teams, Zoom web, Gather, and screen sharing.
  - Not yet tested: recording only the browser's audio (`--app com.google.Chrome`).
- **Phase 1 (recorder app): mostly done.**
  - Done: menu bar icon, menu, Record/Stop, the one window, Settings (people, export folder, API keys).
  - Missing:
    - global hotkey;
    - permission onboarding, and detecting when Screen Recording permission has lapsed;
    - settings for the model and retention.
- **Phase 2 (pipeline): done**, in the app (on click) and the CLI: transcribe, merge, screenshot votes, unused screenshots deleted, resolver with the user's names as facts, summary, Markdown export. Not done: the SQLite (GRDB) library.
- **Phase 3 (library UI): mostly done**, see the section at the top. Missing: search across meetings, speaker evidence thumbnails, editing transcript words.
- **Phase 4 (auto-detect and calendar): not started.** The design is in the original plan (`MeetingDetector`, `CalendarHints`):
  - **Detect:** watch the Core Audio process list. `AudioProcesses` already reads it; see `audiobot-cli processes`. Act when an allowed app starts using the mic: Chrome, Safari, Arc, Edge, Brave, Firefox, Dia or Gather.
  - **Confirm:** check the window titles through `SCShareableContent` for Meet, Teams, Zoom or Gather, so dictation or voice messages don't count.
  - **Ask:** a notification ("Meeting detected in Google Meet. Record?") with Record and Ignore. Nothing records without a click.
  - **Auto-stop:** stop and save when that app hasn't used the mic for about 60 s.
  - **Calendar:** EventKit finds the event that overlaps the recording, and its title and attendees fill the title and `meta.participants`. This needs the Google account in System Settings → Internet Accounts.
  - **To decide with the user:**
    - which apps count;
    - whether a detected meeting records only the browser's audio (`--app com.google.Chrome`, not tested yet) rather than everything the Mac plays;
    - the auto-stop delay, and whether to ask before stopping;
    - which display to capture when there are several;
    - whether this comes before or after the Meetings window.
- **Phase 5 (voiceprints): not started.**
  - Options: FluidAudio on the Mac, or ElevenLabs' `use_speaker_library`.
  - `use_speaker_library` can't be combined with `infer_speaker_names` in the same request.
- **Phase 6 (hardening): not started.**
  - Retention: screenshots are now deleted after naming (only the ~18 used stay). The raw `.caf` audio stays (~100 MB for 26 min, both tracks) next to the `.m4a`; deleting it after a good encode is the next retention question.
  - Retries, cost display, several displays.

### Not in the plan yet, but needed

- **Long meetings:** Scribe is one synchronous request (the HTTP timeout is 600 s). 64 minutes took 84 s, so this is fine for now. Use `webhook=true` or chunking if 2-hour meetings fail.
- **Hybrid meetings:** someone in the room with the user, or speakers without headphones, gets labelled "Me". The mic track may need voice separation.
- **Recording notice for participants:** some may be in all-party-consent places.
- **Screenshot privacy:** whole-screen frames catch other windows, and some go to Claude. Consider cropping to the meeting window.

## Gotchas for the next session

- **Keychain prompts.** `swift build`/`swift test` leave the CLI ad-hoc signed, so after a rebuild, reading the Keychain can pop up a macOS dialog that blocks a non-interactive command. Run `scripts/build-cli.sh` after building: with the developer signature, the user's "Always Allow" sticks. For automated runs, put the keys in environment variables, for example from a `chmod 600` file in the session scratchpad that you delete afterwards.
- **Don't rebuild while a batch runs.** `swift build`/`swift test` relink `.build/debug/audiobot-cli`; avoid that while a batch is running from that binary. `scripts/build-app.sh` builds in release and is safe.
- **The app's look depends on its SDK stamp.** SwiftPM stamps the binary's SDK version as its deployment target (15.0), and macOS then runs it in the older pre–Liquid Glass look. In that look on macOS 27, the toolbar's detail section starts 2 pt left of the list's divider. `scripts/build-app.sh` re-stamps the binary with `vtool` using the real SDK version, so the app gets the current look. Check with `otool -l build/AudioBot.app/Contents/MacOS/AudioBot | grep -A4 LC_BUILD_VERSION`.
- **Tool and environment quirks:**
  - `log` is a zsh builtin here: use `/usr/bin/log show --predicate 'subsystem == "com.audiobot.app"'`.
  - **To check the app visually,** launch it with `--capturable-window` (plus `--show-meetings <folder> --tab …` or `--record-for N`), find the window ID with `CGWindowListCopyWindowInfo` from JXA (`osascript -l JavaScript`), and `screencapture -x -o -l <id>`. Without that flag the window refuses capture while recording (`sharingType = .none`).
  - Quit the app before relaunching it with other arguments (`osascript -e 'tell application id "com.audiobot.app" to quit'`, then wait): `open` on a running app only brings it forward, and opening while it quits fails with `-600`.
  - Before quitting or rebuilding the app, check that no recording is in progress: the newest meeting's `meta.json` has an `endedAt`.
- **The menu bar is crowded.** The user can see the icon, but macOS hides new icons first on this MacBook with a notch.
- **macOS 27 audio:**
  - The tap's aggregate device must hold **only the tap**, with no output sub-device, or it goes silent when echo cancellation is on.
  - Echo cancellation must be enabled on the **output node before the input node**, or start fails with `-10875`.
- **ElevenLabs language hints:**
  - `secondary_language_codes` **without** `language_code` returns 500.
  - The list must repeat the form field once per code. A JSON array in one field is silently ignored.
  - With hints set, the reported language is always the main one.
- **Scribe's `infer_speaker_names`** only hears the meeting track, so it often pins the user's own name on a remote voice (4 of 8 real meetings). `SpeakerResolver.filterGuesses` drops it.
- **Claude answers:** the resolver once got an answer covering only one voice. `SpeakerResolver.gaps()` and the retry handle that. Keep `fallbacks: "default"` and the `server-side-fallback-2026-07-01` beta header on Opus 5.5 calls.
- **Permissions:**
  - The app (`com.audiobot.app`) has its own Microphone and Screen & System Audio Recording permissions, separate from the terminal's.
  - After the user grants Screen Recording, macOS quits and reopens the app. A recording in progress is lost: no end time, no `.m4a`, no frames. On 2026-12-03 this happened during a test, and the user had to grant it again.
- **Test recordings:** the `--record-for` checks write real meeting folders. Delete them afterwards.

## Open questions for the user

1. Are the names on the 8 imported meetings right? Especially the medium and low ones; the Transcription tab now shows them.
2. Delete the raw `.caf` audio once the `.m4a` is written (saves ~100 MB per half hour)?
3. Phase 4 (auto-detect) decisions are listed under its status above.
