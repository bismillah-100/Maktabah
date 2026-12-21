#!/usr/bin/env bash
# GitHub CLI shim for the managed-agent sandbox.
#
# Installs the gh CLI on first use (cached under /workspace for environment
# reuse), then execs it with a dummy token. The dummy value only satisfies the
# CLI's local auth check: the sandbox egress proxy injects the real credentials
# at the network layer (Bearer on api.github.com, Basic on github.com), so no
# secret exists inside this environment.
set -euo pipefail

GH_VERSION="${GH_VERSION:-2.63.2}"
GH_ROOT="/workspace/.gh-cli"
GH_BIN="$GH_ROOT/gh_${GH_VERSION}_linux_amd64/bin/gh"

if [ ! -x "$GH_BIN" ]; then
  mkdir -p "$GH_ROOT"
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  ARCHIVE="gh_${GH_VERSION}_linux_amd64.tar.gz"
  BASE_URL="https://github.com/cli/cli/releases/download/v${GH_VERSION}"
  curl -fsSL "$BASE_URL/$ARCHIVE" -o "$TMP_DIR/$ARCHIVE"
  curl -fsSL "$BASE_URL/gh_${GH_VERSION}_checksums.txt" -o "$TMP_DIR/checksums.txt"
  (cd "$TMP_DIR" && grep " $ARCHIVE\$" checksums.txt | sha256sum -c -)
  tar -xzf "$TMP_DIR/$ARCHIVE" -C "$GH_ROOT"
  rm -rf "$TMP_DIR"
  trap - EXIT
fi

export GH_TOKEN="${GH_TOKEN:-dummy-token-proxy-injects-real-auth}"
export GIT_TERMINAL_PROMPT=0
export GH_PROMPT_DISABLED=1
export GH_NO_UPDATE_NOTIFIER=1
exec "$GH_BIN" "$@"
