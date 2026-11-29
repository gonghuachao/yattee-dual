#!/bin/bash
set -eu
dev=$IPAD_SIMULATOR
out="$RUNNER_TEMP/preview"
title="The Cold Brew Recipe You Should Be Making"
for ((i=0; i<1800; i++)); do
    area=$(xcrun simctl get_app_container "$dev" com.gonghuachao.yattee.dual data 2>/dev/null || true)
    if test -f "$area/Documents/tap-cold-brew"; then
        if axe describe-ui --udid "$dev" | grep -F "$title" >/dev/null; then
            sleep 2
            xcrun simctl io "$dev" screenshot "$out/home.png"
            axe tap --udid "$dev" --label "$title" && break
        fi
    fi
    sleep 1
done
for ((i=0; i<110; i++)); do
    if test -f "$area/Documents/cold-brew-verified"; then
        for n in 1 2 3; do
            xcrun simctl io "$dev" screenshot "$out/player-$n.png"
            sleep 2
        done
        exit 0
    fi
    sleep 1
done
exit 1
