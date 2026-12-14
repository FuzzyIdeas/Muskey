#!/bin/bash
# Changes the Info.plist of MuskeyAppStore and MuskeyLiveAppStore after Xcode writes it and before it signs the bundle.
set -euo pipefail
plist="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
/usr/bin/python3 -I - "$plist" "$WRAPPER_EXTENSION" <<'PY'
import plistlib, sys
path, kind = sys.argv[1], sys.argv[2]
with open(path, "rb") as f:
    info = plistlib.load(f)
if kind == "app":
    # The bundle is named MuskeyAppStore, and the app is named Muskey.
    info["CFBundleName"] = "Muskey"
    info.pop("NSSupportsLiveActivitiesFrequentUpdates", None)
    info["BGTaskSchedulerPermittedIdentifiers"] = [i for i in info.get("BGTaskSchedulerPermittedIdentifiers", []) if ".album." not in i]
    # HTTPS and the pairing with the Mac use the encryption of iOS, which is exempt.
    info["ITSAppUsesNonExemptEncryption"] = False
else:
    info["CFBundleName"] = "MuskeyLive"
    info["CFBundleDisplayName"] = "Muskey"
with open(path, "wb") as f:
    plistlib.dump(info, f)
PY
