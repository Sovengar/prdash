#!/usr/bin/env bash
# Acceptance smoke test for the built artifact.
#
# This is the acceptance stage of the pipeline: it runs the REAL binary (not the
# sources) against a throwaway XDG tree and asserts the CLI contract twice -- once
# as a happy path, once as a negative path. Seconds, not minutes, on purpose: a
# TUI has no browser journey to walk, and the inbox pipeline is checked without
# a network or a forge credential.
#
# Usage: scripts/smoke.sh [path-to-binary]   (default: bin/prdash)
set -euo pipefail

BIN="${1:-bin/prdash}"
case "$BIN" in
  /*) ;;
  *) BIN="$PWD/$BIN" ;;
esac
[ -x "$BIN" ] || { echo "smoke: not an executable: $BIN" >&2; exit 1; }

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT

# Hermetic: no real config, cache, state or clone can leak in.
export HOME="$ROOT/home"
export XDG_CONFIG_HOME="$ROOT/config" XDG_CACHE_HOME="$ROOT/cache"
export XDG_DATA_HOME="$ROOT/data" XDG_STATE_HOME="$ROOT/state"
mkdir -p "$HOME" "$XDG_CONFIG_HOME/prdash" "$ROOT/repos"

fail() { echo "smoke: FAIL: $*" >&2; exit 1; }
ok()   { echo "smoke: ok: $*"; }

# The forge CLIs are stubs that fail: every adapter takes its degradation path, so
# the smoke needs no credentials and no network, and it still measures the real
# collection pipeline plus the warning contract of a missing tool.
cat > "$ROOT/fake-forge" <<'STUB'
#!/bin/sh
exit 1
STUB
chmod +x "$ROOT/fake-forge"

cat > "$XDG_CONFIG_HOME/prdash/config.toml" <<TOML
roots = ["$ROOT/repos"]

[forge.github]
enabled = true
host = "github.com"

[forge.gitlab]
enabled = true
host = "gitlab.smoke.invalid"

[forge.bitbucket]
enabled = false

[tools]
gh = "$ROOT/fake-forge"
glab = "$ROOT/fake-forge"
TOML

# --- happy path -------------------------------------------------------------
# stderr is captured, not shown: an unreachable forge warns on every stream and the
# happy path only has to prove that the pipeline still exits 0.
out="$("$BIN" --print 2>"$ROOT/print.err")" || { cat "$ROOT/print.err" >&2; fail "--print exited non-zero"; }
for section in "Created by me" "Review / assigned" "Mentions"; do
  case "$out" in
    *"$section"*) ;;
    *) fail "the printed inbox is missing the section \"$section\": $out" ;;
  esac
done
ok "printed the three inbox sections"

# A forge that cannot answer is a warning on stderr, never a failed pipeline: the
# degradation rule of the project, asserted instead of assumed.
err="$(cat "$ROOT/print.err")"
case "$err" in
  *prdash:*) ;;
  *) fail "an unreachable forge did not warn on stderr (stderr: $err)" ;;
esac
ok "an unreachable forge warns and does not abort"

# --- negative path ----------------------------------------------------------
# An error must be a non-zero exit, never a silent success.
if "$BIN" --does-not-exist >/dev/null 2>&1; then fail "an unknown flag exited 0"; fi
ok "an unknown flag exits non-zero"

if "$BIN" worktrees does-not-exist >/dev/null 2>&1; then fail "an unknown worktrees subcommand exited 0"; fi
ok "an unknown worktrees subcommand exits non-zero"

if "$BIN" worktrees remove /nonexistent/prdash-smoke >/dev/null 2>&1; then
  fail "removing a path that is not a prdash worktree exited 0"
fi
ok "refusing a foreign path exits non-zero"

# The TUI without a terminal is a failure with a message, not a hang.
if command -v timeout >/dev/null; then
  if timeout 20 "$BIN" </dev/null >/dev/null 2>&1; then
    fail "the TUI started with no terminal and exited 0"
  fi
  ok "the TUI without a terminal fails instead of hanging"
fi

echo "smoke: PASS ($BIN)"
