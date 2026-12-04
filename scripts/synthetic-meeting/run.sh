#!/bin/sh
# Builds a fake 53-second bilingual stand-up with known speakers, for end-to-end tests:
#   Marc Lavoie (French voice), Julie Chen (English voice) on the meeting track, "Me" on the mic track,
#   and one Meet-style screenshot per second with a blue ring on whoever is talking.
# Usage: scripts/synthetic-meeting/run.sh <output-dir>
# Then:  audiobot-cli transcribe <output-dir>/meeting --provider elevenlabs
#        audiobot-cli name-speakers <output-dir>/meeting --provider elevenlabs
# Expected: A → Marc Lavoie, B → Julie Chen. The script with timings is in <output-dir>/timeline.json.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:?usage: run.sh <output-dir>}
mkdir -p "$out/work" "$out/meeting/frames" "$out/meeting/analysis"
python3 -I "$here/make_audio.py" "$out"
swiftc -O "$here/frames.swift" -o "$out/work/frames"
"$out/work/frames" "$out"
rm -rf "$out/work"
echo "Meeting folder: $out/meeting"
