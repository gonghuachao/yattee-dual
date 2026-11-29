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
# The accessibility tree lists the visible playlist-editor rows in selection order.
for _ in {1..12}; do
    axe describe-ui --udid "$sim" > "$RUNNER_TEMP/playlist-editor.json"
    if grep -q '"AXLabel"[[:space:]]*:[[:space:]]*"Save"' "$RUNNER_TEMP/playlist-editor.json"; then break; fi
    sleep 1
done
python3 - "$RUNNER_TEMP/playlist-editor.json" <<'PY'
import json, sys
labels = []
def collect(value):
    if isinstance(value, dict):
        if value.get("AXLabel") in ("First coffee card", "Second lecture card"):
            labels.append(value["AXLabel"])
        for item in value.values(): collect(item)
    elif isinstance(value, list):
        for item in value: collect(item)
collect(json.load(open(sys.argv[1])))
assert list(dict.fromkeys(labels)) == ["Second lecture card", "First coffee card"], labels
PY
tap 'Save'
