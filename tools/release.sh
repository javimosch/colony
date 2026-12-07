#!/bin/sh
# tools/release.sh X.Y.Z "title" — regenerate the guide, test, build static,
# tag and publish. Notes = the CHANGELOG section for vX.Y.Z.
set -eu
cd "$(dirname "$0")/.."
V=$1; TITLE=$2
grep -q "^## v$V " CHANGELOG.md || { echo "CHANGELOG has no v$V section" >&2; exit 1; }
python3 tools/gen-guide.py "$V" >&2
./build.sh >&2
tests/all.sh >&2
machin build colony.mfl -o build/colony-linux-amd64 --static >/dev/null 2>&1
[ "$(build/colony-linux-amd64 version)" = "$V" ] || { echo "static binary reports wrong version" >&2; exit 1; }
(cd build && sha256sum colony-linux-amd64 > SHA256SUMS.txt)
git add -A && git commit -qm "release: v$V ($TITLE)

Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>" || true
git push -q
git tag -a "v$V" -m "colony v$V" && git push -q origin "v$V"
awk -v v="## v$V " 'index($0,v)==1{p=1;next} /^## v/{p=0} p' CHANGELOG.md > build/notes.md
printf '\nNeeds [cell](https://github.com/javimosch/cell/releases) on PATH on every node. Linux x86-64.\n' >> build/notes.md
gh release create "v$V" build/colony-linux-amd64 build/SHA256SUMS.txt --title "v$V — $TITLE" --notes-file build/notes.md
