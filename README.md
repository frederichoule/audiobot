# AudioBot

<img src="Assets/AppIcon.svg" width="96" alt="AudioBot icon: waveform bars that turn into lines of text">

A Mac menu bar app that records online meetings and turns each one into:

- a **transcript with real speaker names**, and
- a **summary**, in English or the language you pick: key points, decisions, action items with owners, open questions,

then exports it as one Markdown file. It is built for meetings held in a browser (Google Meet, Teams, Zoom) or in Gather, in French and English, often mixed within a sentence.

Speech-to-text is ElevenLabs Scribe v3. Claude names the speakers and writes the summary. Nothing leaves the Mac until you click **Transcribe**.

## Requirements

- macOS 15 or later (developed on macOS 27, Apple silicon), and Xcode with Swift 6.
- An **ElevenLabs** API key (transcription) and an **Anthropic** API key (speaker names and summary).
- Optional: an "Apple Development" signing certificate. With one, macOS keeps the app's permissions across rebuilds; without it the app is signed ad hoc.

## Build and run

```sh
scripts/build-app.sh        # builds build/AudioBot.app
open build/AudioBot.app
```

## First run

1. **Settings…** (⌘, from the menu bar icon), in four tabs:
   - **General:** **Open at login**, and the folder where exported meetings go (also asked the first time you export).
   - **People:** first you: your name as it appears in meeting invites, and the nicknames people use for you. Your microphone is you (unless others spoke in the room, see below), and your name is never given to anyone else. It defaults to the Mac account's full name. Then the people you meet, in a table you edit in place: name, nicknames ("Jo" for Jonathan), and how many meetings list them and when the last one was. Listing them in a meeting is then quick, and the nicknames help name speakers. Anyone you list in a meeting is added here.
   - **Languages:** the languages spoken in your meetings, for the transcription: detected by default, or a main language and others (French, then English and Spanish). And the language summaries are written in: English by default. A new language applies to the next summaries; **Regenerate** rewrites one already written. The headings in exported files stay in English.
   - **API Keys:** saved in the Keychain.
2. **Permissions:** the first recording asks for **Microphone** and **Screen & System Audio Recording**. After granting screen recording, quit and reopen the app.
3. **Can't see the icon?** On a MacBook with a notch, macOS hides menu bar icons that don't fit, and a new app's icon goes first. Hold ⌘ and drag other icons out to make room.

## Using the app

AudioBot lives in the menu bar. While its window is open, it also shows in the Dock and ⌘-Tab.

- **Icon:** the AudioBot mark when idle, faded while a recording starts or is saved, and a red dot with a timer while recording.
- **Menu:** **Record/Stop** (⌘R), **Show Meeting** (while recording), **Meetings**, **Last Meeting**, **Settings…** (⌘,) and **Quit** (⌘Q). Quitting saves a recording in progress first, and asks before cutting a transcription or summary short.

**One window, two modes.**

- **While recording:** Record, in the menu or as the red button in the window's toolbar (⌘R while the window is in front), opens it compact, in the top-right corner the first time. It shows the status (red dot, timer, the live audio level, **Stop**), the title, the people and your notes, all saved as you type. The pin keeps it above other windows (on by default). It is kept out of screen sharing and out of AudioBot's own screenshots.
- **After Stop:** the same window stays on the meeting. It stops floating, the folder is renamed after the title, and the **Transcription** and **Summary** tabs unlock.
- **The list:** the toolbar's sidebar button shows the meetings, grouped by day, with their status (Recording, Not transcribed, Transcribed, Summary). A green dot marks the exported ones. Right-click: Export (or Export Again), Show Export in Finder, Show in Finder, Move to Trash. While recording, browsing another meeting keeps a red "Recording · Stop" strip at the top.

**The tabs.**

- **Meeting:** title, people, notes, date and length.
- **Transcription:** **Transcribe** sends the audio to ElevenLabs, then a few screenshots and the transcript to Claude to name the speakers. Then the transcript by block: click a block to hear it; click a name to fix who said it, for **the whole voice** or **only this block**. **Name the Speakers Again** asks Claude again with the meeting's people; your own choices stay, as facts.
- **Others spoke in the room** (Transcription tab): for an in-person or hybrid meeting, your microphone is split by voice too. It's on by itself when the meeting audio is silent. Changed after transcribing, it offers **Transcribe My Microphone Again** (the names you chose are reset). One of the room voices is you: Claude picks it, and **Me** in a voice's menu fixes it.
- **Summary:** **Generate Summary**, in the language picked in Settings (English by default). A banner says when it's out of date, and why. **Copy as Markdown**, and **Use It** for the suggested title.
- **Play bar** under the tabs: play, back 10 s, position, speed.

**Export** (toolbar) saves the meeting as one Markdown file in the export folder. It then shows **Exported** (click to show the file in Finder), or **Update Export** once the title, people, notes, names or summary changed. Exporting never replaces a file you edited without asking. If another tool picks the files up from the export folder, the meeting still counts as exported.

## How it works

1. **Recording:** three captures on one clock: your microphone, what the meeting app plays (a Core Audio process tap), and screenshots. Screenshots of every screen are taken at most every 2 s per screen, only while the others talk and the screen changed. Your voice and theirs stay on separate tracks, so "Me" is always you, unless others spoke in the room.
2. **Transcription:** ElevenLabs Scribe v3 transcribes both tracks, and splits the meeting track by voice (Speaker A, B, …). Your mic track is sent without its long pauses (over 1.5 s), which cuts what's billed by about 30%; the word times are moved back to the recording's afterwards. In an in-person or hybrid meeting, the mic track is split by voice too.
3. **Merge:** both tracks are interleaved. Mic lines that only echo the meeting audio are dropped. The room's voices take the letters after the meeting audio's (remote A and B, room C and D).
4. **Screenshots:** Claude reads about 6 screenshots per voice to spot who has the speaking indicator. With several screens, it reads the screen with the most screenshots first, and another screen's only where it sees no meeting. The screenshots not used are then deleted.
5. **Names:** Claude names each voice from the whole transcript (who answers to a name, who says goodbye when), the participant list, the screenshot votes and your corrections. In the room, it also gets how loud each voice is on your mic: you are usually the closest. The answer is checked in code: your name is never given to a remote voice, and a name goes to one voice unless two voices are the same person.
6. **Summary:** Claude writes the summary, in the language picked in Settings, from the named transcript, the title, the people and your notes.

Every step is saved in the meeting's folder and skipped when it's already done, so a failed run can be started again without paying twice.

**What leaves the Mac, and when:** only after you click **Transcribe** or **Generate Summary**. The audio goes to ElevenLabs (your mic track without its long pauses); the transcript and a few screenshots go to Anthropic. Screenshots are of whole screens, so they can include other windows, and with several screens, one without the meeting can be sent too.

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

## Where things are saved

- **Meetings:** `~/Library/Application Support/AudioBot/meetings/`, one folder per meeting (below).
- **Settings:** `~/Library/Application Support/AudioBot/settings.json` (you, your people, the export folder).
- **API keys:** the Keychain, service `com.audiobot.api-keys`. Environment variables take precedence: `ANTHROPIC_API_KEY`, `ELEVENLABS_API_KEY`.

### Meeting folder layout

| File | Contents |
|---|---|
| `mic.caf` / `mic.m4a` | your microphone (16 kHz mono). The `.caf` is the crash-safe original; the `.m4a` is what gets uploaded |
| `sys.caf` / `sys.m4a` | what the meeting app played (the other participants) |
| `frames/000123456.jpg` | screenshot of the main screen at 123.456 s (`000123456-2.jpg`: screen 2). After the speakers are named, only the ones used are kept |
| `meta.json` | title, start and end times, audio source, screens, track levels, and who was in the meeting |
| `notes.md` | the notes typed in the meeting window |
| `speaker-edits-<provider>.json` | speaker names you chose, for a whole voice or one block. The pipeline never writes it, so naming again keeps them |
| `summary.json` | the summary, and what it was made from (to tell when it's out of date) |
| `export.json` | where the meeting was last exported, and a hash of what was written (to tell when the meeting changed since) |
| `transcript-<provider>-<track>.json` | normalized transcript (`stt-*.raw.json` is the provider's raw answer; for the mic, its times are in the shortened file that was sent, and `stt-*-mic.cut.json` maps them back) |
| `merged-<provider>.json` | both tracks interleaved, with echo lines dropped |
| `analysis/*.json` | Claude's reading of each screenshot (a cache: reruns don't pay twice) |
| `speakers-<provider>.json` | screenshot votes for each speaker label |
| `resolved-<provider>.json` | final names with confidence and evidence, the hints used, and any warnings |

All three captures use one clock. Frame N of each audio file is at N / 16000 seconds after the start, and gaps are filled with silence, so words and screenshots line up.

## Command-line tool

`audiobot-cli` runs the same steps as the app, from the terminal: useful for scripting, batches and debugging. The app doesn't need it. Both use the same meeting folders, settings and Keychain items, and each sees the other's changes.

```sh
scripts/build-cli.sh        # builds .build/debug/audiobot-cli and signs it, so the Keychain's "Always Allow" sticks
cli=.build/debug/audiobot-cli
```

The terminal you run it from needs its own Microphone and Screen & System Audio Recording permissions to record.

**Setup** (the same as the app's Settings):

```sh
pbpaste | $cli keys set anthropic           # copy the key first
pbpaste | $cli keys set elevenlabs
$cli keys status
$cli settings me "Your Name" --alias Nickname
$cli settings person "Jonathan Pelletier" --alias Jo --alias Joe
$cli settings languages fr,en               # spoken in your meetings, main one first; auto: detect (the default)
$cli settings summary-language fr           # summaries in French; en (the default), fr-CA, ...
$cli settings                               # show
```

**Recording and processing:**

```sh
# Record a meeting. Ctrl-C stops it.
$cli record --title "weekly sync" --participants "Jo, Alexandre Ouellet"   # names or saved nicknames
#    Optional: only the browser's audio (helper processes included), e.g. --app com.google.Chrome
#    `$cli processes` during a call shows which processes are using audio.

# Every step: transcribe, merge, read screenshots, name the speakers. Steps already done are
# skipped (--force redoes them); unused screenshots are deleted afterwards (--keep-frames keeps them).
$cli process <folder> --show 40
$cli process <folder> --in-person   # others spoke in the room: split the mic by voice (saved; --no-in-person undoes it)

$cli summarize <folder>             # the summary, and the Markdown file if an export folder is set; --language fr for once
$cli export <folder> --to ~/Notes   # export (again) as Markdown
$cli prune-frames <folder>          # delete unused screenshots of a meeting processed before

# One step at a time:
$cli transcribe <folder>            # both tracks in parallel; the settings' languages, or --languages fr,en|auto; --no-cut sends the whole mic track
$cli merge <folder>                 # "Me" (or the room's voices) plus Speaker A, B, ...
$cli name-speakers <folder>         # screenshot votes
$cli resolve-speakers <folder>      # final names, from the whole transcript and every hint
$cli participants <folder> --add "Jo"   # fix who was there, then run resolve-speakers again
$cli analyze-frame <folder>/frames/000123456.jpg   # check one screenshot
$cli cut-report <folder>...         # how much of the mic the silence cut would send (--keep <dir> saves it to listen to); sends nothing
```

**Meetings recorded with Anarlog:** Anarlog saves each meeting as stereo, with the mic on the left channel and the meeting audio on the right. `import-anarlog` splits that into AudioBot's two tracks, and keeps Anarlog's participant list as a hint. The meeting details are read through Anarlog's read-only CLI, as its `AGENTS.md` asks.

```sh
$cli import-anarlog --since 2026-11-30      # or give Anarlog meeting IDs
$cli process ~/Library/Application\ Support/AudioBot/meetings/2026-*
```

## Development

```sh
swift build && swift test   # unit tests: everything that needs no permissions or network
scripts/make-icon.sh        # after changing Assets/AppIcon.svg: renders Assets/AppIcon.icns
```

- **Checking the app without clicking** (test-only launch arguments):
  - `open build/AudioBot.app --args --record-for 10` records for 10 seconds at launch, then stops.
  - `--show-meetings <folder name> [--tab meeting|transcript|summary]` opens the window on a meeting.
  - `--show-settings [general|people|languages|keys]` opens Settings on that tab.
  - `--capturable-window` lets `screencapture -l <window id>` capture the window.
- **Logs:** `/usr/bin/log show --last 5m --predicate 'subsystem == "com.audiobot.app"'` (it also says where macOS put the menu bar icon).
- **End-to-end test without a real meeting:** `scripts/synthetic-meeting/run.sh <dir>` builds a fake 53-second bilingual stand-up with known speakers: Marc (a French voice) and Julie (an English voice) on the meeting track, "Me" on the mic track, and one Meet-style screenshot per second with a ring on whoever talks. Run `transcribe` and `name-speakers` on `<dir>/meeting`; the expected result is A → Marc Lavoie and B → Julie Chen. A full run costs a few cents.
- AssemblyAI and Gladia providers are in the code but unused and not evaluated.

## Findings (macOS 27.2, M4)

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
- **Silence cut, tested 2026-12-11 on 24 real meetings (23.6 h of tracks):**
  - **Half of what was sent was silence.** The mic track is 79% silence (you listen while the others talk), the meeting track 29%.
  - **The mic cut:** pauses over 1.5 s under −40 dBFS, keeping 0.4 s on each side and leaving 0.3 s in their place. It sends 59% less mic audio (11.8 h → 4.9 h, 29% less in all), and 4 of the 30,500 words Scribe had heard fall inside a cut. Word times come back within 10 ms.
  - **Scribe isn't fully repeatable.** The same file sent twice differed by 0.7–1.5% of its words, and a re-encoded copy by 2.5%.
  - **The meeting track is sent whole.** Cut, it would only have saved 16%, and on a test meeting 4–5.4% of its words changed: twice as many slips into English, and garbled names and English terms that the uncut runs agreed on. Cutting from the lossless .caf at 48 kbps instead of the .m4a didn't help.
  - **On the mic, the cut changed 3–10% of the words**, mostly repeated words and fillers kept in one version and not the other. Not judged by ear.
- **Speaker naming on 8 real meetings (3.8 h, mostly French, 1 to 4 other people each):**
  - 19 voices on the meeting tracks. 16 named: 11 with high confidence (they answered to their name, or the screenshot-free cues agreed), 4 medium (elimination with the participant list), 1 low (a person not on the list, from one cue).
  - 3 left unresolved, all reasonably:
    - Two people on the participant list, and nothing in the transcript tells them apart. Screenshots or a corrected list would.
    - A video played during the call, narrated by a synthetic voice. It was correctly not treated as a person.
    - Someone who only said "Yep".
  - One person split into two voices by Scribe was spotted and merged.
  - **Scribe pinned your own name on a remote voice in 4 of the 8 meetings.** All 4 were dropped by the filter.
  - Time per meeting: transcription 7–84 s per track, naming 3–13 s.
- **First real meeting (22 min, French, 3 people, 2 remote):**
  - Voices: the 2 remote voices were kept apart. The departing participant's label goes silent right when they say goodbye.
  - Words: Quebec French and the English words in it came through well. The main errors are proper nouns and product names.
  - **Scribe's name guesses are wrong for names said to you.** When someone on the call says your name to you, Scribe hears only the meeting track and pins your name on one of the remote voices. The resolver drops your own name from Scribe's guesses on the meeting track.
  - **The merged transcript plus the participant list was enough to name everyone.** The clues: who answers when addressed by name, who says goodbye when, and elimination. This worked without screenshots, so the resolver gets the full merged transcript.
- **Synthetic meeting, Scribe v3 + Claude:**
  - Voices: both speakers separated with no mistakes.
  - Names: Scribe's guesses from the conversation were right (A=Marc, B=Julie). Claude named both from 6 screenshots in 5.6 s, 3 out of 3 each.
  - Weak spot: English spoken by the French voice. One English sentence came out as French nonsense, and "stand-up" became "startup". No language hint fixed it.

## License

MIT. See [LICENSE](LICENSE).
