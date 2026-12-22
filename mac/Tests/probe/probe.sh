#!/bin/bash
cd "$(dirname "$0")/../../.."
mac/Tests/link/build_phone.sh /tmp/p >/dev/null 2>&1
swiftc mac/Tests/probe/mount.swift -o /tmp/p/mount
mkdir -p /tmp/share/x /tmp/mm "$HOME/Library/D/My Phone"; echo hi > /tmp/share/x/a
java -cp /tmp/p/storagephone.jar:/tmp/p/json.jar StoragePhoneKt serve 8999 /tmp/share &
python3 mac/Tests/probe/tee.py > /tmp/req.log &
sleep 3
t() { perl -e 'alarm shift; exec @ARGV' "$@"; echo "   -> exit $?"; }
sudo log config --mode "level:debug" 2>/dev/null
try() { # name, command...
  echo "=== $1"; shift; M="$HOME/Library/D/My Phone"; mkdir -p "$M"; : > /tmp/req.log
  S=$(python3 -c 'import time; print(time.time())')
  t 45 "$@" & P=$!
  for i in $(seq 1 90); do mount | grep -q 8998 && break; sleep .5; done
  python3 -c "import time; print('   mounted after', time.time()-$S)"
  [ $i -gt 6 ] || sleep 3
  kill -0 $P 2>/dev/null && { echo "   still running"; pgrep -lf webdav; for x in $(pgrep -f webdavfs_agent); do sample $x 1 2>/dev/null | sed -n '/Call graph/,/Total number/p' | head -60; done; }
  wait $P; python3 -c "import time; print('   returned after', time.time()-$S)"
  df -k "$M" | tail -1
  cut -c1-230 /tmp/req.log | grep -a '^[0-9]' | head -24
  t 60 osascript -e 'tell application "Finder" to duplicate (POSIX file "/tmp/big" as alias) to (POSIX file "'"$M"'" as alias) with replacing'; ls -l /tmp/share/big
  df -k "$M" | tail -1
  t 20 diskutil unmount "$M"; umount -f "$M" 2>/dev/null
  security list-keychains; sudo rm -f /tmp/share/big
}
mkfile 400m /tmp/big
U=http://127.0.0.1:8998/
echo "== machine"; sw_vers
M="$HOME/Library/D/My Phone"
try "S v" mount_webdav -S -v "My Phone" $U "$M"
try "v" mount_webdav -v "My Phone" $U "$M"
try "v again" mount_webdav -v "My Phone" $U "$M"
try "o soft" mount_webdav -o nodev,nosuid -v "My Phone" $U "$M"
try "user in address" mount_webdav -v "My Phone" http://a:b@127.0.0.1:8998/ "$M"
exit 0
