"""Generate this fork's AltStore source from the IPA that will be published."""

import json
import os
import plistlib
import sys
import zipfile
from datetime import datetime, timezone
from pathlib import Path

ipa = Path(sys.argv[1])
repo = os.environ["GITHUB_REPOSITORY"]
with zipfile.ZipFile(ipa) as archive:
    info = plistlib.loads(archive.read("Payload/Yattee.app/Info.plist"))

if info["CFBundleIdentifier"] != "com.gonghuachao.yattee.dual" or 2 not in info["UIDeviceFamily"]:
    raise ValueError("Unexpected iPad application identity")

build = info["CFBundleVersion"]
tag = f"dual-{build}"
repo_url = f"https://github.com/{repo}"
icon = f"https://raw.githubusercontent.com/{repo}/{os.environ['GITHUB_SHA']}/assets/yattee-icon-512.png"
description = "Yattee with independent primary and secondary subtitles for YouTube."
app = {
    "name": info["CFBundleDisplayName"],
    "bundleIdentifier": info["CFBundleIdentifier"],
    "developerName": "Yattee contributors and gonghuachao",
    "localizedDescription": description,
    "iconURL": icon,
    "appPermissions": {
        "entitlements": [],
        "privacy": {k: v for k, v in info.items() if k.endswith("UsageDescription")},
    },
    "versions": [{
        "version": info["CFBundleShortVersionString"],
        "buildVersion": build,
        "date": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "downloadURL": f"{repo_url}/releases/download/{tag}/{ipa.name}",
        "size": ipa.stat().st_size,
        "minOSVersion": info["MinimumOSVersion"],
    }],
}
source = {"name": "Yattee Dual", "identifier": app["bundleIdentifier"] + ".source",
          "website": repo_url, "iconURL": icon, "apps": [app]}
Path("altstore.json").write_text(json.dumps(source, indent=2) + "\n")
