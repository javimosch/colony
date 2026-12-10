#!/bin/sh
# Build build/colony. MACHIN_SRC points at a machin checkout (for frameworks).
set -eu
cd "$(dirname "$0")"
F=${MACHIN_SRC:-$HOME/ai/machin}/framework
mkdir -p build
machin encode "$F/machweb.src" "$F/json.src" "$F/ws.src" src/guide_gen.src src/core.src src/yaml.src src/convert.src src/oci.src src/server.src src/quorum.src src/synclog.src src/member.src src/kube.src src/kpatch.src src/kexec.src src/kpf.src src/proxy.src src/daemon.src src/selfops.src src/main.src > colony.mfl
machin build colony.mfl -o build/colony
echo "built build/colony"
