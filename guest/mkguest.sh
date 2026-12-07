#!/bin/sh
# mkguest.sh BUSYBOX OUT.gz [EXTRA_ROOT]: build the colony spore-runtime initramfs from a
# static busybox. The guest /init is guest/init (reads colony.cmd).
# EXTRA_ROOT, if given, is copied over the root (e.g. a server and its libs).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
w=$(mktemp -d)
mkdir -p "$w/bin" "$w/proc" "$w/sys" "$w/dev" "$w/tmp"
cp "$1" "$w/bin/busybox"
for a in $("$1" --list); do [ "$a" = busybox ] || ln -sf busybox "$w/bin/$a"; done
cp "$here/init" "$w/init"; chmod 755 "$w/init"
if [ $# -ge 3 ]; then cp -a "$3"/. "$w"/; fi
(cd "$w" && find . | cpio -o -H newc 2>/dev/null | gzip -9) > "$2"
echo "{\"ok\":true,\"initrd\":\"$2\",\"workdir_left\":\"$w\"}"
