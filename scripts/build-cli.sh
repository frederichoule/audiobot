#!/bin/sh
# Builds .build/debug/audiobot-cli and signs it with your "Apple Development" certificate.
# A stable signature lets macOS remember "Always Allow" for the API keys in the Keychain; with the
# linker's ad-hoc signature, every rebuild looks like a new program and the Keychain asks again.
# Override with AUDIOBOT_SIGN_IDENTITY="<name>".
set -eu
cd "$(dirname "$0")/.."

swift build --product audiobot-cli
bin="$(swift build --show-bin-path)/audiobot-cli"
identity="${AUDIOBOT_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ { print $2; exit }')}"
if [ -n "$identity" ]; then
    codesign --force --sign "$identity" --identifier com.audiobot.cli "$bin"
    echo "Built $bin (signed with $identity)"
else
    echo "Built $bin (ad hoc: the Keychain will ask again after each rebuild)"
fi
