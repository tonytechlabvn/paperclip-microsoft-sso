#!/bin/sh
# Runs inside the official image (started by build.sh): applies /patches to the
# source in /app, rebuilds what they touch, and leaves the result in /out.tar.
set -eu
cd /app
export NODE_OPTIONS=--max-old-space-size=4096 PAPERCLIP_TSC_EMIT_ONLY=1
built="packages/shared/dist server/dist server/dist-runtime"
# Chunk names carry a hash of their content, so only the other names must match.
names() { find $built -type f ! -name 'chunk-*' | sort; }
names > /tmp/before
for p in /patches/*.patch; do git apply --verbose "$p"; done
rm -rf server/dist-runtime
pnpm --filter @paperclipai/shared build
pnpm --filter @paperclipai/ui build
pnpm --filter @paperclipai/server build
pnpm --filter @paperclipai/server build:runtime
names > /tmp/after
comm -23 /tmp/before /tmp/after > /tmp/missing
if [ -s /tmp/missing ]; then
  echo "Files the official image has and this build lacks:" >&2
  cat /tmp/missing >&2
  exit 1
fi
grep -rq trustedTenantId server/dist-runtime
tar -cf /out.tar --owner=node --group=node $built ui/dist
