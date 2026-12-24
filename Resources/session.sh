#!/bin/sh
# Invoke this constant script TEXT, never a user-writable script file, as root:
# umask 022; /usr/bin/lockf -k -t 0 \
#   '/Library/Application Support/local.ari.LidStay.operation-lock' \
#   /bin/sh -c '<this text>' lidstay mode parentPID parentStart leasePath token
# The outer kernel lock is mandatory: it serializes start, cleanup and recovery
# and is released even if this shell is killed. The empty lock file may remain.
# This script has no environment overrides or arbitrary command execution.
set -u
PATH=/usr/bin:/bin:/usr/sbin:/sbin
LC_ALL=C
export PATH LC_ALL
umask 022
STATE='/Library/Application Support/local.ari.LidStay'
EXPECTED_ROOT_UID=0
owns_state=0
armed=0
original=''
finished=0

fail() { printf '%s\n' "$2" >&2; exit "$1"; }
is_regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
is_root_file() {
    is_regular "$1" && [ "$(/usr/bin/stat -f '%u %Lp' "$1" 2>/dev/null)" = "$EXPECTED_ROOT_UID 644" ]
}
is_state_dir() {
    [ -d "$STATE" ] && [ ! -L "$STATE" ] &&
        [ "$(/usr/bin/stat -f '%u %Lp' "$STATE" 2>/dev/null)" = "$EXPECTED_ROOT_UID 755" ]
}
ps_start() { /bin/ps -p "$1" -o lstart= 2>/dev/null | /usr/bin/sed -e 's/^ *//' -e 's/ *$//'; }
valid_pid() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "${#1}" -le 10 ] && [ "$1" -gt 1 ] 2>/dev/null
}
valid_start() {
    case "$1" in ''|*[!a-zA-Z0-9:\ ]*) return 1 ;; esac
    [ "${#1}" -le 64 ]
}
read_field() {
    is_root_file "$STATE/$1" || return 1
    [ "$(/usr/bin/stat -f '%z' "$STATE/$1")" -le 256 ] || return 1
    /bin/cat "$STATE/$1"
}
write_field() {
    # STATE is a root-owned, non-writable directory. Rename makes UI reads atomic.
    printf '%s\n' "$2" > "$STATE/$1.new" &&
        /bin/chmod 644 "$STATE/$1.new" &&
        /bin/mv -f "$STATE/$1.new" "$STATE/$1"
}
validate_state_files() {
    is_state_dir || return 1
    for item in "$STATE"/* "$STATE"/.[!.]* "$STATE"/..?*; do
        [ -e "$item" ] || [ -L "$item" ] || continue
        case "${item##*/}" in
            original|token|worker_pid|worker_start|status|original.new|token.new|worker_pid.new|worker_start.new|status.new)
                is_root_file "$item" || return 1 ;;
            *) return 1 ;;
        esac
    done
}
remove_state() {
    validate_state_files || return 1
    for field in original token worker_pid worker_start status; do
        /bin/rm -f "$STATE/$field" "$STATE/$field.new" || return 1
    done
    /bin/rmdir "$STATE"
}
read_power() {
    # Missing/duplicate/malformed values are errors, never interpreted as zero.
    /usr/bin/pmset -g 2>/dev/null | /usr/bin/awk '
        $1 == "SleepDisabled" { count++; value=$2 }
        END { if (count == 1 && (value == "0" || value == "1")) print value; else exit 1 }
    '
}
set_power_verified() {
    desired=$1
    # Some pmset versions report write errors with a zero process exit status.
    /usr/bin/pmset disablesleep "$desired" >/dev/null 2>&1 || :
    attempt=0
    while [ "$attempt" -lt 20 ]; do
        actual=$(read_power) || actual=''
        [ "$actual" = "$desired" ] && return 0
        attempt=$((attempt + 1))
        /bin/sleep 0.1
    done
    return 1
}
restore_state() {
    write_field status restoring || return 1
    set_power_verified "$original" || { write_field status error || :; return 1; }
    write_field status restored || return 1
    remove_state
}
finish() {
    result=$?
    trap - 0 HUP INT TERM
    [ "$finished" -eq 0 ] || exit "$result"
    finished=1
    if [ "$owns_state" -eq 1 ]; then
        if [ "$armed" -eq 1 ]; then
            if ! restore_state; then
                write_field status error || :
                printf '%s\n' 'Recovery failed; saved state was retained. Use Recover before enabling again.' >&2
                result=6
            fi
        else
            # No pmset write has happened before armed is set.
            remove_state || result=5
        fi
    fi
    exit "$result"
}
# Install cleanup before the first possible state or power mutation.
trap finish 0
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

[ "$#" -eq 5 ] || fail 2 'Expected five arguments.'
mode=$1
parent_pid=$2
parent_start=$3
lease=$4
token=$5
case "$mode" in start|recover) ;; *) fail 2 'Invalid mode.' ;; esac
valid_pid "$parent_pid" && valid_start "$parent_start" || fail 2 'Invalid parent identity.'
case "$lease" in /*) ;; *) fail 2 'Lease path must be absolute.' ;; esac
carriage_return=$(printf '\r')
case "$lease" in *'
'*|*"$carriage_return"*) fail 2 'Invalid lease path.' ;; esac
[ "${#lease}" -le 4096 ] || fail 2 'Lease path is too long.'
printf '%s\n' "$token" | /usr/bin/grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' || fail 2 'Invalid token.'
[ "$(/usr/bin/id -u)" = "$EXPECTED_ROOT_UID" ] || fail 3 'Administrator authorization is required.'

if [ "$mode" = recover ]; then
    if [ ! -e "$STATE" ] && [ ! -L "$STATE" ]; then exit 0; fi
    validate_state_files || fail 5 'Saved state has invalid ownership, permissions, or files.'
    saved_pid=$(read_field worker_pid) || saved_pid=''
    saved_start=$(read_field worker_start) || saved_start=''
    if valid_pid "$saved_pid" && valid_start "$saved_start" && [ "$(ps_start "$saved_pid")" = "$saved_start" ]; then
        fail 4 'The saved session is still running.'
    fi
    if [ ! -e "$STATE/original" ]; then
        # The initial original-value commit precedes every pmset write.
        # A crash during initial metadata creation therefore needs no power write.
        [ ! -e "$STATE/status" ] || fail 5 'Missing original power setting.'
        remove_state || fail 5 'Unable to remove incomplete saved state.'
        exit 0
    fi
    original=$(read_field original) || fail 5 'Unable to read original power setting.'
    case "$original" in 0|1) ;; *) fail 5 'Invalid original power setting.' ;; esac
    owns_state=1
    armed=1
    # The EXIT trap performs restoration and cleanup, including on signals.
    exit 0
fi

[ "$(ps_start "$parent_pid")" = "$parent_start" ] || fail 7 'The requesting application is no longer running.'
parent_uid=$(/bin/ps -p "$parent_pid" -o uid= 2>/dev/null | /usr/bin/tr -d ' ')
case "$parent_uid" in ''|*[!0-9]*) fail 7 'Unable to identify the requesting application.' ;; esac
lease_dir=${lease%/*}
[ -n "$lease_dir" ] || lease_dir=/
lease_valid() {
    [ "$(ps_start "$parent_pid")" = "$parent_start" ] || return 1
    [ -d "$lease_dir" ] && [ ! -L "$lease_dir" ] || return 1
    [ "$(/usr/bin/stat -f '%u %Lp' "$lease_dir" 2>/dev/null)" = "$parent_uid 700" ] || return 1
    is_regular "$lease" || return 1
    [ "$(/usr/bin/stat -f '%u' "$lease" 2>/dev/null)" = "$parent_uid" ] || return 1
    [ "$(/usr/bin/stat -f '%z' "$lease" 2>/dev/null)" -le 32 ] || return 1
    stamp=$(/bin/cat "$lease" 2>/dev/null) || return 1
    case "$stamp" in ''|*[!0-9]*) return 1 ;; esac
    [ "${#stamp}" -le 10 ] || return 1
    now=$(/bin/date +%s)
    /usr/bin/awk -v now="$now" -v stamp="$stamp" 'BEGIN { exit !(stamp >= now-15 && stamp <= now+3) }'
}
lease_valid || fail 7 'The application lease is missing, invalid, or expired.'
original=$(read_power) || fail 6 'Unable to read the current power setting.'
case "$original" in 0|1) ;; *) fail 6 'Invalid current power setting.' ;; esac
/bin/mkdir -m 755 "$STATE" 2>/dev/null || fail 4 'A saved session already exists. Recover it before enabling.'
owns_state=1
is_state_dir || fail 5 'Invalid state directory.'
write_field original "$original" &&
    write_field token "$token" &&
    write_field worker_pid "$$" &&
    write_field worker_start "$(ps_start "$$")" &&
    write_field status starting || fail 5 'Unable to save the original settings.'
# Recheck immediately before mutation, after committing the original-state files.
lease_valid || fail 7 'The application lease expired before enabling.'
armed=1
set_power_verified 1 || fail 6 'Unable to verify that system sleep was disabled.'
write_field status on || fail 5 'Unable to publish the session status.'
while lease_valid; do /bin/sleep 1; done
# Valid closure, expired lease, parent exit, malformed lease and explicit "stop"
# all use the same restoration path. No user-owned file is written by this shell.
exit 0
