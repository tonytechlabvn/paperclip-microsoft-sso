#!/usr/bin/env bash
# Paperclip with Microsoft sign-in.
#   build.sh --check   from an empty clone: apply the patches and run the related
#                      tests; builds no image. Needs git, node, pnpm and Docker.
#   build.sh           build the image. Needs only Docker. Run it on the machine
#                      that will use the image: some files depend on its CPU type.
set -euo pipefail
cd "$(dirname "$0")"

# To upgrade, change these three together (see README.md).
VERSION=2026.1214.0
COMMIT=39ab339c76103f7731d7c6a9e81910985f3516a5
DIGEST=sha256:c02c4afdcd7557abb4c710fad5c0a8dd0c2d03fe5780e6444ba08775b93c13fc
# Raise this when a patch or the Dockerfile changes, so the old image stays.
REVISION=1

OFFICIAL="ghcr.io/paperclipai/paperclip:$VERSION@$DIGEST"
IMAGE="${IMAGE:-paperclip-microsoft-sso:$VERSION-$REVISION}"

check() {
  local here="$PWD" failed=0 job p a b c d
  src="$(mktemp -d)"
  logs="$(mktemp -d)"
  trap 'rm -rf "$src" "$logs"' EXIT
  git clone --quiet --depth 1 --branch "v$VERSION" https://github.com/paperclipai/paperclip.git "$src" 2>/dev/null
  [ "$(git -C "$src" rev-parse HEAD)" = "$COMMIT" ] || { echo "Tag v$VERSION is not commit $COMMIT" >&2; exit 1; }
  for p in patches/*.patch; do
    git -C "$src" apply --check "$here/$p"
    git -C "$src" apply "$here/$p"
    echo "applied $p"
  done
  cd "$src"
  { pnpm install --frozen-lockfile && pnpm --filter "@paperclipai/plugin-sdk..." build; } > "$logs/prepare" 2>&1 || { tail -30 "$logs/prepare" >&2; exit 1; }
  (cd server && exec npx vitest run src/__tests__/better-auth src/__tests__/auth-oidc-config.test.ts src/__tests__/health.test.ts) > "$logs/server" 2>&1 & a=$!
  (cd ui && exec npx vitest run src/pages/Auth.test.tsx) > "$logs/ui" 2>&1 & b=$!
  (cd cli && exec npx vitest run src/__tests__/configure.test.ts) > "$logs/cli" 2>&1 & c=$!
  PAPERCLIP_SRC="$src" node --test "$here/add-user.test.mjs" > "$logs/add-user" 2>&1 & d=$!
  for job in "server $a" "ui $b" "cli $c" "add-user $d"; do
    set -- $job
    if wait "$2"; then
      echo "ok      $1: $(grep -E '^ +Tests |^ℹ pass|# pass' "$logs/$1" | xargs)"
    else
      failed=1
      echo "FAILED  $1"
      tail -40 "$logs/$1"
    fi
  done
  return $failed
}

build() {
  # Compiling is the heavy part. It runs under limits, so other services on
  # the same machine keep running.
  box="paperclip-compile-$$"
  trap 'docker rm -f "$box" >/dev/null 2>&1 || true; rm -f out.tar' EXIT
  docker create --name "$box" --memory 6g --memory-swap 6g --cpus 3 --user root -e PAPERCLIP_BUILD_COMMIT="$COMMIT" --entrypoint sh "$OFFICIAL" /compile.sh >/dev/null
  docker cp -q patches "$box:/patches"
  docker cp -q compile.sh "$box:/compile.sh"
  docker start -a "$box"
  docker cp -q "$box:/out.tar" out.tar
  docker rm "$box" >/dev/null
  docker build --build-arg PAPERCLIP_IMAGE="$OFFICIAL" -t "$IMAGE" .
  echo "Built $IMAGE"
}

case "${1:-}" in
  --check) check ;;
  '') build ;;
  *) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
