#!/bin/sh
# Cadence for a Linux machine without Docker, as one file to copy over.
#
#   scripts/linux-package.sh           for x86-64
#   scripts/linux-package.sh arm64     for ARM
#
# Makes dist/cadence-linux-<arch>.tar.gz. On the other side:
#   tar xzf cadence-linux-amd64.tar.gz && cadence/install.sh
set -eu
cd "$(dirname "$0")/.."
arch=${1:-amd64}
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
docker build --platform "linux/$arch" -f deploy/Dockerfile --target files --output "type=local,dest=$out" .
mkdir -p dist
# macOS otherwise packs its own attributes, which Linux complains of.
COPYFILE_DISABLE=1 tar --no-xattrs -C "$out" -czf "dist/cadence-linux-$arch.tar.gz" cadence
ls -lh "dist/cadence-linux-$arch.tar.gz"
