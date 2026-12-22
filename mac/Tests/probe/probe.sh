#!/bin/bash
cd "$(dirname "$0")/../../.."
mac/Tests/link/build_phone.sh /tmp/p >/dev/null 2>&1
swiftc mac/Tests/probe/mount.swift -o /tmp/p/mount
mkdir -p "/tmp/share/x"
java -cp /tmp/p/storagephone.jar:/tmp/p/json.jar StoragePhoneKt serve 8999 /tmp/share &
sleep 3
t() { perl -e 'alarm shift; exec @ARGV' "$@"; echo "   -> exit $?"; }
look() { mount | grep 8999; echo "Finder disks:"; t 10 osascript -e 'tell application "Finder" to get name of every disk'; }
echo "=== control: disk image"; hdiutil create -size 5m -fs HFS+ -volname Ctl /tmp/ctl.dmg >/dev/null; hdiutil attach /tmp/ctl.dmg >/dev/null; sleep 2; look; t 10 osascript -e 'tell application "Finder" to eject disk "Ctl"'
for o in ngs ng n -; do
  echo "=== options $o"; t 30 /tmp/p/mount http://127.0.0.1:8999/ $o; sleep 3; look
  M=$(mount | grep 8999 | sed -E 's/.* on (.*) \(.*/\1/')
  echo "umount:"; t 15 umount "$M"; mount | grep 8999
  [ -n "$(mount | grep 8999)" ] && { umount -f "$M"; }
  t 30 /tmp/p/mount http://127.0.0.1:8999/ $o; sleep 3
  echo "diskutil:"; t 15 diskutil unmount "$M"; mount | grep 8999
  umount -f "$M" 2>/dev/null; sleep 1
done
echo "=== open location by Finder"; t 30 osascript -e 'tell application "Finder" to open location "http://127.0.0.1:8999/"'; sleep 5; look
M=$(mount | grep 8999 | sed -E 's/.* on (.*) \(.*/\1/'); echo "diskutil:"; t 15 diskutil unmount "$M"; umount -f "$M"
echo "=== mount_webdav"; mkdir -p /tmp/mm; t 20 mount_webdav -S -v Vol http://127.0.0.1:8999/ /tmp/mm; sleep 2; look; t 15 diskutil unmount /tmp/mm; mount | grep 8999
