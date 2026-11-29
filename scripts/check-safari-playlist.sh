#!/bin/bash
# Test the ordered draft deep link sent by the extension's Next button.
# check-safari-share.py separately exercises Safari, the extension and Home selection.
set -euo pipefail
exec python3 "$(dirname "$0")/check-safari-playlist.py"
