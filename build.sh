#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
machin encode src/colony.src > colony.mfl
machin build colony.mfl -o build/colony
echo "built build/colony"
