# AudioBot

A Mac app that records online meetings and produces a transcript with real speaker names and an English summary. This repo is at **Phase 0**: command-line tools to record real meetings and check ElevenLabs Scribe v3 and Claude on them before the app is built. Phase 0 uses ElevenLabs only. The AssemblyAI and Gladia providers stay in the code but are not being evaluated.

## Build and test

```sh
swift build          # builds .build/debug/audiobot-cli
swift test           # unit tests
```

## One-time setup

1. **Permissions.** The terminal app you run the tool from needs these permissions, in System Settings → Privacy & Security:
   - **Microphone**
   - **Screen & System Audio Recording**

   macOS asks the first time you record. If a track comes out silent, the tool warns you.
2. **API keys.** Copy each key to the clipboard, then save it in the Keychain:
   ```sh
   pbpaste | .build/debug/audiobot-cli keys set anthropic
   pbpaste | .build/debug/audiobot-cli keys set elevenlabs
   .build/debug/audiobot-cli keys status
   ```
   Environment variables work too: `ANTHROPIC_API_KEY`, `ASSEMBLYAI_API_KEY`, `GLADIA_API_KEY`, `ELEVENLABS_API_KEY`.

   The command-line tool is only ad-hoc signed, so after a rebuild macOS may ask whether `audiobot-cli` can read its Keychain items. Click **Always Allow**. The app itself will be signed properly, so it won't need this.
3. **You and the people you meet.** Your microphone is always you. Your name defaults to this Mac account's full name; set it to the one in your meeting invites, plus the names people call you, so it's never given to anyone else. Saving people you meet, with their nicknames, makes listing them quick and helps name speakers ("Jo" for Jonathan):
   ```sh
   .build/debug/audiobot-cli settings me "Your Name" --alias Nickname
   .build/debug/audiobot-cli settings person "Jonathan Pelletier" --alias Jo --alias Joe
   .build/debug/audiobot-cli settings            # show
   ```
   This is saved in `~/Library/Application Support/AudioBot/settings.json`. The app reads and edits the same file (Settings…).

## Menu bar app

```sh
scripts/build-app.sh        # builds build/AudioBot.app, signed with your Apple Development certificate
open build/AudioBot.app
```

AudioBot lives in the menu bar. While its window is open, it also shows in the Dock and ⌘-Tab.

- **Icon:** the AudioBot mark (waveform bars that turn into lines of text) when idle, faded while a recording starts or is saved. While recording it becomes a red dot with a timer.
- **Menu:** **Record/Stop** (⌘R), **Show Meeting** (while recording), **Meetings**, **Last Meeting**, **Settings…** (⌘,) and **Quit** (⌘Q). Quitting saves a recording in progress first, and asks before cutting a transcription or summary short.
- **One window, two modes.** It is always kept out of AudioBot's screenshots (what it covers is still captured). While recording, it also asks macOS to keep it out of screen sharing, which also blocks your own screenshots of it; the rest of the time you can capture it like any window.
  - **While recording:** Record opens it compact (meeting only, no list), in the top-right corner the first time. It shows the status (red dot, timer, a red line of the live audio level, **Stop**), the title, the people and your notes, all saved as you type. The pin keeps it above other windows while recording (on by default).
  - **After Stop:** the same window stays on the meeting. It stops floating, the folder is renamed `<date>-<title>`, and the **Transcription** and **Summary** tabs unlock.
  - **The list:** the toolbar's sidebar button shows or hides the meetings, grouped by day, with their status (Recording, Not transcribed, Transcribed, Summary). A green dot marks the meetings exported. Showing it widens the window; each width is remembered. Right-click: Export (or Export Again), Show Export in Finder, Show in Finder, Move to Trash. While recording, browsing another meeting keeps a red "Recording · Stop" strip at the top.
  - **Meeting tab:** title, people, notes, date and length. Leaving the title field renames the folder.
  - **Transcription tab:** **Transcribe** sends the audio to ElevenLabs, then a few screenshots and the transcript to Claude to name the speakers (nothing is sent before you click). Then the transcript by block: click a block to hear it; click a name to fix who said it, for **the whole voice** or **only this block**. **Name the Speakers Again** asks Claude again with the meeting's people; your own choices stay, as facts.
  - **Summary tab:** **Generate Summary** (in English: TL;DR, key points, decisions, action items, open questions). A banner says when it's out of date, and why. **Copy as Markdown**, and **Use It** for the suggested title.
  - **Play bar** under the tabs: play, back 10 s, position, speed.
  - **Export** (toolbar): saves the meeting as one Markdown file in the export folder (it asks for the folder the first time). It then shows **Exported** (click: show the file in Finder), or **Update Export** once the title, people, notes, names or summary changed. Exporting never replaces a file you edited without asking. A renamed meeting's earlier file is removed if nobody edited it.
- **Settings:** your name and nicknames, the people you meet, the **Export** folder (where exported meetings are saved), and the **API keys** (saved in the Keychain; the first time the app uses a key saved by the command-line tool, macOS asks: choose Always Allow).

Recordings use the same settings and folders as `audiobot-cli record`, and the CLI and the app see each other's changes.

To check the app without clicking (test-only launch arguments):
- `open build/AudioBot.app --args --record-for 10` records for 10 seconds at launch, then stops.
- `--show-meetings <folder name> [--tab meeting|transcript|summary]` opens the window on a meeting.
- `--capturable-window` lets `screencapture -l <window id>` capture the window.

- **Permissions:** the app asks for its own Microphone and Screen & System Audio Recording permissions the first time you record. They are separate from the terminal's. After granting screen recording, quit and reopen the app.
- **Crowded menu bar:** on a MacBook with a notch, macOS hides menu bar icons that don't fit, and a new app's icon is hidden first. Hold ⌘ and drag other icons out to make room. To see where macOS put the icon, run `log show --last 5m --predicate 'subsystem == "com.audiobot.app"'`.

## Phase 0 workflow

```sh
scripts/build-cli.sh              # builds the CLI and signs it, so the Keychain's "Always Allow" sticks
cli=.build/debug/audiobot-cli

# 1. Record a meeting. Ctrl-C stops it. Folders go to ~/Library/Application Support/AudioBot/meetings/
$cli record --title "weekly sync" --participants "Jo, Alexandre Ouellet"   # names or saved nicknames
#    Optional: only the browser's audio (helper processes included), e.g. --app com.google.Chrome
#    Run `$cli processes` during a call to see which processes are using audio.

# 2. Run every step: transcribe, merge, read screenshots, name the speakers.
#    Steps that already have results are skipped (--force redoes them). The screenshots the naming
#    step didn't use are deleted afterwards (--keep-frames keeps them).
$cli process <folder> --show 40

# 3. The English summary (summary.json), and the meeting's Markdown file in the export folder (or --to <dir>).
$cli summarize <folder>
$cli export <folder> --to ~/Notes   # export (again) as Markdown, e.g. after renaming speakers
$cli prune-frames <folder>          # delete unused screenshots of a meeting processed before

# Or one step at a time:
$cli transcribe <folder>          # ElevenLabs Scribe v3, both tracks in parallel; --languages fr,en for hints
$cli merge <folder>               # "Me" plus Speaker A, B, ...
$cli name-speakers <folder>       # screenshot votes (Claude reads about 6 frames per speaker)
$cli resolve-speakers <folder>    # final names, from the whole transcript and every hint (Claude)
$cli participants <folder> --add "Jo"   # fix who was there, then run resolve-speakers again
$cli analyze-frame <folder>/frames/000123456.jpg   # check one screenshot
```

### Meetings recorded with Anarlog

Anarlog saves each meeting as stereo, with the mic on the left channel and the meeting audio on the right. `import-anarlog` splits that into our two tracks, and keeps Anarlog's participant list as a hint for naming:

```sh
$cli import-anarlog --since 2026-11-30        # or give Anarlog meeting IDs
$cli process ~/Library/Application\ Support/AudioBot/meetings/2026-*
```

The meeting details are read through Anarlog's read-only CLI, as its `AGENTS.md` asks.

### End-to-end test without a real meeting

`scripts/synthetic-meeting/run.sh <dir>` builds a fake 53-second bilingual stand-up with known speakers:

- **Meeting track:** Marc (a French voice) and Julie (an English voice) talk, both mixing in the other language.
- **Mic track:** "Me".
- **Screenshots:** one Meet-style screenshot per second, with a blue ring on whoever is talking.

Run `transcribe` and `name-speakers` on `<dir>/meeting`. The expected result is A → Marc Lavoie and B → Julie Chen. A full run costs a few cents.

### What to check on real meetings

For a 5-minute stretch of each recording, write down who spoke when. Then check:

- **Words:** French/English accuracy, especially when the language switches mid-sentence. Compare the default run with one using `--languages fr,en` (see the findings below).
- **Voices:** whether one person was split into two labels, or two people were merged into one.
- **Names:** the share of utterances that `name-speakers` attributed to the right person (target: 90% or more), and whether Scribe's name guesses agree.

Test on Google Meet, Teams web, Zoom web and Gather, including one meeting with screen sharing.

## The exported Markdown file

One file per meeting, named `<yyyy-MM-dd> <HHmm> <title>.md`, always with the same shape:

```markdown
---
title: "Q1 roadmap review"                  # your title, else the summary's suggestion
date: 2026-12-01T14:00:12-05:00
duration_minutes: 26
people:                                      # you first, then the others
  - "Marie Tremblay"
  - "Julie Fortin"
audiobot_id: "0F3B2A9E-…"                    # stays the same when the meeting is renamed
source: AudioBot
tags: [meeting]
---

# Q1 roadmap review

## Summary
### TL;DR
### Key points
#### <topic>
### Decisions
### Action items                             # - [ ] task — **owner** (due)
### Open questions

## Notes

## Transcript

**[00:00:03] Richard Saint-Pierre:** …
```

A part with nothing in it yet says so in italics: `_No summary._`, `_No notes._`, `_Not transcribed._`, `_None._`.

## Meeting folder layout

| File | Contents |
|---|---|
| `mic.caf` / `mic.m4a` | your microphone (16 kHz mono). The `.caf` is the crash-safe original; the `.m4a` is what gets uploaded |
| `sys.caf` / `sys.m4a` | what the meeting app played (the other participants) |
| `frames/000123456.jpg` | screenshot at 123.456 s. Saved at most every 2 s, only while someone in the meeting is talking (and 1 s after), and only when the screen changed. After the speakers are named, only the ones used are kept |
| `meta.json` | title, start and end times, audio source, display, track levels, and who was in the meeting |
| `notes.md` | the notes typed in the meeting window |
| `speaker-edits-<provider>.json` | speaker names you chose, for a whole voice or one block. The pipeline never writes it, so naming again keeps them |
| `summary.json` | the summary, and what it was made from (to tell when it's out of date) |
| `export.json` | where the meeting was last exported, and a hash of what was written (to tell when the meeting or the file changed since) |
| `transcript-<provider>-<track>.json` | normalized transcript (`stt-*.raw.json` is the provider's raw answer) |
| `merged-<provider>.json` | both tracks interleaved, with echo lines dropped |
| `analysis/*.json` | Claude's reading of each screenshot (a cache: reruns don't pay twice) |
| `speakers-<provider>.json` | screenshot votes for each speaker label |
| `resolved-<provider>.json` | final names with confidence and evidence, the hints used, and any warnings |

All three captures use one clock. Frame N of each audio file is at N / 16000 seconds after the start, and gaps are filled with silence, so words and screenshots line up.

## Phase 0 findings so far (macOS 27.2, M4)

- **Process taps:** the tap's private aggregate device must hold **only the tap**. If it also contains the speakers, as in Apple's sample code, it goes silent as soon as mic echo cancellation is on.
- **Echo cancellation:** voice processing only starts if it is enabled on the **output node before the input node**. Otherwise you get error `-10875`.
- **Echo cancellation costs volume:** with it on, the meeting audio you hear drops by about 8 dB, even with ducking set to minimum. It is **off by default** (`--voice-processing` turns it on). The merge step drops mic lines that repeat what the meeting audio said at the same moment.
- **Built-in mic:** in a test at normal volume, it barely picked up the MacBook speakers.
- **Screenshot size:** about 270 KB each at 1920 px wide.
- **ElevenLabs language hints (`language_code`, `secondary_language_codes`),** tested 2026-12-03:
  - **Without `language_code`, `secondary_language_codes` fails.** The API answers 500 `service_unavailable` every time (3 out of 3). With `language_code` set, it answers 200. [ostt issue #129](https://github.com/kristoferlund/ostt/issues/129) reports the same, and ElevenLabs' [guide](https://elevenlabs.io/docs/eleven-api/guides/how-to/speech-to-text/batch/number-and-language-options) always sets `language_code`, but doesn't document the error.
  - **The list must repeat the form field once per code.** A JSON array in one field answers 200 but is **ignored**: the guide says it isn't accepted, and that unknown codes are skipped silently. Invalid codes are skipped silently too.
  - **With hints, the reported language is always the main one.** It stops being a real detection.
  - **No measurable gain on the synthetic meeting.** Word errors were 11.5–13.5% across auto-detect, `fr`+`en`, `en`+`fr` and the ignored JSON form. Repeating the same request varied by 1 point.
  - **So the default is auto-detect.** `--languages fr,en` sends `language_code=fr` plus `secondary_language_codes=en`, and secondary codes are never sent without a main language.
- **Speaker naming on 8 real Anarlog meetings (Nov 30 – Dec 3, 3.8 h, mostly French, 1 to 4 other people each):**
  - 19 voices on the meeting tracks. 16 named: 11 with high confidence (they answered to their name, or the screenshot-free cues agreed), 4 medium (elimination with the participant list), 1 low (a person not on the list, from one cue).
  - 3 left unresolved, all reasonably:
    - Two people on the participant list, and nothing in the transcript tells them apart. Screenshots or a corrected list would.
    - A video played during the call, narrated by a synthetic voice. It was correctly not treated as a person.
    - Someone who only said "Yep".
  - One person split into two voices by Scribe was spotted and merged.
  - **Scribe pinned your own name on a remote voice in 4 of the 8 meetings.** All 4 were dropped by the filter.
  - Time per meeting: transcription 7–84 s per track, naming 3–13 s.
- **First real meeting (an Anarlog recording, 22 min, French, 3 people, 2 remote):**
  - Anarlog's stereo file has the mic on the left channel and the meeting audio on the right, so it splits straight into our two tracks.
  - Scribe v3 took 27 s.
  - Voices: the 2 remote voices were kept apart. The departing participant's label goes silent right when they say goodbye.
  - Words: Quebec French and the English words in it came through well. The main errors are proper nouns and product names.
  - **Scribe's name guesses are wrong for names said to you.** When someone on the call says your name to you, Scribe hears only the meeting track and pins your name on one of the remote voices. The resolver must drop your own name from Scribe's guesses on the meeting track.
  - **The merged transcript plus the participant list was enough to name everyone.** The clues: who answers when addressed by name, who says goodbye when, and elimination. This worked without screenshots, so the resolver's Claude pass should get the full merged transcript.
- **Synthetic meeting, Scribe v3 + Claude:**
  - Voices: both speakers separated with no mistakes.
  - Names: Scribe's guesses from the conversation were right (A=Marc, B=Julie). Claude named both from 6 screenshots in 5.6 s, 3 out of 3 each.
  - Weak spot: English spoken by the French voice. One English sentence came out as French nonsense, and "stand-up" became "startup". No language hint fixed it. Real accented speech needs checking on real meetings.
