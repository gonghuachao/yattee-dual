#!/bin/bash
set -euo pipefail
sim="$IPAD_SIMULATOR"
app=com.gonghuachao.yattee.dual
tap() {
    for _ in {1..18}; do
        if axe tap --udid "$sim" --label "$1" >/dev/null 2>&1; then return 0; fi
        if [[ "$1" == "Import from Safari" ]]; then
            axe tap --udid "$sim" --label Open >/dev/null 2>&1 || true
        fi
        sleep 1
    done
    axe describe-ui --udid "$sim" >&2
    return 1
}
xcrun simctl terminate "$sim" "$app" 2>/dev/null || true
xcrun simctl launch "$sim" "$app" -AppleLanguages '(en)' -AppleLocale en_US
# The app is opened externally, exactly as when the separate Safari sends a page.
url=$(python3 - <<'PY'
from urllib.parse import quote, urlencode
import json
rows = [{"id": "c1UbW3cKGe0", "title": "First coffee card"}, {"id": "zjkBMFhNj_g", "title": "Second lecture card"}]
print("yattee-dual://recommended-home?" + urlencode({"rows": json.dumps(rows)}, quote_via=quote))
PY
)
xcrun simctl openurl "$sim" "$url"
tap 'Import from Safari'
tap 'Select videos'
tap 'Second lecture card'
tap 'First coffee card'
tap 'Arrange'
# The accessibility tree may enumerate background cards or duplicate each
# row. The persisted item order is the behavior the playlist actually uses.
tap 'Save'
container=$(xcrun simctl get_app_container "$sim" "$app" data)
python3 - "$container" <<'SQLTEST'
from pathlib import Path
import sqlite3, sys, time
folder=Path(sys.argv[1])/"Library"/"Application Support"
expected=["zjkBMFhNj_g","c1UbW3cKGe0"]
for _ in range(20):
    for store in folder.rglob("*"):
        if store.suffix not in (".sqlite",".store") or not store.is_file(): continue
        with sqlite3.connect(store.as_uri()+"?mode=ro",uri=True) as db:
            if not db.execute("SELECT 1 FROM sqlite_master WHERE name='ZLOCALPLAYLISTITEM'").fetchone(): continue
            rows=db.execute("SELECT ZPLAYLIST,ZVIDEOID FROM ZLOCALPLAYLISTITEM ORDER BY ZSORTORDER").fetchall()
            if any([video for playlist, video in rows if playlist==parent]==expected for parent,_ in rows if parent):
                print("Verified the saved two-video playlist in selection order")
                sys.exit(0)
    time.sleep(.5)
raise SystemExit("Saved playlist did not contain the two imported videos in selection order")
SQLTEST
