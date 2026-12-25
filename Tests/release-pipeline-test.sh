#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/tinycast-release-test.XXXXXXXX")"
owner=""
cleanup() {
    trap '' INT TERM HUP
    if [ -n "$owner" ]; then
        kill -TERM "$owner" 2>/dev/null || true
        wait "$owner" 2>/dev/null || true
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
cd "$scratch"
export GITHUB_RUN_NUMBER=12 BASE_VERSION=0.11.19 CHANNEL=stable GITHUB_REPOSITORY=tehss1/tinycast
"$root/Scripts/release-metadata.sh" "$scratch/fork"
grep -qx 'full_version=0.11.19-composer.12' "$scratch/fork"
grep -qx 'bundle_id=com.tinycast.app' "$scratch/fork"
grep -qx 'prerelease=false' "$scratch/fork"
GITHUB_REPOSITORY=abue-ammar/tinycast "$root/Scripts/release-metadata.sh" "$scratch/official"
grep -qx 'full_version=0.11.19' "$scratch/official"
CHANNEL=beta "$root/Scripts/release-metadata.sh" "$scratch/beta"
grep -qx 'full_version=0.11.19-beta.12' "$scratch/beta"
grep -qx 'bundle_id=com.tinycast.app.beta' "$scratch/beta"
grep -qx 'prerelease=true' "$scratch/beta"
for invalid in '' '00.11.19' '9223372036854775808.11.19' '0.11' '0.11.19-composer.12' '0.11.19"; touch sentinel; #' '$(touch sentinel)' $'0.11.19\nfull_version=99.0.0'; do
    if BASE_VERSION="$invalid" "$root/Scripts/release-metadata.sh" "$scratch/rejected" > "$scratch/rejected.log" 2>&1; then
        echo "Accepted invalid release version: $invalid"; exit 1
    fi
done
if CHANNEL=unknown "$root/Scripts/release-metadata.sh" "$scratch/rejected" > "$scratch/rejected.log" 2>&1 ||
   GITHUB_RUN_NUMBER=bad "$root/Scripts/release-metadata.sh" "$scratch/rejected" > "$scratch/rejected.log" 2>&1; then exit 1; fi
test ! -e "$scratch/rejected"
test ! -e sentinel
printf '%s\n' \
    'appintentsmetadataprocessor[1:2] warning: Metadata extraction skipped. No AppIntents.framework dependency found.' \
    'appintentsmetadataprocessor[1:2] warning: Metadata extraction skipped, no AppIntents.framework dependency found' \
    > "$scratch/build.log"
"$root/Scripts/check-build-warnings.sh" "$scratch/build.log"
for diagnostic in 'File.swift:1: warning: deprecated API' 'File.swift:1: error: invalid code'; do
    printf '%s\n' "$diagnostic" >> "$scratch/build.log"
    if "$root/Scripts/check-build-warnings.sh" "$scratch/build.log" > "$scratch/diagnostics.log"; then exit 1; fi
done
if "$root/Scripts/check-build-warnings.sh" "$scratch/missing.log"; then exit 1; fi
touch "$scratch/clean.log"
"$root/Scripts/check-build-warnings.sh" "$scratch/clean.log"
"$root/Scripts/check-composer-retention.sh"
mkdir -p "$scratch/repo/Scripts"
cp "$root/Scripts/check-composer-retention.sh" "$scratch/repo/Scripts/"
cp -R "$root/Tinycast" "$scratch/repo/"
mkdir -p "$scratch/repo/Tinycast.xcodeproj"
cp "$root/Tinycast.xcodeproj/project.pbxproj" "$scratch/repo/Tinycast.xcodeproj/"
git -C "$scratch/repo" init -q
# Git 2.54 repacks in the background after a commit, racing the cleanup trap's rm -rf.
git -C "$scratch/repo" config maintenance.auto false
git -C "$scratch/repo" config gc.auto 0
git -C "$scratch/repo" add .
git -C "$scratch/repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm baseline
base="$(git -C "$scratch/repo" rev-parse HEAD)"
rm "$scratch/repo/Tinycast/Features/QuickActions/UI/ComposerToolbar.swift"
git -C "$scratch/repo" add -u
git -C "$scratch/repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm upstream-deletion
if "$scratch/repo/Scripts/check-composer-retention.sh" "$base" > "$scratch/deletion.log" 2>&1; then exit 1; fi
coordinator=Tinycast/Features/QuickActions/UI/QuickActionCoordinator.swift
sed '/history.loadOnFirstUse()/d' "$root/$coordinator" > "$scratch/repo/$coordinator"
if "$scratch/repo/Scripts/check-composer-retention.sh" > "$scratch/ownership.log" 2>&1; then exit 1; fi
# The fork signs no zips, so the workflow must upload only what package-release.sh makes.
if grep -Eq '\.sig([^[:alpha:]]|$)' "$root/.github/workflows/release.yml" "$root/Scripts/package-release.sh"; then
    echo "The fork's release must not publish or expect a zip signature" >&2
    exit 1
fi
if grep -Eiq 'handoff|notarytool|sign-update' "$root/.github/workflows/release.yml" "$root/Scripts/package-release.sh" "$root/Scripts/release-local.sh"; then
    echo "The fork release pipeline must not build or publish a handoff or notarize" >&2
    exit 1
fi
if grep -q 'TinycastHandoff:' "$root/Tinycast.xcodeproj/project.pbxproj" || grep -q TINYCAST_LEGACY_BUNDLE_IDENTIFIER "$root/Tinycast.xcodeproj/project.pbxproj"; then
    echo "The fork project must not build a handoff or configure a legacy identity" >&2
    exit 1
fi
echo "Release metadata and Composer deletion/ownership regression fixtures passed."

# Run the shipped entry point with all external work confined to this fixture.
fixture="$scratch/network"
mkdir -p "$fixture/bin" "$fixture/Scripts" "$fixture/Tests"
NETWORK_DEVELOPER_DIR="${DEVELOPER_DIR:-$fixture/Xcode/Contents/Developer}"
cp "$root/Scripts/release-local.sh" "$root/Scripts/release-metadata.sh" "$fixture/Scripts/"
sed 's|/usr/bin/swift|swift|g' "$fixture/Scripts/release-local.sh" > "$fixture/script.tmp"
mv "$fixture/script.tmp" "$fixture/Scripts/release-local.sh"
printf '#!/bin/bash\nexit "${NOTIFY_RUNNING:-1}"\n' > "$fixture/bin/pgrep"
for script in check-composer-retention.sh run-tests.sh lint.sh verify-signature.sh; do
    printf '#!/bin/bash\nexit 0\n' > "$fixture/Scripts/$script"
done
printf '#!/bin/bash\nexit 0\n' > "$fixture/Tests/release-pipeline-test.sh"
cat > "$fixture/Scripts/release-notes.sh" <<'STUB'
#!/bin/bash
printf 'Fixture notes\n' > "$1"
touch "$2"
STUB
cat > "$fixture/bin/network-command" <<'STUB'
#!/bin/bash
set -euo pipefail
command="${0##*/}"
key="$command $1"
if [ "$command" = gh ]; then key="$key ${2:-}"; fi
if [ "$command $1" = 'git ls-remote' ]; then key="$key $3"; fi
if [ "$command $1" = 'git fetch' ] && [[ "$*" = *automation/upstream-sync* ]]; then key='git fetch cleanup'; fi
if [ "$command $1" = 'git push' ] && [[ "$*" = *--delete* ]]; then key='git push delete'; fi
printf '%s\n' "$key" >> "$FIXTURE/calls"
if [ "$TARGET" = 'swift -e' ] && [ "$MODE" = hang ]; then
    case "$key" in
        'gh release create'|'git merge')
            perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC \
                -e 'printf "%.6f\n", clock_gettime(CLOCK_MONOTONIC)' >> "$FIXTURE/notify-timing"
            ;;
    esac
fi
if [ "$key" = "swift -e" ] && [ "${NOTIFY_FAILURE:-0}" = 1 ]; then exit 1; fi
if [ "$key" = "$TARGET" ]; then
    count=0
    [ ! -f "$FIXTURE/count" ] || read -r count < "$FIXTURE/count"
    count=$((count + 1))
    echo "$count" > "$FIXTURE/count"
    case "$MODE" in
        once)
            if [ "$count" -eq 1 ]; then
                echo partial-output-from-failed-attempt
                exit 128
            fi ;;

        always) exit 128 ;;
        cancel) kill -TERM "$PPID"; sleep 1; exit 143 ;;
        status) exit "$CANCEL_STATUS" ;;
        graceful)
            test ! -e "$FIXTURE/lock"
            trap 'rm -f "$FIXTURE/lock"; echo cleaned >> "$FIXTURE/cleaned"; exit 143' TERM
            touch "$FIXTURE/lock"
            echo "$$" >> "$FIXTURE/pids"
            while :; do sleep 0.05; done
            ;;
        hang)
            echo "$$" >> "$FIXTURE/pids"
            perl -e '$SIG{TERM}="IGNORE"; sleep 60' &
            echo "$!" >> "$FIXTURE/pids"
            wait
            ;;
    esac
fi
case "$command $1" in
    'git branch') [[ "$*" != *--show-current* ]] || echo fixture ;;
    'git merge-base') if [ "$MODE" = pending ]; then exit 1; fi ;;
    'git rev-parse') echo fixture-sha ;;
    'git ls-remote')
        if [ "$3" = --tags ] || [ "$MODE" = missing ]; then exit 2; fi ;;
    'gh api') echo v0.11.19 ;;
    'gh release')
        case "$2" in
            list) if [ "$MODE" = released ]; then echo v0.11.19-composer.12
                  else echo v0.11.18-composer.12; fi ;;
            view) echo https://example.invalid/release ;;
        esac ;;
esac
STUB
ln -s network-command "$fixture/bin/git"
ln -s network-command "$fixture/bin/gh"
ln -s network-command "$fixture/bin/swift"
cat > "$fixture/bin/xcodebuild" <<'STUB'
#!/bin/bash
if [ "$1" = -version ]; then echo 'Xcode fixture'; exit; fi
while [ "$#" -gt 0 ]; do
    if [ "$1" = -derivedDataPath ]; then
        mkdir -p "$2/Build/Products/Release/Tinycast.app"
    fi
    shift
done
STUB
cat > "$fixture/bin/codesign" <<'STUB'
#!/bin/bash
case "$*" in
    *--extract-certificates=built*) echo fixture > built0 ;;
    *--extract-certificates=installed*) echo fixture > installed0 ;;
    *) echo 'Authority=Tinycast Self-Signed' >&2 ;;
esac
STUB
printf '#!/bin/bash\necho arm64\n' > "$fixture/bin/lipo"
printf '#!/bin/bash\necho '\''"Tinycast Self-Signed"'\''\n' > "$fixture/bin/security"
for command in diskutil ditto; do
    printf '#!/bin/bash\nexit 0\n' > "$fixture/bin/$command"
done
chmod +x "$fixture/bin/"* "$fixture/Scripts/"* "$fixture/Tests/"*
run_network_fixture() {
    local target="$1" mode="$2" expected="$3" failure_step="${4:-}"
    if [ "$#" -gt 3 ]; then shift 4; else shift 3; fi
    rm -f "$fixture/count" "$fixture/calls" "$fixture/pids"
    local status=0
    PATH="$fixture/bin:$PATH" FIXTURE="$fixture" TARGET="$target" MODE="$mode" \
        DEVELOPER_DIR="$NETWORK_DEVELOPER_DIR" \
        TINYCAST_NETWORK_TIMEOUT=1 TINYCAST_NETWORK_RETRY_DELAYS='0 0' \
        "$fixture/Scripts/release-local.sh" "$@" > "$fixture/log" 2> "$fixture/stderr" || status=$?
    cat "$fixture/stderr" >> "$fixture/log"
    if [ "$status" -ne "$expected" ]; then cat "$fixture/log"; exit 1; fi
    if [ -n "$failure_step" ]; then
        grep -q "✗ Failed during: $failure_step" "$fixture/log" || { cat "$fixture/log"; exit 1; }
    elif [ "$mode" = always ] && [ "$expected" -eq 0 ]; then
        grep -q 'Warning: release published' "$fixture/stderr"
        if grep -q '✗ Failed during:' "$fixture/log"; then exit 1; fi
        grep -q '✓ Released: https://github.com/tehss1/tinycast/releases/tag/v0.11.19-composer.13' "$fixture/log"
        if grep -q '^git push delete$' "$fixture/calls"; then exit 1; fi
    else
        grep -q '✓ Released: https://example.invalid/release' "$fixture/log"
    fi
}
run_network_fixture none pending 1 'Finding the latest official release' --release-main --main-only
grep -q -- '--main-only refuses to merge pending upstream tag' "$fixture/log"
if grep -Eq '^(git -c|git push|gh release create)$' "$fixture/calls"; then exit 1; fi
run_network_fixture none merged 0 '' --release-main --main-only
grep -q 'building origin/main as is' "$fixture/log"
if grep -q '^git -c$' "$fixture/calls"; then exit 1; fi

for target in 'git fetch' 'gh api repos/abue-ammar/tinycast/releases/latest' 'gh release list' \
    'gh release view' 'git ls-remote --tags' 'git ls-remote --heads'; do
    run_network_fixture "$target" once 0
    grep -q 'attempt 2/3' "$fixture/log"
    if grep -q partial-output-from-failed-attempt "$fixture/log"; then exit 1; fi
done
run_network_fixture 'git fetch' always 1 'Checking the checkout'
test "$(cat "$fixture/count")" = 3
test "$(grep -c 'Network retry:' "$fixture/log")" = 2
run_network_fixture 'gh release list' always 1 'Finding the latest official release'
test "$(cat "$fixture/count")" = 3
run_network_fixture 'git ls-remote --tags' always 1 'Computing release metadata'
test "$(cat "$fixture/count")" = 3
for target in 'git ls-remote --heads' 'git fetch cleanup' 'gh release view'; do
    run_network_fixture "$target" always 0
    test "$(cat "$fixture/count")" = 3
done
for target in 'git fetch' 'gh api repos/abue-ammar/tinycast/releases/latest'; do
    started=$SECONDS
    if [ "$target" = 'git fetch' ]; then failure_step='Checking the checkout'
    else failure_step='Finding the latest official release'; fi
    run_network_fixture "$target" hang 1 "$failure_step"
    test "$(cat "$fixture/count")" = 3
    test "$((SECONDS - started))" -lt 15
    while read -r pid; do
        if kill -0 "$pid" 2>/dev/null; then
            echo "Timed-out network process survived: $pid"; exit 1
        fi
    done < "$fixture/pids"
done
run_network_fixture 'git ls-remote --heads' missing 0
test "$(cat "$fixture/count")" = 1
if grep -q '^git push delete$' "$fixture/calls"; then exit 1; fi
test "$(grep -c '^git ls-remote --tags$' "$fixture/calls")" = 1
if grep -q 'Network retry:' "$fixture/log"; then cat "$fixture/log"; exit 1; fi
for target in 'git push' 'gh release create' 'git push delete'; do
    case "$target" in
        'git push') failure_step='Fast-forwarding main' ;;
        'gh release create') failure_step='Publishing v' ;;
        *) failure_step='Cleaning up' ;;
    esac
    run_network_fixture "$target" always 1 "$failure_step"
    test "$(cat "$fixture/count")" = 1
    if grep -q 'Network retry:' "$fixture/log"; then cat "$fixture/log"; exit 1; fi
done
for target in 'git fetch' 'gh api repos/abue-ammar/tinycast/releases/latest'; do
    if [ "$target" = 'git fetch' ]; then failure_step='Checking the checkout'
    else failure_step='Finding the latest official release'; fi
    run_network_fixture "$target" cancel 1 "$failure_step"
    test "$(cat "$fixture/count")" = 1
    if grep -q 'Network retry:' "$fixture/log"; then exit 1; fi
    for CANCEL_STATUS in 129 130 143; do
        export CANCEL_STATUS
        run_network_fixture "$target" status 1 "$failure_step"
        test "$(cat "$fixture/count")" = 1
        if grep -q 'Network retry:' "$fixture/log"; then exit 1; fi
    done
done

# A retry must see the lock removed by the preceding attempts TERM trap.
run_network_fixture 'git fetch' graceful 1 'Checking the checkout'
test "$(cat "$fixture/count")" = 3
test "$(wc -l < "$fixture/cleaned" | tr -d ' ')" = 3
test ! -e "$fixture/lock"
rm -f "$fixture/cleaned" "$fixture/pids"
PATH="$fixture/bin:$PATH" FIXTURE="$fixture" TARGET='git fetch' MODE=graceful \
    DEVELOPER_DIR="$NETWORK_DEVELOPER_DIR" \
    TINYCAST_NETWORK_TIMEOUT=30 \
    /bin/bash "$fixture/Scripts/release-local.sh" > "$fixture/log" 2>&1 &
owner=$!
for ((i=0; i<100; i++)); do
    [ ! -e "$fixture/lock" ] || break
    sleep 0.05
done
test -e "$fixture/lock"
kill -TERM "$owner"
wait "$owner" && exit 1
owner=""
test ! -e "$fixture/lock"
test "$(wc -l < "$fixture/cleaned" | tr -d ' ')" = 1
while read -r pid; do
    if kill -0 "$pid" 2>/dev/null; then echo "Graceful child survived: $pid"; exit 1; fi
done < "$fixture/pids"

# Signal only the owning bash while it waits on an owned network command.
for target in 'git fetch' 'gh api repos/abue-ammar/tinycast/releases/latest'; do
    for signal in TERM HUP INT; do
        rm -f "$fixture/count" "$fixture/calls" "$fixture/pids"
        # Perl resets INT inherited as ignored by asynchronous shell jobs.
        PATH="$fixture/bin:$PATH" FIXTURE="$fixture" TARGET="$target" MODE=hang \
            DEVELOPER_DIR="$NETWORK_DEVELOPER_DIR" \
            TINYCAST_NETWORK_TIMEOUT=30 TINYCAST_NETWORK_RETRY_DELAYS='0 0' \
            perl -e '$SIG{INT}="DEFAULT"; exec @ARGV' /bin/bash \
            "$fixture/Scripts/release-local.sh" > "$fixture/log" 2>&1 &
        owner=$!
        for ((i=0; i<100; i++)); do
            if [ -f "$fixture/pids" ] && [ "$(wc -l < "$fixture/pids")" -ge 2 ]; then break; fi
            sleep 0.05
        done
        test -s "$fixture/pids"
        wrapper="$(ps -o ppid= -p "$(head -n1 "$fixture/pids")" | tr -d ' ')"
        kill -"$signal" "$owner"
        for ((i=0; i<100; i++)); do
            alive=false
            for pid in "$owner" "$wrapper" $(cat "$fixture/pids"); do
                if kill -0 "$pid" 2>/dev/null; then alive=true; fi
            done
            $alive || break
            sleep 0.05
        done
        if $alive; then cat "$fixture/log"; echo "Cancellation left a process alive ($signal, $target)"; exit 1; fi
        wait "$owner" && exit 1
        owner=""
        test "$(cat "$fixture/count")" = 1
        if grep -q 'Network retry:' "$fixture/log"; then exit 1; fi
        grep -q '✗ Failed during:' "$fixture/log"
    done
done
# Use a separate session to exercise Ctrl-C without signalling the test runner.
for phase in capture backoff tests build notify; do
    for signal in INT TERM; do
        rm -f "$fixture/count" "$fixture/calls" "$fixture/pids"
        target='gh api repos/abue-ammar/tinycast/releases/latest'
        mode=hang
        export NOTIFY_RUNNING=1
        case "$phase" in
            notify) target="swift -e"; export NOTIFY_RUNNING=0 ;;
            backoff) mode=always ;;
            tests)
                target='network-command slow'
                printf '#!/bin/bash\nexec "$FIXTURE/bin/network-command" slow\n' > "$fixture/Scripts/run-tests.sh"
                ;;
            build)
                target='network-command build'
                cp "$fixture/bin/xcodebuild" "$fixture/bin/xcodebuild-original"
                printf '#!/bin/bash\nif [ "$1" = -version ]; then echo Xcode; exit; fi\nexec "$FIXTURE/bin/network-command" "$@"\n' > "$fixture/bin/xcodebuild"
                ;;
        esac
        PATH="$fixture/bin:$PATH" FIXTURE="$fixture" TARGET="$target" MODE="$mode" \
            DEVELOPER_DIR="$NETWORK_DEVELOPER_DIR" \
            TINYCAST_NETWORK_TIMEOUT=30 TINYCAST_NETWORK_RETRY_DELAYS='30 30' \
            perl -MPOSIX=setsid -e 'setsid() >= 0 or die $!; $SIG{INT}="DEFAULT"; exec @ARGV' \
            /bin/bash "$fixture/Scripts/release-local.sh" > "$fixture/log" 2>&1 &
        owner=$!
        ready=false
        for ((i=0; i<100; i++)); do
            if [ "$phase" = backoff ]; then
                if grep -q 'attempt 2/3 in 30s' "$fixture/log"; then ready=true; break; fi
            elif [ -f "$fixture/pids" ] && [ "$(wc -l < "$fixture/pids")" -ge 2 ]; then
                ready=true; break
            fi
            sleep 0.05
        done
        if ! $ready; then cat "$fixture/log"; echo "Cancellation fixture not ready ($phase)"; exit 1; fi
        sleep 0.1
        if [ "$phase" = backoff ]; then
            ps -axo pid=,ppid= | awk -v owner="$owner" '$2 == owner {print $1}' > "$fixture/pids"
        else
            ps -o ppid= -p "$(head -n1 "$fixture/pids")" >> "$fixture/pids"
        fi
        if [ -n "${TINYCAST_TEST_CANCEL_PROBE:-}" ]; then
            { printf '%s\n' "$owner"; cat "$fixture/pids"; } > "$TINYCAST_TEST_CANCEL_PROBE"
            wait "$owner"
            exit 1
        fi
        started=$SECONDS
        if [ "$signal" = INT ]; then kill -INT -- "-$owner"
        else kill -TERM "$owner"; fi
        for ((i=0; i<100; i++)); do
            alive=false
            for pid in "$owner" $(cat "$fixture/pids"); do
                if kill -0 "$pid" 2>/dev/null; then alive=true; fi
            done
            $alive || break
            sleep 0.05
        done
        if $alive; then cat "$fixture/log"; echo "Cancellation left a process alive ($signal, $phase)"; exit 1; fi
        wait "$owner" && exit 1
        owner=""
        test "$((SECONDS - started))" -lt 5
        grep -q '✗ Failed during:' "$fixture/log"
        if [ "$phase" = tests ]; then
            printf '#!/bin/bash\nexit 0\n' > "$fixture/Scripts/run-tests.sh"
        elif [ "$phase" = build ]; then
            mv "$fixture/bin/xcodebuild-original" "$fixture/bin/xcodebuild"
        fi
    done
done
unset NOTIFY_RUNNING
echo 'Release network retry, timeout cleanup and single-attempt publication fixtures passed.'

# Cancel a suite owning a separate-session fixture, as the release supervisor does.
if [ -z "${TINYCAST_TEST_CANCEL_PROBE:-}" ]; then
    mkdir "$scratch/cancel-tmp"
    TMPDIR="$scratch/cancel-tmp" TINYCAST_TEST_CANCEL_PROBE="$scratch/probe-pids" \
        perl -MPOSIX=setpgid -e 'setpgid(0,0); exec @ARGV' \
        /bin/bash "$root/Tests/release-pipeline-test.sh" > "$scratch/probe.log" 2>&1 &
    owner=$!
    for ((i=0; i<2000; i++)); do
        [ ! -s "$scratch/probe-pids" ] || break
        if ! kill -0 "$owner" 2>/dev/null; then cat "$scratch/probe.log"; exit 1; fi
        sleep 0.05
    done
    test -s "$scratch/probe-pids"
    kill -TERM -- "-$owner"
    wait "$owner" && exit 1
    owner=""
    while read -r pid; do
        if kill -0 "$pid" 2>/dev/null; then echo "Cancelled suite child survived: $pid"; exit 1; fi
    done < "$scratch/probe-pids"
    test -z "$(find "$scratch/cancel-tmp" -name 'tinycast-release-test.*' -o -name 'tinycast-network.*')"
    echo 'Suite cancellation removed temporary files and reaped separate-session children.'
fi

# BEGIN PR 22: unattended release notification fixtures
# Exercise only the post-publish block, with both OS commands replaced by fixtures.
python3 - "$root" "$scratch" <<'PYTEST'
from pathlib import Path
import sys
root, scratch = map(Path, sys.argv[1:])
source = (root / "Scripts/release-local.sh").read_text()
start = source.index('    # A notification never launches')
end = source.index('    step "Cleaning up"', start)
assert source.rindex('gh release create', 0, start) < start
assert source.rindex('if $DRY_RUN; then', 0, start) < source.rindex('exit 0', 0, start)
assert 'Nothing to' in source or 'nothing' in source.lower()
helpers = source[source.index('run_interruptible() {'):source.index('# The whole log')]
block = helpers + source[start:end].replace('/usr/bin/swift', str(scratch / 'notify-swift'))
(scratch / 'notify.sh').write_text(block)
PYTEST
step() { :; }
pgrep() { return "${mock_running:-0}"; }
cat > "$scratch/notify-swift" <<'STUB'
#!/bin/bash
echo trigger >> "$NOTIFY_EVENTS"
exit "${mock_failure:-0}"
STUB
chmod +x "$scratch/notify-swift"
export NOTIFY_EVENTS="$scratch/events" mock_failure=0
echo publish > "$scratch/events"
source "$scratch/notify.sh"
test "$(cat "$scratch/events")" = $'publish\ntrigger'
mock_failure=1
source "$scratch/notify.sh" 2> "$scratch/notify-warning"
grep -q "Warning: updater notification failed" "$scratch/notify-warning"
mock_running=1
before="$(wc -l < "$scratch/events")"
source "$scratch/notify.sh"
test "$(wc -l < "$scratch/events")" = "$before"
# No dry-run or no-change branch may reach publication or the notification block.
python3 - "$root/Scripts/release-local.sh" <<'PYTEST'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
main = source[source.index('main() {'):]
publish = main.index('    gh release create')
notify = main.index('    # A notification never launches')
assert main.index('        echo "✓ Dry run complete"\n        exit 0') < publish < notify
# Existing no-change exit precedes the build and publication.
assert main.index('exit 0') < main.index('step "Building the signed Release app"')
PYTEST
echo "Release notification fixtures passed."


# Exercise the complete post-publication path, including warn-and-continue cleanup.
export NOTIFY_RUNNING=0
for mode in once always hang; do
    rm -f "$fixture/count" "$fixture/calls" "$fixture/pids" "$fixture/notify-timing"
    PATH="$fixture/bin:$PATH" FIXTURE="$fixture" TARGET='swift -e' MODE="$mode" \
        DEVELOPER_DIR="$NETWORK_DEVELOPER_DIR" \
        TINYCAST_NETWORK_TIMEOUT=1 TINYCAST_NETWORK_RETRY_DELAYS='0 0' \
        /bin/bash "$fixture/Scripts/release-local.sh" > "$fixture/log" 2>&1
    test "$(cat "$fixture/count")" = 1
    grep -q 'Warning: updater notification failed' "$fixture/log"
    grep -q '✓ Released:' "$fixture/log"
    if grep -q 'Network retry:' "$fixture/log"; then exit 1; fi
    python3 - "$fixture/calls" "$mode" <<'PYTEST'
from pathlib import Path
import sys
calls_path = Path(sys.argv[1])
calls = calls_path.read_text().splitlines()
assert calls.index('gh release create') < calls.index('swift -e') < calls.index('gh release view')
if sys.argv[2] == 'hang':
    published, cleanup = map(float, calls_path.with_name('notify-timing').read_text().splitlines())
    elapsed = cleanup - published
    assert 0 <= elapsed < 16, f"Updater notification delayed release cleanup by {elapsed:.2f}s"
PYTEST
    if [ "$mode" = hang ]; then
        while read -r pid; do
            if kill -0 "$pid" 2>/dev/null; then echo "Notification child survived: $pid"; exit 1; fi
        done < "$fixture/pids"
    fi
done
for args in '--dry-run' ''; do
    rm -f "$fixture/calls"
    PATH="$fixture/bin:$PATH" FIXTURE="$fixture" TARGET=none MODE=released \
        DEVELOPER_DIR="$NETWORK_DEVELOPER_DIR" \
        TINYCAST_NETWORK_TIMEOUT=1 TINYCAST_NETWORK_RETRY_DELAYS='0 0' \
        /bin/bash "$fixture/Scripts/release-local.sh" $args > "$fixture/log" 2>&1
    if grep -q '^swift -e$' "$fixture/calls"; then exit 1; fi
done
NOTIFY_FAILURE=1 run_network_fixture 'gh release view' always 0
grep -q 'Warning: updater notification failed' "$fixture/log"
run_network_fixture 'gh release create' always 1 'Publishing v'
if grep -q '^swift -e$' "$fixture/calls"; then exit 1; fi
unset NOTIFY_RUNNING
echo 'Release notification timeout, publish ordering and cancellation fixtures passed.'

# END PR 22: unattended release notification fixtures

mini="$scratch/mini"
mkdir -p "$mini/bin" "$mini/Scripts" "$mini/Config"
sed 's|/usr/bin/swift|swift|g' "$root/Scripts/release-local.sh" > "$mini/Scripts/release-local.sh"
cp "$root/Config/composer-base-version" "$mini/Config/"
MINI_BASE_VERSION="$(cat "$mini/Config/composer-base-version")"
export MINI_BASE_VERSION
printf 'fixture DER leaf\n' > "$mini/leaf"
: > "$mini/signing.keychain-db"
export MINI_FIXTURE="$mini"
export MINI_COMMIT=0123456789abcdef0123456789abcdef01234567
export MINI_TREE=abcdef0123456789abcdef0123456789abcdef01
export MINI_SIGNING_SHA1=0123456789ABCDEF0123456789ABCDEF01234567
MINI_LEAF_SHA256="$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$mini/leaf")"
export MINI_LEAF_SHA256 MINI_REQUIREMENT='identifier "com.tinycast.app" and anchor trusted'
export TINYCAST_SIGNING_KEYCHAIN="$mini/signing.keychain-db"
export TINYCAST_EXPECTED_SIGNING_SHA1="$MINI_SIGNING_SHA1"
export TINYCAST_EXPECTED_LEAF_SHA256="$MINI_LEAF_SHA256"
export TINYCAST_EXPECTED_DESIGNATED_REQ="$MINI_REQUIREMENT"

cat > "$mini/bin/forbidden" <<'STUB'
#!/bin/bash
echo "${0##*/}" >> "$MINI_FIXTURE/forbidden"
exit 99
STUB
for command in git gh swift curl wget ssh pgrep xcodegen; do
    ln -s forbidden "$mini/bin/$command"
done
for script in release-notes.sh check-composer-retention.sh run-tests.sh lint.sh; do
    ln -s ../bin/forbidden "$mini/Scripts/$script"
done
cat > "$mini/Scripts/release-metadata.sh" <<'STUB'
#!/bin/bash
set -eu
[[ "$CHANNEL" = stable && "$GITHUB_REPOSITORY" = tehss1/tinycast ]]
"$MINI_ROOT/Scripts/release-metadata.sh" "$1"
case "$MINI_FAULT" in
    tag) sed "s/^full_version=.*/full_version=$MINI_BASE_VERSION-beta.43/" "$1" > "$1.changed" ;;
    dmg|zip) sed "s/^${MINI_FAULT}_file=.*/${MINI_FAULT}_file=bad.${MINI_FAULT}/" "$1" > "$1.changed" ;;
    name) sed 's/^display_name=.*/display_name=Tinycast Beta/' "$1" > "$1.changed" ;;
    bundle) sed 's/^bundle_id=.*/bundle_id=com.tinycast.app.beta/' "$1" > "$1.changed" ;;
    *) exit 0 ;;
esac
mv "$1.changed" "$1"
STUB
cat > "$mini/bin/mini-command" <<'STUB'
#!/bin/bash
set -euo pipefail

case "${0##*/}" in
    security)
        case "$1" in
            find-identity)
                [[ "$#" = 4 && "$2" = -p && "$3" = codesigning ]]
                test "$4" = "$TINYCAST_SIGNING_KEYCHAIN"
                identity="$MINI_SIGNING_SHA1"
                label='Tinycast Self-Signed'
                tail=''
                valid_count=1
                case "$MINI_FAULT" in
                    wrong-identity) identity=FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF ;;
                    wrong-label) label='Other' ;;
                    expired-identity) tail=' (CSSMERR_TP_CERT_EXPIRED)'; valid_count=0 ;;
                    untrusted) tail=' (CSSMERR_TP_NOT_TRUSTED)'; valid_count=0 ;;
                    untrusted-with-valid) tail=' (CSSMERR_TP_NOT_TRUSTED)' ;;
                    trusted-without-valid) valid_count=0 ;;
                esac
                printf '%s\n' '' 'Policy: Code Signing' '  Matching identities'
                printf '  1) %s "%s"%s\n' "$identity" "$label" "$tail"
                if [ "$MINI_FAULT" = multi-identity ]; then
                    printf '  2) %s "Other"\n     2 identities found\n' "$identity"
                else
                    echo '     1 identities found'
                fi
                printf '\n%s\n' '  Valid identities only'
                if [ "$valid_count" = 1 ]; then
                    valid_identity="$identity"
                    if [ "$MINI_FAULT" = wrong-valid-sha ]; then
                        valid_identity=FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF
                    fi
                    valid_tail=''
                    if [ "$MINI_FAULT" = invalid-valid-status ]; then
                        valid_tail=' (CSSMERR_TP_NOT_TRUSTED)'
                    fi
                    printf '  1) %s "%s"%s\n' "$valid_identity" "$label" "$valid_tail"
                fi
                if [ "$MINI_FAULT" = truncated-identities ]; then exit 0; fi
                printf '     %s valid identities found\n\n' "$valid_count"
                if [ "$MINI_FAULT" = extra-identity-output ]; then echo 'Unexpected line'; fi
                ;;
            find-certificate)
                [[ "$#" = 6 && "$2 $3 $4 $5" = '-a -c Tinycast Self-Signed -p' ]]
                test "$6" = "$TINYCAST_SIGNING_KEYCHAIN"
                if [ "$MINI_FAULT" = malformed-cert ]; then echo 'No PEM'; exit 0; fi
                pem="$(base64 < "$MINI_FIXTURE/leaf")"
                if [ "$MINI_FAULT" = wrong-cert ]; then pem="$(printf 'wrong leaf' | base64)"; fi
                printf '%s\n' '-----BEGIN CERTIFICATE-----' "$pem" '-----END CERTIFICATE-----'
                if [ "$MINI_FAULT" = multi-cert ]; then
                    printf '%s\n' '-----BEGIN CERTIFICATE-----' "$pem" '-----END CERTIFICATE-----'
                fi
                ;;
            *) exit 99 ;;
        esac
        ;;
    xcodebuild)
        test "$#" = 19
        test "$1 $2 $3 $4 $5 $6 $7" = '-project Tinycast.xcodeproj -scheme Tinycast -configuration Release -derivedDataPath'
        app="$8/Build/Products/Release/Tinycast.app"
        shift 8
        test "$1 $2 $3 $4" = "ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=$MINI_SIGNING_SHA1"
        test "$5" = "OTHER_CODE_SIGN_FLAGS=--timestamp=none --keychain $TINYCAST_SIGNING_KEYCHAIN"
        test "$6 $7 $8" = 'TINYCAST_PRODUCT_NAME=Tinycast TINYCAST_BUNDLE_IDENTIFIER=com.tinycast.app TINYCAST_UPDATE_REPOSITORY=tehss1/tinycast'
        test "$9" = "MARKETING_VERSION=$MINI_BASE_VERSION-composer.$MINI_BUILD"
        test "${10}" = "CURRENT_PROJECT_VERSION=$MINI_BUILD"
        test "${11}" = build
        mkdir -p "$app"
        ;;
    diskutil)
        [[ "$#" = 9 && "$1 $2 $3" = 'image create from' ]]
        [[ -d "$4/Tinycast.app" && -L "$4/Applications" ]]
        test "$5 $6 $7" = '--format UDZO --volumeName'
        test "$8" = Tinycast
        printf 'fixture disk image\n' > "$9"
        ;;
    ditto)
        if [ "$1" = -c ]; then
            [[ "$#" = 6 && "$2 $3 $4" = '-k --keepParent --sequesterRsrc' && -d "$5" ]]
            printf 'fixture ZIP\n' > "$6"
            case "$MINI_FAULT" in
                detached-sig) ln -s missing "$6.sig" ;;
                extra-dist-file) touch "${6%/*}/extra" ;;
            esac
        else
            [[ "$#" = 4 && "$1 $2" = '-x -k' && -s "$3" && -d "$4" ]]
            case "$MINI_FAULT" in
                extract-failed) exit 1 ;;
                missing-app) exit 0 ;;
                symlink-app) ln -s "$MINI_FIXTURE" "$4/Tinycast.app" ;;
                *) mkdir "$4/Tinycast.app" ;;
            esac
        fi
        ;;
    xattr)
        [[ "$#" = 3 && "$1 $2" = '-p com.apple.quarantine' && "$3" = */zip-roundtrip/Tinycast.app ]]
        test "$MINI_FAULT" = quarantine
        ;;
    codesign)
        case "$1" in
            --verify)
                [[ "$#" = 7 && "$2 $3 $4 $5" = '--deep --strict --verbose=4 -R' ]]
                [[ "$6" = "=$MINI_REQUIREMENT" && "$7" = */zip-roundtrip/Tinycast.app ]]
                test "$MINI_FAULT" != requirement
                ;;
            -d)
                [[ "$#" = 3 && "$2" = --extract-certificates=rt && "$3" = */zip-roundtrip/Tinycast.app ]]
                [[ "$PWD" = */rt-certs ]]
                case "$MINI_FAULT" in
                    missing-rt0) exit 0 ;;
                    symlink-rt0) ln -s "$MINI_FIXTURE/leaf" rt0 ;;
                    wrong-rt0) printf 'different DER leaf\n' > rt0 ;;
                    *) cp "$MINI_FIXTURE/leaf" rt0 ;;
                esac
                ;;
            *) exit 99 ;;
        esac
        ;;
    verify-signature.sh)
        [[ "$#" = 1 && "$1" = */zip-roundtrip/Tinycast.app && -d "$1" ]]
        test "$MINI_FAULT" != signature
        ;;
    PlistBuddy)
        [[ "$#" = 3 && "$1" = -c && "$3" = */zip-roundtrip/Tinycast.app/Contents/Info.plist ]]
        field="${2#Print :}"
        if [ "$field" = "$MINI_FAULT" ]; then echo unexpected; exit 0; fi
        case "$field" in
            CFBundleIdentifier) echo com.tinycast.app ;;
            CFBundleShortVersionString) echo "$MINI_BASE_VERSION-composer.$MINI_BUILD" ;;
            CFBundleVersion) echo "$MINI_BUILD" ;;
            TinycastUpdateRepository) echo tehss1/tinycast ;;
            TinycastUpdatePublicKey) exit 1 ;;
            *) exit 99 ;;
        esac
        ;;
    lipo)
        [[ "$#" = 2 && "$1" = -archs && "$2" = */zip-roundtrip/Tinycast.app/Contents/* ]]
        printf '%s\n' "${2##*/}" >> "$MINI_FIXTURE/archs"
        if [ "${2##*/}" = "$MINI_FAULT" ]; then echo 'arm64 x86_64'; else echo arm64; fi
        ;;
    *) exit 99 ;;
esac
STUB
for command in security xcodebuild diskutil ditto xattr codesign PlistBuddy lipo; do
    ln -s mini-command "$mini/bin/$command"
done
ln -s ../bin/mini-command "$mini/Scripts/verify-signature.sh"
chmod +x "$mini/bin/forbidden" "$mini/bin/mini-command" "$mini/Scripts/release-metadata.sh"
export MINI_ROOT="$root"

run_mini_fixture() {
    local fault="$1" error="$2" build="$3"
    shift 3
    run_release_fixture "$fault" "$error" "$build" --mini "$@"
}

run_release_fixture() {
    local fault="$1" error="$2" build="$3"
    shift 3
    rm -rf "$mini/dist"
    rm -f "$mini/archs"
    local status=0
    PATH="$mini/bin:$PATH" MINI_FAULT="$fault" MINI_BUILD="$build" \
        "$BASH" "$mini/Scripts/release-local.sh" "$@" > "$mini/log" 2>&1 || status=$?
    if [ -e "$mini/forbidden" ]; then
        cat "$mini/forbidden" "$mini/log" >&2
        echo 'Mini invoked a skipped command' >&2
        exit 1
    fi
    if [ -n "$error" ]; then
        if [ "$status" -eq 0 ] || [ -e "$mini/dist" ] || ! grep -Fq -- "$error" "$mini/log"; then
            cat "$mini/log" >&2
            echo "Expected Mini rejection ($fault): $error" >&2
            exit 1
        fi
    elif [ "$status" -ne 0 ]; then
        cat "$mini/log" >&2
        exit 1
    fi
    local leftover
    for leftover in "$mini"/.tinycast-release.*; do
        if [ -e "$leftover" ] || [ -L "$leftover" ]; then
            echo "Mini left a scratch entry: $leftover" >&2
            exit 1
        fi
    done
}

mini_args=(--commit "$MINI_COMMIT" --expected-tree "$MINI_TREE" --base-version "$MINI_BASE_VERSION" --build-number 43)
for build in 1 9223372036854775807; do
    fault=pass
    if [ "$build" = 9223372036854775807 ]; then fault=untrusted; fi
    run_mini_fixture "$fault" '' "$build" "${mini_args[@]:0:6}" --build-number "$build"
    test "$(cat "$mini/archs")" = $'Tinycast\nClipboardTextHelper\nFileIndexHelper\nTinycast Dictation'
    python3 -I - "$mini/dist" "$build" <<'PYTEST'
import hashlib
import json
import os
from pathlib import Path
import sys

dist = Path(sys.argv[1])
build = int(sys.argv[2])
base_version = os.environ["MINI_BASE_VERSION"]
version = f"{base_version}-composer.{build}"
dmg, zip_file = f"Tinycast-{version}.dmg", f"Tinycast-{version}.zip"
assert {entry.name for entry in dist.iterdir()} == {dmg, zip_file, "manifest.json"}
expected = {
    "commit_sha": os.environ["MINI_COMMIT"],
    "tree_sha": os.environ["MINI_TREE"],
    "base_version": base_version,
    "build_number": build,
    "full_version": version,
    "release_tag": f"v{version}",
    "display_name": "Tinycast",
    "bundle_id": "com.tinycast.app",
    "dmg_file": dmg,
    "zip_file": zip_file,
    "signing_sha1": os.environ["MINI_SIGNING_SHA1"],
    "leaf_sha256": os.environ["MINI_LEAF_SHA256"],
    "designated_req_verified": True,
}
for kind, name in (("dmg", dmg), ("zip", zip_file)):
    data = (dist / name).read_bytes()
    assert data
    expected[f"{kind}_size"] = len(data)
    expected[f"{kind}_sha256"] = hashlib.sha256(data).hexdigest()
manifest = json.loads((dist / "manifest.json").read_text())
assert manifest == expected, manifest
assert all(type(manifest[key]) is type(value) for key, value in expected.items())
PYTEST
done

for flag in --dry-run --release-main --main-only --mini; do
    run_release_fixture "duplicate $flag" "Duplicate release option: $flag" 43 "$flag" "$flag"
done
for flag in --dry-run --release-main --main-only; do
    run_mini_fixture "incompatible $flag" '--mini cannot be combined' 43 "${mini_args[@]}" "$flag"
done
run_release_fixture standalone-main-only '--main-only requires --release-main' 43 --main-only

for flag in --commit --expected-tree --base-version --build-number; do
    set --
    for ((i=0; i<${#mini_args[@]}; i+=2)); do
        if [ "${mini_args[i]}" = "$flag" ]; then
            value="${mini_args[i+1]}"
        else
            set -- "$@" "${mini_args[i]}" "${mini_args[i+1]}"
        fi
    done
    run_mini_fixture "$flag omitted" "$flag" 43 "$@"
    run_mini_fixture "$flag without value" "Missing value for $flag" 43 "$@" "$flag"
    run_mini_fixture "$flag malformed" "$flag" 43 "$@" "$flag" invalid
    run_mini_fixture "duplicate $flag" "Duplicate release option: $flag" 43 "${mini_args[@]}" "$flag" invalid
    run_release_fixture "non-Mini $flag" 'require --mini' 43 "$flag" "$value"
done
for invalid in 0 01 -1 9223372036854775808 100000000000000000000; do
    run_mini_fixture invalid-build --build-number 43 "${mini_args[@]:0:6}" --build-number "$invalid"
done
for type in directory file dangling-link; do
    case "$type" in
        directory) mkdir "$mini/.git" ;;
        file) touch "$mini/.git" ;;
        dangling-link) ln -s missing "$mini/.git" ;;
    esac
    run_mini_fixture "$type" 'without .git' 43 "${mini_args[@]}"
    rm -rf "$mini/.git"
done
for version in 0.0.0 "$MINI_BASE_VERSION"$'\n\n'; do
    printf '%s\n' "$version" > "$mini/Config/composer-base-version"
    run_mini_fixture mismatched-config 'must contain one line matching --base-version' 43 "${mini_args[@]}"
done
rm "$mini/Config/composer-base-version"
run_mini_fixture missing-config 'Config/composer-base-version must be a regular file' 43 "${mini_args[@]}"
ln -s "$root/Config/composer-base-version" "$mini/Config/composer-base-version"
run_mini_fixture symlinked-config 'Config/composer-base-version must be a regular file' 43 "${mini_args[@]}"
rm "$mini/Config/composer-base-version"
cp "$root/Config/composer-base-version" "$mini/Config/"
for variable in TINYCAST_SIGNING_KEYCHAIN TINYCAST_EXPECTED_SIGNING_SHA1 TINYCAST_EXPECTED_LEAF_SHA256 TINYCAST_EXPECTED_DESIGNATED_REQ; do
    (unset "$variable"; run_mini_fixture missing-env "$variable" 43 "${mini_args[@]}")
done
ln -s signing.keychain-db "$mini/linked-keychain"
touch "$mini/keychain with space"
for path in "$mini/missing-keychain" "$mini/linked-keychain" "$mini/keychain with space"; do
    TINYCAST_SIGNING_KEYCHAIN="$path" run_mini_fixture bad-keychain TINYCAST_SIGNING_KEYCHAIN 43 "${mini_args[@]}"
done
TINYCAST_EXPECTED_SIGNING_SHA1=0123456789abcdef0123456789abcdef01234567 \
    run_mini_fixture lowercase-sha1 TINYCAST_EXPECTED_SIGNING_SHA1 43 "${mini_args[@]}"
TINYCAST_EXPECTED_LEAF_SHA256=wrong \
    run_mini_fixture invalid-leaf TINYCAST_EXPECTED_LEAF_SHA256 43 "${mini_args[@]}"

while IFS='|' read -r fault error; do
    run_mini_fixture "$fault" "$error" 43 "${mini_args[@]}"
done <<'CASES'
wrong-identity|Expected exactly one matching signing identity
wrong-label|Expected exactly one matching signing identity
expired-identity|Expected exactly one matching signing identity
untrusted-with-valid|Expected exactly one matching signing identity
trusted-without-valid|Expected exactly one matching signing identity
multi-identity|Expected exactly one matching signing identity
wrong-valid-sha|Expected exactly one matching signing identity
invalid-valid-status|Expected exactly one matching signing identity
truncated-identities|Expected exactly one matching signing identity
extra-identity-output|Expected exactly one matching signing identity
malformed-cert|Expected exactly one PEM certificate
wrong-cert|Expected exactly one PEM certificate
multi-cert|Expected exactly one PEM certificate
tag|Expected a stable Composer release tag
name|Unexpected display name
bundle|Unexpected bundle identifier
dmg|Unexpected DMG filename
zip|Unexpected ZIP filename
extract-failed|Could not extract the ZIP
missing-app|Missing or invalid extracted app
symlink-app|Missing or invalid extracted app
quarantine|The extracted app is quarantined
requirement|The extracted app failed designated requirement verification
signature|The extracted app failed signature verification
missing-rt0|Missing or invalid extracted leaf certificate
symlink-rt0|Missing or invalid extracted leaf certificate
wrong-rt0|Extracted leaf SHA-256 mismatch
CFBundleIdentifier|Extracted app has unexpected CFBundleIdentifier
CFBundleShortVersionString|Extracted app has unexpected CFBundleShortVersionString
CFBundleVersion|Extracted app has unexpected CFBundleVersion
TinycastUpdateRepository|Extracted app has unexpected TinycastUpdateRepository
TinycastUpdatePublicKey|The extracted app contains TinycastUpdatePublicKey
Tinycast|Tinycast: expected arm64 alone
ClipboardTextHelper|ClipboardTextHelper: expected arm64 alone
FileIndexHelper|FileIndexHelper: expected arm64 alone
Tinycast Dictation|Tinycast Dictation: expected arm64 alone
detached-sig|The Mini ZIP has an unexpected detached signature
extra-dist-file|Unexpected entries in staged dist
CASES
echo 'Offline Mini packaging, manifest and rejection fixtures passed.'
