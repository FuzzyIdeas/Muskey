#!/bin/bash
# Checks a built MuskeyAppStore.app.
# Usage: Scripts/appstore-check.sh path/to/MuskeyAppStore.app
set -uo pipefail
app="${1:?the path of MuskeyAppStore.app}"
failed=0
fail() { echo "FAIL: $*"; failed=1; }

[ -e "$app/Frameworks/Python.framework" ] && fail "Python.framework is in the bundle"
find "$app" -iname '*yt*dlp*' -o -iname 'lib-dynload' -o -iname 'python3*' | rg -q . && fail "Python or yt-dlp files are in the bundle"
[ -e "$app/PlugIns/MuskeyShare.appex" ] && fail "the Share extension is in the bundle"
[ -e "$app/PushRelay.json" ] && fail "the push relay's credential is in the bundle"

info="$app/Info.plist"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$info")" = "Muskey" ] || fail "CFBundleName isn't Muskey"
[ "$(/usr/libexec/PlistBuddy -c 'Print :ITSAppUsesNonExemptEncryption' "$info" 2>/dev/null)" = "false" ] || fail "ITSAppUsesNonExemptEncryption isn't false"
/usr/libexec/PlistBuddy -c 'Print :NSSupportsLiveActivitiesFrequentUpdates' "$info" >/dev/null 2>&1 && fail "NSSupportsLiveActivitiesFrequentUpdates is set"

if codesign -d "$app" >/dev/null 2>&1; then
    entitlements=$(codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -convert json -o - - 2>/dev/null)
    echo "$entitlements" | rg -q 'aps-environment' && fail "the app asks for push notifications"
    echo "$entitlements" | rg -q 'application-groups' && fail "the app has an App Group"
else
    echo "note: the bundle isn't signed, so its entitlements weren't checked"
fi

banned='yt-?dlp|youtube-dl|lrclib|lrc\.red|music\.163|netease|amll|add album|full album|lyrics in the car|dashboard live activity|pushrelay|LiveLyricsAttributes|Python\.framework'
while IFS= read -r -d '' file; do
    file "$file" | rg -q 'Mach-O' || continue
    found=$(strings -a "$file" | rg -i -o "$banned" | sort | uniq -c)
    [ -n "$found" ] && fail "${file#"$app"/} names: $(echo $found)"
done < <(find "$app" -type f -print0)

[ $failed = 0 ] && echo "Clean: $app"
exit $failed
