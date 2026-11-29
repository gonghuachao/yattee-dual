#!/bin/bash
set -eu
# The hosted Swift test populates the actual home shelf and waits for this physical tap.
coffee=0
offline=0
preview=0
pip_home=0
attempt=0
while true; do
    container=$(xcrun simctl get_app_container "$IPAD_SIMULATOR" com.gonghuachao.yattee.dual data 2>/dev/null || true)
    if (( coffee == 0 )) && test -f "$container/Documents/tap-cold-brew"; then
        if (( attempt == 0 || attempt == 15 )); then axe describe-ui --udid "$IPAD_SIMULATOR" || true; fi
        ((attempt+=1))
        if axe tap --udid "$IPAD_SIMULATOR" --label "The Cold Brew Recipe You Should Be Making"; then
            coffee=1
        fi
    fi
    if (( preview == 0 )) && test -f "$container/Documents/cold-brew-preview-ready"; then
        if xcrun simctl io "$IPAD_SIMULATOR" screenshot "$RUNNER_TEMP/cold-brew-bilingual.png"; then
            touch "$container/Documents/cold-brew-preview-taken"
            preview=1
        fi
    fi
    if (( offline == 0 )) && test -f "$container/Documents/tap-completed-download"; then
        item=$(cat "$container/Documents/tap-completed-download")
        if axe tap --udid "$IPAD_SIMULATOR" --id "download.play.$item"; then
            offline=1
            sleep 3
            axe describe-ui --udid "$IPAD_SIMULATOR" > "$RUNNER_TEMP/after-download-tap.json"
            jq -c '[.. | objects | .AXLabel? | strings | select(length>0)] | unique' "$RUNNER_TEMP/after-download-tap.json"
        fi
    fi
    if (( pip_home == 0 )) && test -f "$container/Documents/press-home-for-pip"; then
        if axe button home --udid "$IPAD_SIMULATOR"; then
            # SpringBoard now owns the screen. AVKit's system callback, recorded
            # inside the app, is the evidence that a PiP window actually started.
            sleep 4
            xcrun simctl io "$IPAD_SIMULATOR" screenshot "$RUNNER_TEMP/system-pip-home.png" || true
            xcrun simctl launch "$IPAD_SIMULATOR" com.gonghuachao.yattee.dual
            touch "$container/Documents/returned-from-pip-home"
            pip_home=1
        fi
    fi
    if (( coffee && offline && pip_home )) && { (( preview )) || test -f "$container/Documents/cold-brew-verified"; }; then exit 0; fi
    sleep 1
done
axe describe-ui --udid "$IPAD_SIMULATOR"
exit 1
