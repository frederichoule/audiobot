# Roadmap

Where AudioBot stands, and what's left. `CLAUDE.md` has the code map and the decisions already made.

## By phase

- **Phase 0 (validation): done for ElevenLabs and naming.**
  - Recording works on macOS 27.
  - Scribe v3 and the speaker naming ran on the synthetic meeting and on 8 real meetings imported from Anarlog (3.8 h): 16 of 19 voices named. Results are in the README findings.
  - Not yet tested on a real AudioBot recording with screenshots: Meet, Teams, Zoom web, Gather, and screen sharing.
  - Not yet tested: recording only the browser's audio (`--app com.google.Chrome`).
- **Phase 1 (recorder app): mostly done.**
  - Done: menu bar icon, menu, Record/Stop, the one window, Settings (people, export folder, API keys), the app icon.
  - Missing:
    - a global hotkey;
    - permission onboarding, and detecting when the Screen Recording permission has lapsed;
    - settings for the model and retention.
- **Phase 2 (pipeline): done**, in the app (on click) and the CLI: transcribe, merge, screenshot votes, unused screenshots deleted, resolver with the user's names as facts, summary, Markdown export. Not done: an SQLite (GRDB) library.
- **Phase 3 (library UI): mostly done.** Missing: search across meetings, speaker evidence thumbnails, editing transcript words.
- **Phase 4 (auto-detect and calendar): not started.** The design (`MeetingDetector`, `CalendarHints`):
  - **Detect:** watch the Core Audio process list. `AudioProcesses` already reads it; see `audiobot-cli processes`. Act when an allowed app starts using the mic: Chrome, Safari, Arc, Edge, Brave, Firefox, Dia or Gather.
  - **Confirm:** check the window titles through `SCShareableContent` for Meet, Teams, Zoom or Gather, so dictation or voice messages don't count.
  - **Ask:** a notification ("Meeting detected in Google Meet. Record?") with Record and Ignore. Nothing records without a click.
  - **Auto-stop:** stop and save when that app hasn't used the mic for about 60 s.
  - **Calendar:** EventKit finds the event that overlaps the recording, and its title and attendees fill the title and `meta.participants`. This needs the Google account in System Settings → Internet Accounts.
  - **To decide:**
    - which apps count;
    - whether a detected meeting records only the browser's audio (`--app com.google.Chrome`, not tested yet) rather than everything the Mac plays;
    - the auto-stop delay, and whether to ask before stopping.
- **Phase 5 (voiceprints): not started.**
  - Options: FluidAudio on the Mac, or ElevenLabs' `use_speaker_library`.
  - `use_speaker_library` can't be combined with `infer_speaker_names` in the same request.
- **Phase 6 (hardening): not started.**
  - Retention: screenshots are deleted after naming (only the ~18 used stay). The raw `.caf` audio stays (~100 MB for 26 min, both tracks) next to the `.m4a`.
  - Retries, cost display. Transcripts record `sentDuration` (what was billed) since the mic silence cut.
  - Screens connected during a recording are not captured: only those there when it starts.

## Not in the plan yet, but needed

- **Long meetings:** Scribe is one synchronous request (the HTTP timeout is 600 s). 64 minutes took 84 s, so this is fine for now. Use `webhook=true` or chunking if 2-hour meetings fail.
- **Hybrid meetings:** someone in the room with the user, or speakers without headphones, gets labelled "Me". The mic track may need voice separation.
- **Recording notice for participants:** some may be in all-party-consent places.
- **Screenshot privacy:** whole-screen frames catch other windows, and some go to Claude. With several screens, a screen without the meeting goes too when Claude tries it first. Consider cropping to the meeting window.

## Not checked yet (needs clicks)

- Transcribe from the app on a new recording; the first use may show one Keychain prompt for the app ("Always Allow").
- Naming a voice, one block, "Name the Speakers Again".
- Generate / Regenerate, the out-of-date banner, Copy as Markdown, choosing the export folder.
- Playback and click-to-play.
- Editing the title of a past meeting (renames the folder) and Move to Trash.

## Known small things

- Meetings imported from Anarlog show "Untitled note" as their title.

## Open questions

1. Are the names given on the 8 imported meetings right? Especially the medium and low ones; the Transcription tab shows them.
2. Delete the raw `.caf` audio once the `.m4a` is written (saves ~100 MB per half hour)?
3. The Phase 4 decisions above.
