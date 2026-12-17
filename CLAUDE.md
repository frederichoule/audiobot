# AudioBot: notes for working on the code

A Mac menu bar app (and a command-line tool) that records online meetings, transcribes them with real speaker names, and writes a summary (English unless another language is picked). `README.md` covers what it does and how to use it. `ROADMAP.md` covers what's left. This file covers how the code is laid out, the decisions behind it, and the traps.

## This repo is public

- **No private information** in files, tests or commit messages: no real people's names, meeting titles or content, company or client names, keys, email addresses, or local paths outside the project.
- **Tests use made-up names:** Frederic Gagnon (the user, "Fred"), Julie Fortin, Richard Saint-Pierre, Alexandre Ouellet ("Sacha"), Jonathan Pelletier ("Jo", "Joe"), Marie-Ève Caron, Marc Tremblay, Brenda Rivera, Alice Martin, Bob Roy. The synthetic meeting has Marc Lavoie and Julie Chen.
- **The user's real meetings** are in `~/Library/Application Support/AudioBot/meetings/`. Never copy anything from them into the repo.
- **Commits** use the GitHub no-reply address, set in this repo's git config. Grep the diff for the above before each commit.

## Build, run, test

```sh
swift build && swift test                 # 107 tests (swift-testing), no permissions or network needed
scripts/build-cli.sh                      # re-sign the CLI after a build (Keychain prompts otherwise)
scripts/build-app.sh && open build/AudioBot.app
scripts/make-icon.sh                      # after changing Assets/AppIcon.svg (needs rsvg-convert)
.build/debug/audiobot-cli process ~/Library/Application\ Support/AudioBot/meetings/<folder> --show 40
```

The app doesn't call the CLI. Both are front ends to `AudioBotCore`, and share only data: the meeting folders, `settings.json` and the Keychain items.

## Decisions

| Topic | Decision |
|---|---|
| Speech-to-text | **ElevenLabs Scribe v3** (`scribe_v3`) only. AssemblyAI and Gladia stay in the code but are not evaluated |
| Languages | Auto-detect by default. Hints are optional (Settings → Languages, `spokenLanguages`; `--languages fr,en` for one run): they gave no measurable gain (README findings). Other languages are only offered with a main one (the API answers 500 otherwise) |
| LLM | Claude `claude-opus-5-5` over raw HTTP (no Swift SDK). `anthropic-version: 2026-10-21`, structured outputs, server-side refusal fallback |
| Audio capture | Mic and meeting audio on separate tracks: "Me" is the user. The meeting track is split by voice |
| In person | Others spoke in the room (`MeetingMeta.inPerson`, else on when the meeting audio is silent: `splitsMic`): the mic track is split by voice too, its voices take the letters after the meeting track's (`MergedTranscript.roomVoices`), and the resolver gives the user's name to one of them, with each room voice's loudness as a hint (the user is usually closest). The ordinary resolver prompt stays word for word |
| Screenshots | Every screen, at most one per screen every 2 s, and only while the meeting audio has sound (plus 1 s). Claude reads ~6 moments per voice to spot the speaking indicator: on the screen with the most screenshots first, and on the next only where it sees no meeting. The unused ones are deleted after naming |
| Echo cancellation | **Off by default**: it turns down the meeting audio by ~8 dB. The merge step drops echoed lines instead |
| Cloud | Nothing leaves the Mac until the user clicks Transcribe or Generate Summary. Stop only saves |
| Upload | The mic track is sent without its pauses over 1.5 s (under −40 dBFS; 0.4 s kept on each side, 0.3 s left in their place): 59% less mic audio, 29% less in all. Word times are mapped back (`TimeMap`). The meeting track is sent whole: cut, Scribe garbled names and English terms it got right uncut (README findings) |
| Speaker names | The user's names are facts for the resolver. A name is set for the whole voice or for one block |
| Summary | English by default; another language can be picked (`summaryLanguage`, recorded in `SummaryInputs.language`). The English prompt is word for word the old one, and a new language doesn't mark summaries out of date: Regenerate rewrites one. Exported headings stay in English |
| Output | The in-app library (one window), plus one Markdown file per exported meeting, in the folder picked in Settings. Exporting is its own action; generating a summary doesn't export |
| Exported | `export.json` alone marks a meeting exported: another tool may empty the export folder |
| Timing | Everything runs after the meeting. No live captions |
| "Me" | Always the user, from settings. Falls back to the Mac account's full name. Never given to another speaker, nor to a meeting-audio voice; in person, to one room voice |
| Window | One window: compact and floating while recording, the full library after Stop. Hidden from screen sharing only while recording |
| Distribution | For the user's own use: no App Store, no sandbox |

## Code map (about 8,800 lines, plus 1,500 of tests)

- `Sources/AudioBotCore/`
  - **Recording/**
    - `RecordingSession.swift`: starts the three captures on one clock; `setParticipants()` and `setTitle()` save to meta.json immediately; `takeLevels()` for the live meter.
    - `MicRecorder.swift`: AVAudioEngine, optional echo cancellation.
    - `SystemAudioTap.swift`: Core Audio process tap, global or per app.
    - `ScreenSampler.swift`: ScreenCaptureKit JPEGs, one stream per screen (the screens there at the start), at most every `RecordingOptions.screenshotInterval` (2 s) per screen, only while `AlignedAudioWriter.hadSound` says the meeting track had sound in the last second; leaves out AudioBot's own windows. Screen 1 is the main screen (`000123456.jpg`), the others get a suffix (`000123456-2.jpg`).
    - `AlignedAudioWriter.swift`: mono 16 kHz CAF, padded so the file follows the clock.
    - `AudioEncoder.swift`: CAF to m4a.
    - `AudioProcesses.swift`: Core Audio process list (for auto-detect later).
  - **Transcription/**
    - `ElevenLabsProvider.swift`: the one in use. `formFields()` holds the language-hint rules.
    - AssemblyAI and Gladia providers, kept but unused.
    - `HTTP.swift`: retries and multipart.
    - `SilenceCut.swift`: finds the long pauses on the mic (`keptRanges`, from 20 ms peaks), writes the shortened m4a (`condense`, from the lossless .caf when there is one), and `TimeMap`, which maps times in the sent file back to the recording. `Transcript.remapped` applies it.
    - `TrackTranscription.swift`: sends one track, cut or not, split by voice or not. The one upload path for the pipeline and the CLI. A meeting track with no sound at all (peak 0) isn't sent.
  - **Pipeline/**
    - `MeetingPipeline.swift`: transcribe, merge, screenshots (then `pruneUnusedFrames`), resolve. Each step is cached on disk and skipped when done. The mic is transcribed again when its `splitByVoice` no longer matches `splitsMic`, and a new transcript deletes the resolver's names. `MeetingPipeline.standard(...)` builds it from the settings and keys (used by the app and the CLI).
    - `MeetingContent.swift`: everything about one meeting read from its folder (meta, transcript, resolver names, the user's edits, notes, summary, export record); the named transcript; the summary's inputs.
    - `TrackMerger.swift`: interleaves "Me" (or the room's voices, `roomLabels`) with A/B/…, drops echoes.
    - `RoomVoices.swift`: `RoomLoudness`, each room voice's median level on the mic (from `SilenceCut.peaks`).
    - `FramePicker.swift`, `SpeakerNamer.swift`, `SpeakerVoting.swift`: screenshot votes. The picker picks moments, then each screen's screenshot of them; the namer tries the screens in turn (`FrameAnalysis.showsMeeting`).
  - **Claude/**
    - `AnthropicClient.swift`: set `AUDIOBOT_DEBUG_CLAUDE_DIR` to dump raw answers.
    - `FrameAnalyzer.swift`: one screenshot to the active speaker.
    - `SpeakerResolver.swift`: final names from the whole transcript plus all hints. Validated in code; retried once if an answer is incomplete. The user's voice names come in as `confirmedNames` (facts). With room voices, `inPersonSystemPrompt` and the user's name allowed on a room voice.
    - `Summarizer.swift`: the summary (structured output), in the settings' language. Raise `promptVersion` when the prompt changes (in English, the prompt must stay word for word, or every summary goes out of date).
  - **Model/**
    - `MeetingFolder.swift`: the meeting folder and `MeetingMeta` with its stable `uid` and `splitsMic`; `retitled`, `updateMeta`, `notes.md`, `pruneFrames`, `provider`, `micTranscriptIsStale`.
    - `SpeakerEdits.swift`: the user's names (`speaker-edits-<provider>.json`), `SpeakerNaming` (block > voice > resolver > "Speaker A"), `NamedTranscript`, `Hashing`.
    - `Summary.swift`: `MeetingSummary`, `SummaryInputs` (out-of-date reasons; the title doesn't count), `SummaryFile` (`summary.json`).
    - `Transcript.swift`: also `splitByVoice` (nil in older files: only the meeting track was) and `SpeakerLabel`.
    - `Settings.swift`: `Person`, `AppSettings` (me, people, export folder, spoken languages, summary language; `providerSettings`), `ParticipantList`.
    - `Languages.swift`: the language codes offered (`spoken` for the speech service, `written` for summaries) and their English names.
  - **Library/** `MeetingLibrary.swift`: scans the meeting folders into `MeetingRow`s (fills in missing uids). `exported` comes from `export.json`; `exportFile` is the file only while it's still there.
  - **Export/** `MarkdownExporter.swift`: the `.md` file (one fixed shape, documented in the README), `ExportRecord` (`export.json`), `ExportState` (compares a fresh render with the hash saved at export); replaces its own earlier file, leaves one the user edited.
  - **Import/** `AnarlogImport.swift`: stereo Anarlog recordings into two tracks, details through Anarlog's own CLI.
  - **Util/** `Secrets.swift` (Keychain), `Util.swift` (`JSONFiles`, `TimeFormat`, …).
- `Sources/AudioBotApp/`: the menu bar app (SwiftUI `MenuBarExtra`, `.menu` style) and its one window.
  - `AudioBotApp.swift`: the scene; `MenuBarCheck` logs where macOS put the icon.
  - `AppController.swift`: owns the models and the window (`AppController.shared`); `AppDelegate` (quit saves a recording, asks before cutting a job); the test launch arguments.
  - `RecorderModel.swift`: recording state, the session, timer, `LevelHistory`, settings.
  - `LibraryModel.swift`: the list, the selection (by uid), tab and list state, export; `OpenMeeting` (typed fields saved through the session while live, through `updateMeta` after; speaker edits); `FolderWatcher` (FSEvents on the meetings folder only).
  - `JobCenter.swift`: transcribe / name again / summarize, one per meeting, off the main thread.
  - `PlayerModel.swift`: AVPlayer on a composition of both tracks; the block being heard.
  - `MainWindow.swift`: the window controller (Dock policy, floating while recording, compact/full widths) and the main view, list, record button (toolbar, icon only so it fits the compact window), recording strip, export button, play bar.
  - `MeetingTab.swift`, `TranscriptTab.swift`, `SummaryTab.swift`, `Components.swift` (chips, people editor, flow layout, level graph, speaker colors), `SettingsView.swift` (four tabs: General, with open at login (`SMAppService.mainApp`) and the export folder; People, with you and the people table; Languages; API Keys).
  - `MenuView.swift`: the menu, and `MenuBarLabel` (the menu bar glyph drawn in code as an 18 pt template; the red dot and clock while recording).
  - `Info.plist`: LSUIElement, usage strings, `CFBundleIconFile`.
- `Sources/audiobot-cli/AudioBotCLI.swift`, the commands:
  - Recording and processing: `record`, `process`, `import-anarlog`.
  - Single steps: `transcribe`, `merge`, `name-speakers`, `resolve-speakers`, `participants`.
  - Debugging: `analyze-frame`, `processes`, `windows`, `cut-report` (what the silence cut would send; sends nothing).
  - Summary: `summarize`, `export`. Clean-up: `prune-frames`.
  - Setup: `keys`, `settings` (`me`, `person`, `forget`).
- `Assets/`: `AppIcon.svg` (the source; macOS grid: an 824 plate at 100 from the edges), `AppIcon-16.svg` (the same mark on whole pixels for 16x16), `AppIcon.icns` (rendered by `scripts/make-icon.sh`, copied into the app by `build-app.sh`).
- `scripts/build-app.sh`: builds `build/AudioBot.app`, signed with the "Apple Development" certificate if there is one, which keeps the app's permissions across rebuilds.
- `scripts/build-cli.sh`: builds the CLI and signs it the same way, so the Keychain's "Always Allow" survives rebuilds. Run it after `swift build`/`swift test`, which leave the CLI ad-hoc signed.
- `scripts/synthetic-meeting/run.sh <dir>`: a fake 53 s bilingual meeting with known speakers and Meet-style screenshots. An end-to-end test for a few cents.

## Gotchas

- **Keychain prompts.** `swift build`/`swift test` leave the CLI ad-hoc signed, so after a rebuild, reading the Keychain can pop up a macOS dialog that blocks a non-interactive command. Run `scripts/build-cli.sh` after building: with the developer signature, "Always Allow" sticks. For automated runs, put the keys in environment variables, for example from a `chmod 600` file in a scratch folder that you delete afterwards.
- **Don't rebuild while a batch runs.** `swift build`/`swift test` relink `.build/debug/audiobot-cli`; avoid that while a batch is running from that binary. `scripts/build-app.sh` builds in release and is safe.
- **Before quitting or rebuilding the app, check that no recording is in progress:** every meeting's `meta.json` has an `endedAt`.
- **Relaunching the app:** quit it first (`osascript -e 'quit app id "com.audiobot.app"'`, then wait for the process to end). `open` on a running app only brings it forward, and opening while it quits fails with `-600`.
- **The app's look depends on its SDK stamp.** SwiftPM stamps the binary's SDK version as its deployment target (15.0), and macOS then runs it in the older pre–Liquid Glass look. In that look on macOS 27, the toolbar's detail section starts 2 pt left of the list's divider. `scripts/build-app.sh` re-stamps the binary with `vtool` using the real SDK version. Check with `otool -l build/AudioBot.app/Contents/MacOS/AudioBot | grep -A4 LC_BUILD_VERSION`.
- **Resizing the window from code** must happen outside any animated SwiftUI change. Inside one, SwiftUI animates the window's size too (`NSHostingView.updateAnimatedWindowSize`), against AppKit, and the two loop until AppKit stops the app ("more Layout Window passes than there are views in the window"). `MainWindowController.fitWidthToList` resizes in `withTransaction(Transaction(animation: nil))`, and when the list is hidden, only after it has slid away. To try window behavior without touching the running app, build a copy with another bundle id: it keeps its own settings and window frame.
- **Checking the app visually:** launch it with `--capturable-window` (plus `--show-meetings <folder> --tab …`, `--show-settings general|people|languages|keys` or `--record-for N`), find the window ID with `CGWindowListCopyWindowInfo` from JXA (`osascript -l JavaScript`), and `screencapture -x -o -l <id>`. Without that flag the window refuses capture while recording (`sharingType = .none`). Browser tools are of no use here. To see the app icon as macOS draws it, render `NSWorkspace.shared.icon(forFile:)` to a PNG.
- **Logs:** `log` is a zsh builtin; use `/usr/bin/log show --predicate 'subsystem == "com.audiobot.app"'`.
- **Test recordings:** the `--record-for` checks write real meeting folders. Delete them afterwards.
- **The menu bar is crowded** on a MacBook with a notch: macOS hides new icons first.
- **macOS 27 audio:**
  - The tap's aggregate device must hold **only the tap**, with no output sub-device, or it goes silent when echo cancellation is on.
  - Echo cancellation must be enabled on the **output node before the input node**, or start fails with `-10875`.
- **ElevenLabs language hints:**
  - `secondary_language_codes` **without** `language_code` returns 500.
  - The list must repeat the form field once per code. A JSON array in one field is silently ignored.
  - With hints set, the reported language is always the main one.
- **Scribe's `infer_speaker_names`** only hears the meeting track, so it often pins the user's own name on a remote voice (4 of 8 real meetings). `SpeakerResolver.filterGuesses` drops it. On a split mic (in person) it runs too, and the user's name on a room voice is kept.
- **Transcribing the mic again resets the user's names** (speaker edits): their `basis` hashes both transcripts. The screenshot votes stay good: the meeting track's letters don't change, and room voices are never looked for on screen.
- **The mic's raw ElevenLabs answer is in the sent file's time.** `stt-<provider>-mic.cut.json` maps it back; `transcript-*-mic.json` is already in recording time. Nothing reads the raw answers.
- **AAC at 16 kHz mono tops out at 48 kbps.** 56 kbps and up fail with error 560226676 (`!fmt`).
- **Claude answers:** the resolver once got an answer covering only one voice. `SpeakerResolver.gaps()` and the retry handle that. Keep `fallbacks: "default"` and the `server-side-fallback-2026-07-01` beta header on Opus 5.5 calls.
- **Permissions:**
  - The app (`com.audiobot.app`) has its own Microphone and Screen & System Audio Recording permissions, separate from the terminal's.
  - After the user grants Screen Recording, macOS quits and reopens the app. A recording in progress is lost: no end time, no `.m4a`, no frames.
- **Open at login** (`SMAppService.mainApp`) registers the app bundle that is running, normally `build/AudioBot.app`. It needs a bundle: the bare `.build` executable can't register. macOS may ask the user to approve it in System Settings → Login Items (`.requiresApproval`).
- **The export folder can be emptied by another tool** (the user's notes system ingests the files). Don't tie anything but "Show in Finder" to the file still being there.
