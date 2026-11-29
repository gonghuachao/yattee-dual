#!/bin/bash
set -eu
exec python3 -B "$(dirname "$0")/ipad_playback_input.py" taps
