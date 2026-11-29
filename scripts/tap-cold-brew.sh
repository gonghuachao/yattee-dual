#!/bin/bash
set -eu
# The hosted Swift test populates the actual home shelf and waits for this physical tap.
attempt=0
while true; do
    container=$(xcrun simctl get_app_container "$IPAD_SIMULATOR" com.gonghuachao.yattee.dual data 2>/dev/null || true)
    if test -f "$container/Documents/tap-cold-brew"; then
        if (( attempt == 0 || attempt == 15 )); then axe describe-ui --udid "$IPAD_SIMULATOR" || true; fi
        ((attempt+=1))
        if axe tap --udid "$IPAD_SIMULATOR" --label "The Cold Brew Recipe You Should Be Making"; then
            exit 0
        fi
    fi
    sleep 1
done
axe describe-ui --udid "$IPAD_SIMULATOR"
exit 1
