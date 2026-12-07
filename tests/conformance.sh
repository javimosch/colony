#!/bin/sh
# Agent-first CLI spec conformance (https://cli-specs.intrane.fr).
# CONFORMANCE points at the cli-spec-conformance binary.
set -u
R=$(cd "$(dirname "$0")/.." && pwd)
K=${CONFORMANCE:-$HOME/ai/cli-spec-conformance/cli-spec-conformance}
[ -x "$K" ] || { echo "SKIP cli-spec-conformance not found (set CONFORMANCE)"; exit 0; }
SPECS=${SPECS:-output,guide,daemon}
out=$("$K" check "$R/build/colony" --specs "$SPECS" 2>/dev/null); code=$?
echo "$out" | python3 -c "import json,sys;d=json.load(sys.stdin);[print(('ok   ' if c['ok'] else 'FAIL ')+c['spec']+'/'+c['id']+' ('+c['level']+') '+c['detail']) for c in d['checks']];s=d['summary'];print('%d/%d passed'%(s['passed'],s['total']))"
[ $code -eq 0 ] && echo PASS || { echo "conformance failed"; exit 1; }
