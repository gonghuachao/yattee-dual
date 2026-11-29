#!/bin/bash
set -eu
driver=$1
pid=$2
for _ in {1..120}; do
    if test -f "$RUNNER_TEMP/ipad-input-$driver.ready"; then exit 0; fi
    if ! kill -0 "$pid" 2>/dev/null; then
        echo "The $driver input driver exited before the simulator was ready" >&2
        exit 1
    fi
    sleep 1
done
echo "The $driver input driver did not confirm a working simulator input connection" >&2
exit 1
