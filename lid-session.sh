#!/bin/bash
# Runs as root for one closed-lid session, after the user approves the macOS
# administrator prompt. It keeps that privilege only so it can undo its own change.
#   lid-session.sh <app pid> <session file>   hold until the app exits or removes the file
#   lid-session.sh restore                    turn normal sleep back on
# It never writes to user-controlled paths.
set -u

sleep_disabled() {
    /usr/bin/pmset -g </dev/null | /usr/bin/awk '$1 == "SleepDisabled" {print $2}'
}

# Trust the setting itself, not just the exit status of pmset.
set_sleep_disabled() {
    /usr/bin/pmset -a disablesleep "$1" </dev/null >/dev/null 2>&1
    [ "$(sleep_disabled)" = "$1" ]
}

restore() {
    trap - EXIT
    trap '' HUP INT TERM PIPE
    for _ in 1 2 3; do
        if [ "$(sleep_disabled)" = 0 ] || set_sleep_disabled 0; then
            echo restored
            exit 0
        fi
        /bin/sleep 1
    done
    echo restore-failed
    exit 1
}

if [ "${1:-}" = restore ]; then restore; fi

app_pid=${1:?}
session=${2:?}
app_start=$(/bin/ps -p "$app_pid" -o lstart=)

# Comparing the start time protects against a reused process ID.
wanted() {
    [ -e "$session" ] && [ -n "$app_start" ] &&
        [ "$(/bin/ps -p "$app_pid" -o lstart=)" = "$app_start" ]
}

# The app may have quit or cancelled while the password prompt was open.
if ! wanted; then echo cancelled; exit 0; fi

case "$(sleep_disabled)" in
    0) ;;
    1) echo existing; exit 0 ;;
    *) echo unavailable; exit 0 ;;
esac

# Arm cleanup before making the change so there is no unprotected gap.
trap restore EXIT HUP INT TERM
trap '' PIPE
set_sleep_disabled 1 || restore
while wanted; do /bin/sleep 1; done
restore
