#!/bin/bash
# Every power and permission command is replaced by a mock. Nothing here changes
# this Mac's settings, asks for a password or touches an installed Cafe.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'pkill -f "${tmp:?}/" || true; rm -rf "${tmp:?}"' EXIT
fail() { echo "FAILED: $*" >&2; exit 1; }

# Each scenario gets a new $CASE folder. Files in it control the mocks.
# Changing the setting needs "root", as it does for real.
cat > "$tmp/pmset" <<'MOCK'
#!/bin/bash
if [ "$*" = -g ]; then
    [ -e "$CASE/unreadable" ] || printf 'System-wide power settings:\n SleepDisabled\t\t%s\n standby 1\n' "$(cat "$CASE/state")"
    exit 0
fi
[ "$1 $2" = "-a disablesleep" ] || exit 64
if [ "${MOCK_ROOT:-}" != 1 ]; then echo unprivileged >> "$CASE/log"; exit 77; fi
echo "$3" >> "$CASE/log"
[ ! -e "$CASE/slow" ] || sleep 1
[ ! -e "$CASE/fail-$3" ] || exit 1
echo "$3" > "$CASE/state"
MOCK
cat > "$tmp/caffeinate" <<'MOCK'
#!/bin/bash
echo "$1" >> "$CASE/caffeinate.log"
while kill -0 "$3" 2>/dev/null; do sleep 0.1; done
MOCK
# Like the real prompt: can wait, be declined, and be killed separately from the helper.
cat > "$tmp/osascript" <<'MOCK'
#!/bin/bash
echo prompt >> "$CASE/prompts"
while [ "${1:-}" = -e ]; do shift 2; done
while [ -e "$CASE/hold" ]; do sleep 0.1; done
if [ -e "$CASE/deny" ]; then echo "execution error: User canceled. (-128)" >&2; exit 1; fi
if [ -e "$CASE/broken" ]; then echo "execution error: not allowed (-60007)" >&2; exit 1; fi
source=$1; shift
MOCK_ROOT=1 /bin/bash -p -c "$source" cafe-lid "$@" > "$CASE/helper.out" 2>&1 &
echo $! > "$CASE/helper.pid"
wait $! || { echo "execution error (1)" >&2; exit 1; }
cat "$CASE/helper.out"
MOCK
chmod +x "$tmp"/{pmset,caffeinate,osascript}

mock() {
    sed -e "s|/usr/bin/pmset|$tmp/pmset|g" -e "s|/usr/bin/osascript|$tmp/osascript|g" \
        -e "s|/usr/bin/caffeinate|$tmp/caffeinate|g" "$1"
}
mock lid-session.sh > "$tmp/lid-session.sh"
mock main.swift | sed -e 's/startTimedSession(seconds: 30 \* 60)/startTimedSession(seconds: launchSeconds)/' \
    -e 's|private let supportFolder = FileManager.default|private let supportFolder = URL(fileURLWithPath: caseFolder + "/support")|' \
    -e 's|^        \.urls(for: \.applicationSupportDirectory, in: \.userDomainMask)\[0\]|        |' \
    -e '/^let app =/,$d' > "$tmp/main.swift"
# Refuse to run if a real command or the real support folder survived the substitutions.
if grep -nE '/usr/bin/(pmset|osascript|caffeinate|sudo)|applicationSupportDirectory' "$tmp/main.swift" "$tmp/lid-session.sh"; then
    fail "a real path is still in the test build"
fi
grep -q 'startTimedSession(seconds: 30 \* 60)' main.swift || fail "launch should start 30 minutes"
if grep -n 'sudo' main.swift lid-session.sh; then fail "sudo should not be used"; fi

# new_case <name> [initial SleepDisabled]
new_case() {
    export CASE="$tmp/case-$1"
    # Stands in for ~/Library/Application Support, with the app's own path below it.
    lid_files="$CASE/support/io.github.yc-codes.Cafe/closed-lid"
    record="$lid_files/restore-pending"
    mkdir -p "$lid_files"
    touch "$CASE"/{log,prompts,caffeinate.log,session}
    echo "${2:-0}" > "$CASE/state"
}
writes() { local got; got=$(tr '\n' ' ' < "$CASE/log"); [ "$got" = "$1" ] || fail "$2: writes were '$got', expected '$1'"; }
state() { [ "$(cat "$CASE/state")" = "$1" ] || fail "$2: SleepDisabled should be $1"; }
# Limit concurrent AppKit launches on hosted runners so scheduling delays
# don't dominate the main-thread responsiveness checks.
jobs_started=()
start() {
    if [[ ${GITHUB_ACTIONS:-} == true && ${#jobs_started[@]} -ge 3 ]]; then
        finish
    fi
    ( "$@" ) > "$tmp/$*.result" 2>&1 &
    jobs_started+=("$!:$*")
}
finish() {
    local job failed=0
    for job in "${jobs_started[@]}"; do
        if wait "${job%%:*}"; then echo "ok: ${job#*:}"; else failed=1; echo "FAILED: ${job#*:}"; cat "$tmp/${job#*:}.result"; fi
    done
    jobs_started=()
    [ $failed = 0 ] || exit 1
}
wait_for() { for _ in $(seq 80); do if eval "$1"; then return; fi; sleep 0.1; done; fail "timed out: $1"; }
# A helper that wrongly keeps holding must fail the test, not hang it.
limit() { perl -e 'alarm 15; exec @ARGV' "$@"; }
says() { local got; got=$(MOCK_ROOT=1 limit /bin/bash -p "$tmp/lid-session.sh" "${@:2}") || true; [ "$got" = "$1" ] || fail "helper said '$got', expected '$1'"; }

# --- Helper on its own ---
helper_rules() {
    new_case existing-helper 1; says existing $$ "$CASE/session"; writes "" "existing setting"; state 1 "existing setting"
    new_case unreadable-helper; touch "$CASE/unreadable"; says unavailable $$ "$CASE/session"; writes "" "unreadable setting"
    new_case cancelled-helper; says cancelled $$ "$CASE/missing"; writes "" "cancelled before start"
    new_case rejected-helper; touch "$CASE/fail-1"; says restored $$ "$CASE/session"; writes "1 " "change rejected"; state 0 "change rejected"
    new_case restore-helper 1; says restored restore; writes "0 " restore; state 0 restore
    new_case retry-helper 1; touch "$CASE/fail-0"; says restore-failed restore; writes "0 0 0 " "restore retries"
}
helper_signal() {
    new_case "signal-$1"
    # Background jobs ignore INT, and bash can't trap a signal it inherited as ignored.
    MOCK_ROOT=1 perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' \
        /bin/bash -p "$tmp/lid-session.sh" $$ "$CASE/session" >/dev/null & pid=$!
    wait_for '[ "$(cat "$CASE/state")" = 1 ]'
    kill -"$1" $pid
    wait_for '! kill -0 $pid 2>/dev/null'
    wait $pid || fail "helper exit after $1"
    state 0 "helper $1"; writes "1 0 " "helper $1"
}
start helper_rules
for signal in TERM HUP INT; do start helper_signal $signal; done

# --- The app, driven through its menu actions ---
cat > "$tmp/test-head.swift" <<'SWIFT'
import Cocoa
var launchSeconds: TimeInterval = 60
let caseFolder = ProcessInfo.processInfo.environment["CASE"]!
SWIFT
cat > "$tmp/test-tail.swift" <<'SWIFT'
func touch(_ name: String) { FileManager.default.createFile(atPath: caseFolder + "/" + name, contents: nil) }
func clear(_ name: String) { try? FileManager.default.removeItem(atPath: caseFolder + "/" + name) }
func setState(_ value: String) { try! value.write(toFile: caseFolder + "/state", atomically: true, encoding: .utf8) }
func read(_ name: String) -> String {
    ((try? String(contentsOfFile: caseFolder + "/" + name, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}
func lines(_ name: String) -> [String] { read(name).split(separator: "\n").map(String.init) }
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { fputs("FAILED: \(what) (line \(line))\n", stderr); exit(1) }
}
func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
func waitFor(_ what: String, _ timeout: TimeInterval = 12, line: Int = #line, _ ok: () -> Bool) {
    let end = Date().addingTimeInterval(timeout)
    while !ok() && Date() < end { spin(0.05) }
    check(ok(), what, line: line)
}
/// The main thread must never wait for a prompt, helper or pipe.
func quick(_ what: String, line: Int = #line, _ work: () -> Void) {
    let start = Date()
    work()
    check(Date().timeIntervalSince(start) < 0.5, "\(what) blocked the main thread", line: line)
}

extension AppDelegate {
    var pending: Bool { FileManager.default.fileExists(atPath: pendingFile.path) }
    func launch() { applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)) }
    func allowLid() {
        check(active, "a session is running before opting in")
        confirmLid = { true }
        quick("opt in") { toggleLid() }
        waitFor("closed-lid mode on") { self.lid == .on }
        check(read("state") == "1" && pending, "setting changed and recorded")
        check(summary.title.contains("Lid can be closed") && lidItem.state == .on, "menu shows closed-lid mode")
    }
    func settled(line: Int = #line) { waitFor("settled", line: line) { self.lid == .off && self.lidRun == nil } }

    func run(_ mode: String) {
        switch mode {
        case "defaults":
            launchSeconds = 0.6
            quick("launch") { launch() }
            check(active && summary.title.contains("Awake until"), "launch starts a timed session")
            check(presetItems.map { $0.representedObject as? TimeInterval } == [1800, 3600, 7200, 18000], "presets")
            startTimedSession(seconds: 1.5)
            spin(0.9)
            check(active && summary.title.contains("Lid open only"), "new preset replaces old timer")
            waitFor("timer ends session", 3) { !self.active }
            check(summary.title == "Cafe is off" && !lidItem.isEnabled, "off state")
            quick("indefinite") { toggle() }
            check(active && autoOffTimer == nil && summary.title.contains("Awake indefinitely"), "indefinite")
            activateFor(presetItems[1])
            waitFor("one caffeinate per session") { lines("caffeinate.log").count == 2 }
            check(autoOffTimer != nil, "preset adds a timer to the running session")
            autoOffTimer?.invalidate()
            autoOffTimer = Timer(fire: Date().addingTimeInterval(-5), interval: 0, repeats: false) { _ in }
            checkExpiry()
            check(!active, "wake after the end time stops the session")
            toggle()
            caffeinate?.terminate()
            waitFor("caffeinate death noticed") { !self.active }
            check(summary.title.contains("Couldn’t keep Mac awake"), "failure is shown")
            toggle(); toggle()
            spin(0.5)
            check(applicationShouldTerminate(NSApplication.shared) == .terminateNow, "quit is immediate")
            check(lines("prompts").isEmpty && lines("log").isEmpty && !pending, "ordinary use never asks or changes settings")

        case "optin":
            launch()
            confirmLid = { false }
            toggleLid()
            spin(0.5)
            check(lid == .off && lines("prompts").isEmpty, "declining the warning does nothing")
            allowLid()
            activateFor(presetItems[1])
            check(lid == .on, "changing the timer keeps this session’s choice")
            touch("slow")
            quick("stop") { toggle() }
            check(!active && summary.title == "Cafe is off · Restoring normal sleep", "restoring is shown")
            quick("new session while restoring") { toggle() }
            check(active && !lidItem.isEnabled, "can start again while restoring")
            settled()
            check(active && !pending && read("state") == "0", "old cleanup leaves the new session running")
            check(summary.title.contains("Lid open only"), "opt-in is not remembered")
            clear("slow")
            allowLid()
            toggleLid()
            settled()
            check(active && lines("log") == ["1", "0", "1", "0"] && lines("prompts").count == 2, "each opt-in asks")
            startTimedSession(seconds: 3)
            allowLid()
            waitFor("timer ends session") { !self.active }
            settled()
            check(read("state") == "0" && summary.title == "Cafe is off", "timer restores sleep")

        case "late-consent":
            launchSeconds = 0.4
            launch()
            confirmLid = { spin(0.8); return true }
            toggleLid()
            spin(0.5)
            check(!active && lid == .off && lines("prompts").isEmpty, "consent after the session ended is ignored")

        case "denied":
            launch()
            confirmLid = { true }
            touch("deny")
            toggleLid()
            waitFor("denied") { self.lid == .off }
            check(active && summary.title.contains("permission not given") && !pending, "denied keeps the session")
            clear("deny"); touch("broken")
            toggleLid()
            waitFor("prompt failed") { self.lid == .off }
            check(active && summary.title.contains("Closed-lid mode unavailable") && !pending, "failure keeps the session")
            clear("broken"); touch("fail-1")
            toggleLid()
            waitFor("change rejected") { self.lid == .off }
            check(active && summary.title.contains("unavailable") && !pending, "rejected change keeps the session")
            clear("fail-1"); touch("unreadable")
            toggleLid()
            settled()
            check(lines("prompts").count == 3, "no prompt if the setting can’t be read")

        case "cancel":
            launch()
            confirmLid = { true }
            touch("hold")
            quick("request") { toggleLid() }
            waitFor("prompt open") { lines("prompts").count == 1 }
            check(summary.title.contains("Waiting for closed-lid permission"), "waiting is shown")
            quick("stop during prompt") { stopAssertion() }
            settled()
            clear("hold")
            spin(1)
            check(!active && lines("log").isEmpty && !pending, "a cancelled prompt changes nothing")
            // Permission given at the same moment as Stop.
            toggle(); toggleLid()
            waitFor("helper started") { !read("helper.pid").isEmpty }
            toggle()
            settled()
            spin(1.5)
            check(read("state") == "0" && !pending, "late permission is undone")

        case "existing":
            launch()
            confirmLid = { true }
            waitFor("existing shown") { self.summary.title.contains("Sleep already disabled by system") }
            check(!lidItem.isEnabled, "nothing to opt in to")
            toggleLid(); settled()
            toggle(); spin(0.5)
            check(lines("prompts").isEmpty && lines("log").isEmpty && read("state") == "1", "existing setting untouched")
            // Set by something else while the prompt is open.
            setState("0")
            toggle(); touch("hold"); toggleLid()
            waitFor("prompt open") { lines("prompts").count == 1 }
            setState("1")
            clear("hold")
            waitFor("existing noticed") { self.lid == .off }
            stopAssertion(); spin(1.5)
            check(lines("log").isEmpty && read("state") == "1" && !pending, "setting made by others untouched")

        case "helper-dies":
            launch(); allowLid()
            kill(pid_t(read("helper.pid"))!, SIGTERM)
            waitFor("helper stop noticed") { self.lid == .off }
            check(active && summary.title.contains("Closed-lid mode stopped") && read("state") == "0", "session goes on")
            allowLid()
            kill(pid_t(read("helper.pid"))!, SIGKILL) // no chance to clean up
            waitFor("failure noticed") { self.lid == .failed }
            check(active && pending && read("state") == "1", "failure recorded")
            check(summary.title.contains("Couldn’t restore normal sleep") && !restoreItem.isHidden && !lidItem.isEnabled, "recovery offered")
            touch("deny")
            quick("restore") { restoreSleep() }
            waitFor("restore declined") { self.lid == .failed }
            check(pending, "declined recovery stays available")
            clear("deny")
            restoreSleep()
            settled()
            check(active && !pending && read("state") == "0" && restoreItem.isHidden, "recovered")

        case "restore-fails":
            launch(); allowLid()
            touch("fail-0")
            quick("stop") { toggle() }
            waitFor("failure noticed", 20) { self.lid == .failed }
            check(pending && summary.title.contains("Couldn’t restore normal sleep"), "failure shown")
            toggle(); check(active, "ordinary sessions still work"); toggle()
            var asked = 0
            confirmQuit = { asked += 1; return false }
            check(applicationShouldTerminate(NSApplication.shared) == .terminateNow && asked == 0, "logout is not held up")
            quitRequested = true
            check(applicationShouldTerminate(NSApplication.shared) == .terminateCancel && asked == 1, "Quit warns")
            // Fixed elsewhere: no prompt needed.
            setState("0")
            restoreSleep(); settled()
            check(lines("prompts").count == 1 && !pending, "no needless prompt")

        case "turned-off-elsewhere":
            launch(); allowLid()
            setState("0")
            menuWillOpen(statusItem.menu!)
            waitFor("change noticed") { self.lid != .on }
            settled()
            check(active && summary.title.contains("Closed-lid mode stopped") && lines("log") == ["1"], "menu corrects itself")

        case "crash":
            launch(); allowLid()
            kill(getpid(), SIGKILL)

        case "relaunch-clean":
            launch()
            check(active, "launch session starts during the check")
            settled()
            check(!pending && lines("prompts").count == 1, "leftover record cleared without a prompt")

        case "relaunch-stuck":
            quick("launch") { launch() }
            waitFor("leftover setting noticed") { self.lid == .failed }
            check(active && !restoreItem.isHidden && lines("prompts").isEmpty && lines("log").isEmpty, "asks before changing anything")
            restoreSleep(); settled()
            check(!pending && read("state") == "0", "recovered after relaunch")

        case "owner":
            launch()
            confirmLid = { true }
            toggleLid()
            waitFor("owner’s mode on", 40) { self.lid == .on }
            touch("owner-on")
            waitFor("released", 40) { !read("release").isEmpty }
            check(lid == .on && active, "owner undisturbed")
            toggle(); settled()
            check(!pending && read("state") == "0", "owner cleans up")

        case "second":
            // Another instance has a request open or closed-lid mode on.
            let files = { (try? FileManager.default.subpathsOfDirectory(atPath: self.supportFolder.path))?.sorted() }
            let before = files()
            check(before?.contains { $0.hasSuffix("/active") } == true, "owner has a session")
            confirmLid = { check(false, "asked for a session it can’t have"); return false }
            quick("launch") { launch() }
            for _ in 0..<2 {
                check(active && lid == .off && lidRun == nil && restoreItem.isHidden, "no recovery of a running session")
                quick("opt in") { toggleLid() }
                check(lid == .off && lidNote?.contains("Another open Cafe") == true, "opt-in explained")
                menuWillOpen(statusItem.menu!)
                spin(0.7)
            }
            restoreSleep()
            toggle(); toggle(); toggle()
            check(!active && applicationShouldTerminate(NSApplication.shared) == .terminateNow, "ordinary sessions and quit work")
            applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            check(files() == before && read(String(pendingFile.path.dropFirst(caseFolder.count + 1))) == "owner’s", "owner’s files untouched")
            check(lines("prompts").count == 1, "no prompt from the second instance")

        case "successor":
            launch()
            check(lidLock == nil && lid == .off, "not in charge yet")
            touch("successor-ready")
            waitFor("owner gone", 40) { !read("owner-gone").isEmpty }
            confirmLid = { check(false, "asked before recovering"); return false }
            toggleLid()
            check(lid == .stopping && pending, "opting in recovers first and keeps the record")
            waitFor("leftover setting noticed") { self.lid == .failed }
            check(!restoreItem.isHidden && lines("prompts").count == 1, "recovery offered without a prompt")
            restoreSleep(); settled()
            check(!pending && read("state") == "0", "recovered")
            allowLid(); toggle(); settled()

        case "script":
            print(Self.adminScript.joined(separator: "\n"))

        case "quit":
            allowLid(); quit()

        case "quit-failed":
            allowLid()
            touch("fail-0")
            confirmQuit = { [unowned self] in
                touch("asked")
                check(self.lid == .failed && self.pending, "asked only after restoring failed")
                return true
            }
            quit()

        default: check(false, "unknown mode \(mode)")
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
let mode = CommandLine.arguments[1]
DispatchQueue.global().asyncAfter(deadline: .now() + 50) { check(false, "\(mode) did not finish") }
if mode.hasPrefix("quit") {
    // The real AppKit run loop and termination path.
    app.delegate = delegate
    // Not DispatchQueue.main: like a menu click, this must let main-queue work run while it waits.
    RunLoop.main.add(Timer(timeInterval: 0.5, repeats: false) { _ in delegate.run(mode) }, forMode: .default)
    app.run()
} else {
    delegate.run(mode)
}
SWIFT
mkdir "$tmp/build"
cat "$tmp/test-head.swift" "$tmp/main.swift" "$tmp/test-tail.swift" > "$tmp/build/main.swift"
swiftc "$tmp/build/main.swift" -o "$tmp/check"

app() { "$tmp/check" "$1" || fail "app: $1"; }
scenario() { new_case "$@"; app "$1"; }
quit_restores() {
    scenario quit; state 0 quit; writes "1 0 " quit
    [ ! -e "$record" ] || fail "quit left a record"
}
quit_when_restore_fails() {
    scenario quit-failed
    [ -e "$CASE/asked" ] && [ -e "$record" ] || fail "failed restore on quit"
}
# App force quit: the helper restores sleep by itself.
force_quit() {
    new_case crash
    local status=0; "$tmp/check" crash 2>/dev/null || status=$?
    [ $status = 137 ] || fail "crash exit $status"
    wait_for '[ "$(cat "$CASE/state")" = 0 ]'; writes "1 0 " crash
    [ -e "$record" ] || fail "crash record missing"
    app relaunch-clean
}
# App and helper both gone, as after power loss.
power_loss() { new_case power-loss 1; touch "$record"; app relaunch-stuck; }
# Launch cleans up its own leftovers and nothing else, however similar the name.
unrelated_files() {
    new_case unrelated
    local id=00000000-0000-4000-8000-00000000000 other="$CASE/support/Cafe" path kept
    mkdir -p "$other/lid-photos" "$other/lid-${id}1" "$lid_files"/{lid-photos,lid-,"lid-${id}1","lid-${id}2","lid-${id}3 copy"}
    kept=("$other"/{restore-pending,lid-notes.txt,lid-photos/a.jpg,"lid-${id}1/active"}
        "$lid_files"/{notes.txt,lid-notes.txt,lid-photos/active,lid-/active,"lid-${id}2/mine.txt","lid-${id}3 copy/active","lid-${id}4"})
    for path in "${kept[@]}"; do echo keep > "$path"; done
    touch "$lid_files/lid-${id}1"/{active,output} "$lid_files/lid-${id}2"/{active,output}
    app defaults
    for path in "${kept[@]}"; do [ "$(cat "$path")" = keep ] || fail "removed $path"; done
    [ ! -e "$lid_files/lid-${id}1" ] || fail "leftover session kept"
    [ "$(ls "$lid_files/lid-${id}2")" = mine.txt ] || fail "leftover session files kept"
}
# Starts an instance that keeps running as $owner, with its password prompt open.
start_owner() {
    touch "$CASE/hold"
    "$tmp/check" owner & owner=$!
    wait_for '[ -s "$CASE/prompts" ]'
}
second_instance() {
    new_case second
    start_owner
    echo "owner’s" > "$record"
    app second # the setting still reads as normal, which would clear the record
    rm "$CASE/hold"; wait_for '[ -e "$CASE/owner-on" ]'
    app second # the setting reads as disabled, which would offer to restore it
    state 1 "second instance"; writes "1 " "second instance"
    echo now > "$CASE/release"
    wait "$owner" || fail "owner disturbed"
    writes "1 0 " "owner finished"
}
# The owner and its helper both vanish while another instance is already open.
owner_dies() {
    new_case owner-dies
    start_owner
    rm "$CASE/hold"; wait_for '[ -e "$CASE/owner-on" ]'
    "$tmp/check" successor & local successor=$!
    wait_for '[ -e "$CASE/successor-ready" ]'
    kill -KILL "$owner" "$(cat "$CASE/helper.pid")"
    wait "$owner" || true
    state 1 "owner died"
    echo now > "$CASE/owner-gone"
    wait "$successor" || fail "successor"
    writes "1 0 1 0 " successor
}
# A prompt that outlives the app must not keep the lock, and approving it must do nothing.
orphan_prompt() {
    new_case orphan-prompt
    start_owner
    kill -KILL "$owner"; wait "$owner" || true
    app relaunch-clean
    rm "$CASE/hold"
    wait_for 'grep -qs cancelled "$CASE/helper.out"'
    writes "" "orphan prompt"
}
# Compile the real AppleScript, then run it with the privilege request removed.
applescript() {
    new_case applescript 1
    "$tmp/check" script > "$tmp/admin.applescript"
    osacompile -o "$tmp/admin.scpt" "$tmp/admin.applescript"
    sed 's/ with administrator privileges//' "$tmp/admin.applescript" > "$tmp/plain.applescript"
    if grep -q administrator "$tmp/plain.applescript"; then fail "privilege request not removed"; fi
    touch "$CASE/it's a session"
    [ "$(limit osascript "$tmp/plain.applescript" "$(cat "$tmp/lid-session.sh")" $$ "$CASE/it's a session")" = existing ] || fail "AppleScript arguments"
    writes "" AppleScript
}
for mode in defaults optin late-consent denied cancel helper-dies restore-fails turned-off-elsewhere; do
    start scenario $mode
done
start scenario existing 1
for name in quit_restores quit_when_restore_fails force_quit power_loss unrelated_files second_instance owner_dies orphan_prompt applescript; do start $name; done
finish

wait_for '! pgrep -f "$tmp/(caffeinate|osascript|lid-session)|cafe-lid.*$tmp" >/dev/null'
echo "ok: no leftover processes"
echo "Session tests passed"
