#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
say -v Samantha -r 165 -o .build/utterance.aiff "Open Safari and search Google for the best hotels in Rome. [[slnc 1600]] Scroll down. [[slnc 1400]]"
MEATPROXY_REPLAY="$PWD/.build/utterance.aiff" swift test --filter VoiceTests.testReplay
