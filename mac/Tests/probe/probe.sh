#!/bin/bash
cd "$(dirname "$0")/../../.."
mac/Tests/link/build_phone.sh /tmp/p >/dev/null 2>&1
swiftc mac/Tests/probe/mount.swift -o /tmp/p/mount
mkdir -p /tmp/share/x /tmp/mm "$HOME/Library/D/My Phone"; echo hi > /tmp/share/x/a
java -cp /tmp/p/storagephone.jar:/tmp/p/json.jar StoragePhoneKt serve 8999 /tmp/share &
python3 mac/Tests/probe/tee.py > /tmp/req.log &
sleep 3
t() { perl -e 'alarm shift; exec @ARGV' "$@"; echo "   -> exit $?"; }
try() { # name, mountpoint, command...
  echo "=== $1"; M="$2"; shift 2; : > /tmp/req.log; t 30 "$@"; sleep 2
  df -k "$M" | tail -1; ls "$M"; sleep 3; df -k "$M" | tail -1; stat -f "%Sp" "$M"
  t 10 osascript -e 'tell application "Finder" to get name of every disk' -e 'tell application "Finder" to get free space of disk "'"$(basename "$M")"'"'
  echo "requests:"; grep -a quota /tmp/req.log | cut -c1-700 | head -3; grep -ac . /tmp/req.log; cut -c1-150 /tmp/req.log | head -12
  rm -f /tmp/share/f.txt; echo hi > /tmp/f.txt
  t 15 osascript -e 'tell application "Finder" to duplicate (POSIX file "/tmp/f.txt" as alias) to (POSIX file "'"$M"'" as alias)'; ls -l /tmp/share
  [ -n "$FE" ] && t 15 osascript -e 'tell application "Finder" to eject disk "'"$(basename "$M")"'"'
  mount | grep -c 8998
  t 20 diskutil unmount "$M"; umount -f "$M" 2>/dev/null
}
U=http://127.0.0.1:8998/
echo "=== machine"; sw_vers
try "tool -S -v" /tmp/mm mount_webdav -S -v Vol $U /tmp/mm
try "tool plain" /tmp/mm mount_webdav $U /tmp/mm
try "tool in Library" "$HOME/Library/D/My Phone" mount_webdav -S -v "My Phone" $U "$HOME/Library/D/My Phone"
try "tool in Library again" "$HOME/Library/D/My Phone" mount_webdav -S -v "My Phone" $U "$HOME/Library/D/My Phone"
FE=1 try "tool, ejected by Finder" "$HOME/Library/D/My Phone" mount_webdav -S -v "My Phone" $U "$HOME/Library/D/My Phone"
try "netfs own folder" "$HOME/Library/D/My Phone" /tmp/p/mount $U "$HOME/Library/D/My Phone"
FE=1 try "netfs own folder again" "$HOME/Library/D/My Phone" /tmp/p/mount $U "$HOME/Library/D/My Phone"
try "netfs own folder third" "$HOME/Library/D/My Phone" /tmp/p/mount $U "$HOME/Library/D/My Phone"
try "netfs" /Volumes/127.0.0.1 /tmp/p/mount $U
try "netfs again" /Volumes/127.0.0.1 /tmp/p/mount $U
exit 0
# again
