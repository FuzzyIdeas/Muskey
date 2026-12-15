#!/bin/bash
# Runs the iPhone app's tests in the iOS Simulator: the unit tests, then the smoke set of UI tests, every UI test, or
# the tests named on the command line. Parallel testing spreads the test classes over clones of one simulator, which
# Xcode makes for the run and deletes after it. A run of one UI class or less uses one simulator that stays booted
# between runs, since making clones takes longer than such a run.
#
#   iOS/Scripts/test.sh smoke                  the unit tests but the slowest, and the smoke set: each screen's main
#                                              paths
#   iOS/Scripts/test.sh full                   every unit test and every UI test, before a release
#   iOS/Scripts/test.sh unit                   the unit tests but the slowest
#   iOS/Scripts/test.sh NAME...                the unit tests but the slowest, and the named tests, where a name is a
#                                              test method (testPlayFromAlbum), a class (SongsQueueTests),
#                                              Class/testMethod, or a whole face (SongsFaceTests, PlayerFaceTests,
#                                              RecordingTests). A slow unit test runs when it is named.
#
# Options:
#   --store           test MuskeyAppStore, the app compiled with APPSTORE, with MuskeyAppStoreTests and
#                     MuskeyAppStoreUITests
#   --sim UDID        the simulator that the clones are made from ($MUSKEY_TEST_SIM, or else the first booted iPhone)
#   --workers N       how many clones run tests at once ($MUSKEY_TEST_WORKERS, or 3)
#   --no-unit         leave out the unit tests
#   --no-build        run the last build again
#   --retry           run a failed test up to twice more, and report the ones that passed on a retry as flaky
#   --results PATH    where the result bundle goes (a new folder in /tmp by default)
#   --derived-data P  the build folder ($MUSKEY_DERIVED_DATA, or one in /tmp for this checkout and scheme)
#   --video           record the screen during UI tests, which is off to save time
#   --list            print the tests that would run, and stop
set -euo pipefail

SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$SELF"; }

IOS="$(cd "$(dirname "$0")/.." && pwd)"
cd "$IOS"

# The smoke set: one or two tests for the main paths of each screen, small enough to run after every change.
SMOKE=(
    LaunchTests/testLaunchesWithMocks
    PlayerRecordTests/testTapOnRecordPausesAndPlays
    PlayerRecordTests/testDoubleTapOnSidesPlaysNextAndPreviousSong
    PlayerRecordTests/testSlideUpOnRecordShowsTracksAndSwipeBringsRecordBack
    PlayerRecordTests/testSongsButtonTurnsThePage
    PlayerLyricsTests/testTapOnLyricsPlaysAndPauses
    PlayerLyricsTests/testPinchOutOnLyricsFillsTheScreen
    PlayerRingTests/testTapOnSlicePicksItsKey
    PlayerDockTests/testHandleOpensAndClosesTheDock
    PlayerDockTests/testTransportButtons
    PlayerInstrumentTests/testTempoStepsSlideAndDoubleTap
    PlayerInstrumentTests/testTapOnInstrumentMutesAndPlays
    SongsPlayTests/testPlayFromAlbum
    SongsSleeveFlowTests/testLongPressOnTheFrontSleeveOpensItsSongs
    SongsSleeveFlowTests/testPlayFromSearch
    SongsQueueTests/testSwipeRightQueues
    SongsHideTests/testSwipeLeftHidesWithUndo
    SongsPageTests/testMiniPlayerTurnsBackToTheRecord
    SongsGlassControlsTests/testGlassControlsOpenBesideTheRecordAndSearch
    SongsOfflineTests/testSongOfAMacThatDoesNotAnswerSaysNotReachable
    SongsLinkTests/testPastedSongLinkShowsItsDetailsAndPlays
    SongsLinkTests/testPastedAlbumIsAddedThroughTheMac
    SongsSettingsTests/testSettingsHasEverySection
    SongsSettingsTests/testPairingWithPastedLink
    RecordingTransportTests/testRecordOpensScreenAndClockRuns
    RecordingTransportTests/testDoneNameSaveListShowsIt
    RecordingListTests/testOverdubCreatesSecondLane
    RecordingSoundKindsTests/testTapTogglesPart
    ShareLinkTests/testSharedSongShowsTheSong
)

# The unit tests that every run but the full one leaves out, since each takes from 15 seconds to a few minutes: the
# download of a model, a CarPlay grid filled to the number of covers that CarPlay allows, instrument changes on the real
# audio engine, which plays in real time, and random histories of two synced folders. A run that names one runs it.
SLOW_UNIT=(
    MuskeyTests/LyricsTests/testDownloadNotesModelAndTranscribe
    MuskeyTests/CarPlayTests/testAlphabeticalPagesThroughTheAlbums
    MuskeyTests/StemsRestartLiveTests
    MuskeyTests/FolderSyncTests/testRandomHistoriesNeverLoseAFile
)

sim="${MUSKEY_TEST_SIM:-}"
workers="${MUSKEY_TEST_WORKERS:-3}"
unit=1
build=1
retry=()
results=""
derived="${MUSKEY_DERIVED_DATA:-}"
list=0
store=0
video=0
names=()
while [ $# -gt 0 ]; do
    case "$1" in
        --store) store=1; shift ;;
        --sim) sim="$2"; shift 2 ;;
        --workers) workers="$2"; shift 2 ;;
        --no-unit) unit=0; shift ;;
        --no-build) build=0; shift ;;
        --retry) retry=(-retry-tests-on-failure -test-iterations 3); shift ;;
        --results) results="$2"; shift 2 ;;
        --derived-data) derived="$2"; shift 2 ;;
        --list) list=1; shift ;;
        --video) video=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "Unknown option $1" >&2; exit 2 ;;
        *) names+=("$1"); shift ;;
    esac
done
[ ${#names[@]} -gt 0 ] || { usage; exit 2; }

# The scheme, its two test targets, and the folders of each target's tests. MuskeyAppStore builds the same app with
# APPSTORE, into a build folder of its own, since both apps have the module Muskey.
folder_suffix=""
if [ "$store" = 1 ]; then
    scheme=MuskeyAppStore
    unit_target=MuskeyAppStoreTests
    ui_target=MuskeyAppStoreUITests
    folders="Tests:$unit_target StoreTests:$unit_target UITests:$ui_target StoreUITests:$ui_target"
    folder_suffix="-store"
else
    scheme=Muskey
    unit_target=MuskeyTests
    ui_target=MuskeyUITests
    folders="Tests:$unit_target UITests:$ui_target"
fi
derived="${derived:-/tmp/MuskeyiOSTests-$(printf '%s' "$IOS" | shasum | cut -c1-8)$folder_suffix}"

if [ -z "$sim" ]; then
    sim=$(xcrun simctl list devices booted -j | /usr/bin/python3 -I -c '
import json, sys
devices = [d for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"].startswith("iPhone") or "iPhone" in d.get("deviceTypeIdentifier", "")]
print(devices[0]["udid"] if devices else "")')
    [ -n "$sim" ] || { echo "No booted iPhone simulator: pass --sim UDID or set MUSKEY_TEST_SIM" >&2; exit 2; }
fi

# The -only-testing arguments, from the names. An unknown name stops the run, since xcodebuild would run nothing for it
# and still report success.
expanded=()
skip_args=()
full=0
for name in "${names[@]}"; do
    case "$name" in
        smoke) expanded+=("${SMOKE[@]}") ;;
        full) full=1; expanded+=("$name") ;;
        *) expanded+=("$name") ;;
    esac
done
if [ "$full" = 0 ]; then
    for test in "${SLOW_UNIT[@]}"; do
        path="${test#MuskeyTests/}"
        cls="${path%%/*}"
        method="${path#*/}"
        named=0
        for name in "${names[@]}"; do
            if [ "$name" = "$path" ] || [ "$name" = "$cls" ] || { [ "$method" != "$path" ] && [ "$name" = "$method" ]; }; then named=1; fi
        done
        [ "$named" = 1 ] || skip_args+=("-skip-testing:$unit_target/$path")
    done
fi
only=$(/usr/bin/python3 -I - "$IOS" "$unit" "$folders" "${expanded[@]}" <<'EOF'
import re, sys, pathlib

ios, unit, names = pathlib.Path(sys.argv[1]), sys.argv[2] == "1", sys.argv[4:]
targets = dict(pair.split(":") for pair in sys.argv[3].split())
unit_target, ui_target = list(dict.fromkeys(targets.values()))
classes, bases, tests = {}, {}, {}
for folder, target in targets.items():
    for path in sorted((ios / folder).glob("*.swift")):
        current = None
        for line in path.read_text().splitlines():
            if m := re.match(r"\s*(?:@\w+\s+)*(?:final\s+)?class\s+(\w+)\s*:\s*(\w+)", line):
                current = m.group(1)
                classes[current] = target
                bases.setdefault(m.group(2), []).append(current)
            elif current and (m := re.match(r"\s*func\s+(test\w*)\s*\(", line)):
                tests.setdefault(m.group(1), []).append(current)

def subclasses(base):
    found = []
    for name in bases.get(base, []):
        found += [name] + subclasses(name)
    return found

def family(name):
    """The classes of a base class, or of the name that a whole face had before its tests were split into classes."""
    return subclasses(name) or subclasses(name.removesuffix("Tests") + "TestCase")

selected, unknown = [], []
if unit:
    selected.append(unit_target)
for name in names:
    if name == "unit":
        continue
    if name == "full":
        selected.append(ui_target)
    elif name in (unit_target, ui_target):
        selected.append(name)
    elif "/" in name:
        cls, method = name.split("/", 1)
        if cls in targets.values():
            selected.append(name)
        elif found := [c for c in family(cls) if c in tests.get(method, [])]:
            selected += [f"{classes[c]}/{c}/{method}" for c in found]
        elif cls in classes:
            selected.append(f"{classes[cls]}/{name}")
        else:
            unknown.append(name)
    elif name in tests:
        selected += [f"{classes[c]}/{c}/{name}" for c in tests[name]]
    elif family(name):
        selected += [f"{classes[c]}/{c}" for c in family(name)]
    elif name in classes:
        selected.append(f"{classes[name]}/{name}")
    else:
        unknown.append(name)
if unknown:
    sys.exit("No test or class named " + ", ".join(unknown))
print("\n".join(f"-only-testing:{s}" for s in dict.fromkeys(selected)))
EOF
) || exit 2
only_args=()
while IFS= read -r line; do [ -n "$line" ] && only_args+=("$line"); done <<< "$only"
[ ${#only_args[@]} -gt 0 ] || { echo "Nothing to run" >&2; exit 2; }
if [ "$list" = 1 ]; then
    printf '%s\n' "${only_args[@]#-only-testing:}"
    [ ${#skip_args[@]} -eq 0 ] || printf 'except %s\n' "${skip_args[@]#-skip-testing:}"
    exit 0
fi

if [ "$build" = 1 ]; then
    # The project file isn't in the repository: it is made from project.yml, again only when the spec or the list of
    # files changed.
    xcodegen --use-cache --quiet
    echo "Building for testing in $derived"
    mkdir -p "$derived"
    # Each build uses every core, so two builds at once take longer than one after the other. A build of Muskey that
    # runs already, from this script or another, is waited for.
    lock=/tmp/muskey-xcodebuild.lock
    lockf -t 0 "$lock" true 2>/dev/null || echo "Waiting for another build of Muskey to finish (up to 15 minutes)"
    # The index that Xcode writes for the editor isn't needed for tests.
    if ! lockf -t 900 "$lock" xcodebuild -project MuskeyiOS.xcodeproj -scheme "$scheme" -destination "id=$sim" \
        -derivedDataPath "$derived" COMPILER_INDEX_STORE_ENABLE=NO build-for-testing -quiet > "$derived/build.log" 2>&1; then
        grep -E 'error:|BUILD FAILED' "$derived/build.log" | head -40
        echo "The build failed: $derived/build.log" >&2
        exit 1
    fi
fi
xctestrun=$(ls -t "$derived"/Build/Products/"$scheme"_*.xctestrun 2>/dev/null | head -1)
[ -n "$xctestrun" ] || { echo "No build in $derived" >&2; exit 1; }

# The UI tests record the screen as video, which takes time after each test and keeps the encoder busy. Screenshots
# of failures stay, and so do the shots that the tests attach. The copy sits next to the original, since its paths
# start from the folder of the file.
run_file="$(dirname "$xctestrun")/.quick-$(basename "$xctestrun")"
cp "$xctestrun" "$run_file"
if [ "$video" = 0 ]; then
    for target in $(plutil -convert json -o - "$run_file" | /usr/bin/python3 -I -c 'import json, sys; print(" ".join(k for k in json.load(sys.stdin) if not k.startswith("__")))'); do
        plutil -replace "$target.PreferredScreenCaptureFormat" -string screenshots "$run_file"
        plutil -replace "$target.SystemAttachmentLifetime" -string keepNever "$run_file"
    done
fi

# A whole UI target counts as many classes. Clones pay off only with two UI classes or more: making and booting them
# takes about a minute, and Xcode gives each clone whole classes, so a third clone with one class left to run sits idle.
ui_classes=$(printf '%s\n' "${only_args[@]#-only-testing:}" | awk -F/ -v ui="$ui_target" '$1 == ui { print (NF == 1 ? "all" : $2) }' | sort -u)
ui_count=$(printf '%s' "$ui_classes" | grep -c . || true)
printf '%s\n' "$ui_classes" | grep -qx all && ui_count=999
unit_selected=$(printf '%s\n' "${only_args[@]#-only-testing:}" | awk -F/ -v unit="$unit_target" '$1 == unit' | grep -c . || true)
parallel=(-parallel-testing-enabled YES)
destination="$sim"
if [ "$ui_count" -le 1 ]; then
    # One simulator of its own, cloned from the given one once and kept booted between runs. The app is removed before
    # each run, so it starts as empty as on a fresh clone.
    single_name="Muskey single test ${sim:0:8}"
    single=$(xcrun simctl list devices -j | /usr/bin/python3 -I -c '
import json, sys
name = sys.argv[1]
found = [d["udid"] for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"] == name and d.get("isAvailable", True)]
print(found[0] if found else "")' "$single_name")
    if [ -z "$single" ]; then
        single=$(xcrun simctl clone "$sim" "$single_name" 2>/dev/null || true)
    fi
    bounded=()
    command -v timeout > /dev/null && bounded=(timeout 180)
    if [ -n "$single" ] && { xcrun simctl boot "$single" 2>/dev/null; ${bounded[@]+"${bounded[@]}"} xcrun simctl bootstatus "$single" -b > /dev/null 2>&1; }; then
        for bundle in com.lowtechguys.Muskey "com.lowtechguys.$ui_target.xctrunner"; do xcrun simctl uninstall "$single" "$bundle" 2>/dev/null || true; done
        parallel=(-parallel-testing-enabled NO)
        destination="$single"
    else
        # The given simulator can't be cloned while it runs: one clone made by Xcode is still faster than three.
        parallel+=(-parallel-testing-worker-count 1)
    fi
else
    [ "$unit_selected" -gt 0 ] && slots=$((ui_count + 1)) || slots=$ui_count
    [ "$workers" -le "$slots" ] || workers=$slots
    parallel+=(-parallel-testing-worker-count "$workers")
fi

results="${results:-$(mktemp -d /tmp/MuskeyTests.XXXXXX)/Tests.xcresult}"
if [ "$destination" = "$sim" ]; then
    echo "Running ${#only_args[@]} selections on ${parallel[3]} clones of $sim"
else
    echo "Running ${#only_args[@]} selections on $destination, without clones"
fi
start=$(date +%s)
status=0
xcodebuild test-without-building -xctestrun "$run_file" -destination "id=$destination" "${parallel[@]}" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 240 -collect-test-diagnostics never \
    ${retry[@]+"${retry[@]}"} -resultBundlePath "$results" "${only_args[@]}" ${skip_args[@]+"${skip_args[@]}"} \
    > "${results%.xcresult}.log" 2>&1 || status=$?

/usr/bin/python3 -I - "$results" "$(( $(date +%s) - start ))" <<'EOF'
import json, os, subprocess, sys

path, seconds = sys.argv[1], int(sys.argv[2])
def get(kind):
    out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", kind, "--path", path], capture_output=True, text=True)
    return json.loads(out.stdout) if out.returncode == 0 and out.stdout else {}

summary = get("summary")
if not summary:
    sys.exit(f"No results in {path}: see the log next to it")
print(f"\n{summary.get('passedTests', 0)} passed, {summary.get('failedTests', 0)} failed, "
      f"{summary.get('skippedTests', 0)} skipped in {seconds // 60} min {seconds % 60} s")

# A test that failed and then passed on a retry shows as passed, with a failed repetition under it. The file and line
# of a failed check are only in the tree of tests, not in the summary.
flaky, failed, places = [], [], {}
def first_place(node):
    where = node.get("sourceLocation")
    if node.get("nodeType") == "Failure Message" and where:
        return f"{os.path.basename(where.get('filePath', ''))}:{where.get('lineNumber')}"
    for child in node.get("children", []) or []:
        if found := first_place(child):
            return found
def walk(node, cls=""):
    if node.get("nodeType") == "Test Suite":
        cls = node.get("name", "")
    if node.get("nodeType") == "Test Case":
        name = f"{cls}/{node.get('name')}"
        runs = [c for c in node.get("children", []) if c.get("nodeType") == "Repetition"]
        if node.get("result") == "Passed" and any(r.get("result") == "Failed" for r in runs):
            flaky.append(name)
        if place := first_place(node):
            places[name] = place
        return
    for child in node.get("children", []) or []:
        walk(child, cls)
for node in get("tests").get("testNodes", []):
    walk(node)
for failure in summary.get("testFailures", []):
    name = failure.get("testIdentifierString", failure.get("testName"))
    place = f" ({places[name]})" if name in places else ""
    failed.append(f"  {name}{place}\n    {failure.get('failureText', '').strip()}")
if failed:
    print("\nFailed:\n" + "\n".join(failed))
if flaky:
    print("\nPassed on a retry:\n" + "\n".join(f"  {name}" for name in flaky))
print(f"\nResults: {path}")
EOF
exit $status
