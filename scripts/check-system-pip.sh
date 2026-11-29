#!/bin/bash
set -eu
sim="$IPAD_SIMULATOR"
app=com.gonghuachao.yattee.dual
container=$(xcrun simctl get_app_container "$sim" "$app" data)
# Warm the input driver before playback so the 30-second movie is still playing at Home.
axe describe-ui --udid "$sim" >/dev/null || true
for _ in {1..180}; do
    if test -f "$container/Documents/press-home-for-pip"; then
        axe button home --udid "$sim"
        sleep 4
        xcrun simctl io "$sim" screenshot "$RUNNER_TEMP/system-pip-home.png"
        xcrun simctl launch "$sim" "$app"
        touch "$container/Documents/returned-from-pip-home"
        exit 0
    fi
    sleep 1
done
echo "Timed out waiting for the playing app to request Home" >&2
exit 1
