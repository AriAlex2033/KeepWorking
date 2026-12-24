#!/bin/bash
# Only inspect a bundle. No registration, launch, authorization or hardware I/O.
set -euo pipefail
app="${1:?Path to the signed app}"
bin="$app/Contents/MacOS"
plist="$app/Contents/Library/LaunchDaemons/local.ari.LidStay.Control.plist"
test -x "$bin/KWControl"
test -x "$bin/LidStay"
test -f "$plist"
test ! -e "$app/Contents/Resources/session.sh"
test ! -e "$bin/KWCooling"
test ! -e "$bin/KWPower"
test "$(find "$app/Contents/Library/LaunchDaemons" -type f | wc -l)" -eq 1
test "$(/usr/bin/plutil -extract Label raw "$plist")" = "local.ari.LidStay.Control"
test "$(/usr/bin/plutil -extract BundleProgram raw "$plist")" = "Contents/MacOS/KWControl"
test "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = "local.ari.LidStay"
/usr/bin/codesign --verify --strict --deep "$app"
team=$(/usr/bin/codesign -dv "$app" 2>&1 | /usr/bin/awk -F= '/^TeamIdentifier=/{print $2}')
[[ "$team" =~ ^[A-Z0-9]{10}$ ]]
for file in "$app" "$bin/KWControl"; do
    id=local.ari.LidStay
    if [[ "$file" != "$app" ]]; then id="$id.Control"; fi
    /usr/bin/codesign --verify --strict -R="anchor apple generic and identifier \"$id\" and certificate leaf[subject.OU] = \"$team\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" "$file"
    /usr/bin/codesign -dv "$file" 2>&1 | /usr/bin/grep -E 'flags=.*\(runtime\)' >/dev/null
done
/usr/bin/python3 - "$bin/LidStay" "$bin/KWControl" <<'PY'
import sys, plistlib, pathlib
app = pathlib.Path(sys.argv[1]).parents[2]
with (app/'Contents/Library/LaunchDaemons/local.ari.LidStay.Control.plist').open('rb') as f:
    d=plistlib.load(f)
assert d['MachServices'] == {'local.ari.LidStay.Control': True}
assert d['AssociatedBundleIdentifiers'] == ['local.ari.LidStay']
assert not set(d).intersection({'Program','ProgramArguments','EnvironmentVariables','Sockets'})
for file in sys.argv[1:]:
    data=pathlib.Path(file).read_bytes()
    for forbidden in (b'with administrator privileges',b'/usr/bin/osascript',b'/usr/bin/sudo',b'AuthorizationExecuteWithPrivileges'):
        assert forbidden not in data, file
for f in (app/'Contents/Resources/Shared.tsv').read_text().splitlines():
    values=f.split('|')
    assert len(values)==8 and all(x.strip() for x in values)
print("PASS matched Developer ID signatures and hardened runtime, one control service, no legacy password route, localized permission UI")
PY
