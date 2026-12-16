#!/usr/bin/env bash
# cloud-setup.sh -- restore a public Reprobuild bundle in a cloud coding-agent VM
# and record what it cost.
#
#   curl --proto '=https' -fsSL \
#     https://raw.githubusercontent.com/metacraft-labs/repro-cloud-bundles/main/cloud-setup.sh \
#     | bash -s -- <bundle> [restore args...]
#
# Steps, each timed:
#   1. nix     install single-user Nix when nix-store is missing (restore.sh needs
#              nix-store and nix-hash; no provider image ships them);
#   2. resolve the commit of this repository's `latest` branch (Workspace-Bundles
#              section 6.1: `latest` is read at a commit, never by branch name);
#   3. restore fetch restore.sh at that commit and run it.
# Metrics go to $CEBP_OUT (default ~/.cebp): setup.json (machine-readable) and
# setup.log (everything printed). The script never needs a secret: the bundle
# is public and carries no private sources (created with --no-sources).
set -euo pipefail

BUNDLE=${1:?usage: cloud-setup.sh <bundle> [restore args...]}
shift || true
REPO=${CEBP_BUNDLE_REPO:-metacraft-labs/repro-cloud-bundles}
OUT=${CEBP_OUT:-$HOME/.cebp}
# The bundle is valid only at these absolute paths (Store-Bundles.md section 3).
export REPRO_STORE_ROOT=/var/tmp/cebp/repro-store
# Run from the system's tools only. A re-run from a shell that sourced env.sh
# would otherwise hand restore.sh the bundle's own coreutils, and its cleanup of
# partially unpacked store paths can delete the libraries those tools load.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
unset __CEBP_HOOK_DONE LD_LIBRARY_PATH
mkdir -p /var/tmp/cebp
mkdir -p "$OUT"
exec > >(tee -a "$OUT/setup.log") 2>&1

now() { date +%s.%N; }
since() { awk -v a="$1" -v b="$(now)" 'BEGIN{printf "%.1f", b-a}'; }
gib_used() { df -B1 --output=used / | tail -1 | awk '{printf "%.2f", $1/1073741824}'; }
gib_avail() { df -B1 --output=avail / | tail -1 | awk '{printf "%.2f", $1/1073741824}'; }
mem_used_gib() { awk '/MemTotal/{t=$2}/MemAvailable/{a=$2}END{printf "%.2f",(t-a)/1048576}' /proc/meminfo; }

T0=$(now)
echo "cebp: bundle=$BUNDLE repo=$REPO host=$(hostname) user=$(id -un) uid=$(id -u)"
echo "cebp: nproc=$(nproc) mem_total_gib=$(awk '/MemTotal/{printf "%.1f",$2/1048576}' /proc/meminfo) disk_used_gib=$(gib_used) disk_avail_gib=$(gib_avail)"
DISK_BEFORE=$(gib_used)

# --- 1. Nix -----------------------------------------------------------------
export USER=${USER:-$(id -un)}
for p in "$HOME/.nix-profile/etc/profile.d/nix.sh" /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh; do
  # shellcheck disable=SC1090
  [ -e "$p" ] && ! command -v nix-store >/dev/null 2>&1 && . "$p" || true
done
T=$(now); NIX_PREINSTALLED=true
if ! command -v nix-store >/dev/null 2>&1; then
  NIX_PREINSTALLED=false
  # Single-user install. As root the installer only warns; build-users-group
  # must then be empty. No builds run in setup, so the sandbox is off too
  # (containers often lack user namespaces).
  mkdir -p "$HOME/.config/nix"
  printf 'build-users-group =\nsandbox = false\nexperimental-features = nix-command flakes\n' >> "$HOME/.config/nix/nix.conf"
  if [ "$(id -u)" != 0 ] && [ ! -d /nix ]; then
    sudo mkdir -m 0755 /nix && sudo chown "$(id -u):$(id -g)" /nix
  fi
  curl --proto '=https' -fsSL https://nixos.org/nix/install -o /tmp/cebp-nix-install.sh
  sh /tmp/cebp-nix-install.sh --no-daemon --no-channel-add --yes
  # shellcheck disable=SC1091
  . "$HOME/.nix-profile/etc/profile.d/nix.sh"
fi
NIX_S=$(since "$T")
echo "cebp: nix ready in ${NIX_S}s (preinstalled=$NIX_PREINSTALLED): $(nix-store --version)"

# --- 2. Resolve `latest` -----------------------------------------------------
T=$(now)
REF=$(git ls-remote "https://github.com/$REPO" refs/heads/latest | cut -f1)
[ -n "$REF" ] || { echo "cebp: no latest branch in $REPO" >&2; exit 1; }
RESOLVE_S=$(since "$T")
echo "cebp: latest=$REF"

# --- 3. Restore --------------------------------------------------------------
# `--activate` writes /etc/profile.d/zz-repro-bundle.sh and fails the restore when
# that is not writable (non-root users: Copilot's runner, Cursor, Antigravity).
# `repro exec` derives the environment itself, so drop it there and say so.
ACTIVATE=requested
ARGS=()
for a in "$@"; do
  if [ "$a" = --activate ] && ! { [ -w /etc/profile.d ] || [ "$(id -u)" = 0 ]; }; then
    ACTIVATE="dropped (/etc/profile.d not writable for $(id -un))"; echo "cebp: --activate $ACTIVATE"; continue
  fi
  ARGS+=("$a")
done
LATEST_JSON=$(curl --proto '=https' -fsS "https://raw.githubusercontent.com/$REPO/$REF/$BUNDLE/x86_64-linux/latest.json")
NIX_HALF=$(printf '%s' "$LATEST_JSON" | tr -d '\n ' | grep -o '"nix":{"id":"[0-9a-f]*"' | head -1 | grep -o '[0-9a-f]\{32\}' || true)
T=$(now)
# A re-run of the same bundle revision whose restore succeeded is a no-op:
# unpacking over a restored store is what failed on an overlayfs root.
if [ -n "$NIX_HALF" ] && grep -qs "\"nix_half\":\"$NIX_HALF\"" "$OUT/setup.json" \
   && grep -qs '"restore_ok":true' "$OUT/setup.json"; then
  echo "cebp: nix half $NIX_HALF already restored here; skipping restore.sh"
else
  curl --proto '=https' -fsS "https://raw.githubusercontent.com/$REPO/$REF/$BUNDLE/x86_64-linux/restore.sh" \
    | bash -s -- "github:$REPO@$REF/$BUNDLE" ${ARGS[@]+"${ARGS[@]}"}
fi
RESTORE_S=$(since "$T")
echo "cebp: restore done in ${RESTORE_S}s"

# restore.sh exits 0 whatever happens (a session without its bundle is still a
# session), so check the outcome here and say it loudly.
REPRO_PATH=$(printf '%s' "$LATEST_JSON" | grep -o '"repro": *"/nix/store/[^"]*"' | head -1 | sed 's/.*"\(\/nix\/store\/[^"]*\)"/\1/')
# A repo-set bundle carries one dev shell per member; take the primary's
# ("primary": "runquota:default" -> ...-repro-bundle-runquota-default-env.sh),
# and the first one only for a bundle that names no primary.
PRIMARY=$(printf '%s' "$LATEST_JSON" | grep -o '"primary": *"[^"]*"' | head -1 | sed 's/.*: *"\(.*\)"/\1/' | tr ':' '-')
DEVENVS=$(printf '%s' "$LATEST_JSON" | grep -o '"/nix/store/[a-z0-9]*-repro-bundle-[^"]*-env\.sh"' | tr -d '"' | sort -u)
DEVENV=$(printf '%s\n' "$DEVENVS" | grep -m1 -- "-repro-bundle-$PRIMARY-env\.sh\$" || true)
[ -n "$DEVENV" ] || DEVENV=$(printf '%s\n' "$DEVENVS" | head -1)
WS_DIR=$(printf '%s' "$LATEST_JSON" | grep -o '"workspace_dir": *"[^"]*"' | head -1 | sed 's/.*: *"\(.*\)"/\1/')
RESTORE_OK=true; WHY=""
[ -n "$REPRO_PATH" ] && [ -x "$REPRO_PATH/bin/repro" ] || { RESTORE_OK=false; WHY="$WHY repro($REPRO_PATH) missing;"; }
[ -n "$DEVENV" ] && [ -r "$DEVENV" ] || { RESTORE_OK=false; WHY="$WHY dev shell env($DEVENV) missing;"; }
[ -n "$WS_DIR" ] && [ -d "$WS_DIR" ] || { RESTORE_OK=false; WHY="$WHY workspace($WS_DIR) missing;"; }
# Only a bundle with a native half restores an action cache.
if printf '%s' "$LATEST_JSON" | grep -q '"native-store/[0-9a-f]'; then
  [ -d "$REPRO_STORE_ROOT/action-cache" ] || { RESTORE_OK=false; WHY="$WHY action cache missing;"; }
fi
if [ "$RESTORE_OK" = true ]; then echo "cebp: RESTORE OK"; else
  echo "cebp: RESTORE FAILED:$WHY see /var/log/repro-bundle.log"; tail -5 /var/log/repro-bundle.log 2>/dev/null || true; fi

# Make the environment reach every later shell, login or not: the agent's tool
# shells read ~/.bashrc; `--activate` additionally writes /etc/profile.d when root.
mkdir -p "$OUT/bin"
curl --proto '=https' -fsSL "https://raw.githubusercontent.com/$REPO/main/cebp" -o "$OUT/bin/cebp"
chmod +x "$OUT/bin/cebp"
REPRO_BIN=${REPRO_PATH:+$REPRO_PATH/bin}
cat > "$OUT/env.sh" <<ENV
export REPRO_STORE_ROOT=/var/tmp/cebp/repro-store
[ -e "\$HOME/.nix-profile/etc/profile.d/nix.sh" ] && . "\$HOME/.nix-profile/etc/profile.d/nix.sh"
# The bundle's primary dev shell (nim, just, compilers, NIM_LIBVTERM_ZLIB_*): the same
# environment the bundle's cache was warmed in.
[ -r "$DEVENV" ] && . "$DEVENV"
# The captured environment defines the flake's shellHook but does not run it; nix develop
# does, and some dev shells export their variables only there (GuiAssert's GUI_ASSERT_*).
if [ -n "\${shellHook:-}" ] && [ -z "\${__CEBP_HOOK_DONE:-}" ]; then __CEBP_HOOK_DONE=1; export __CEBP_HOOK_DONE; eval "\$shellHook" >/dev/null 2>&1 </dev/null || true; fi
export PATH="$OUT/bin:\$PATH${REPRO_BIN:+:$REPRO_BIN}"
ENV
for rc in "$HOME/.bashrc" "$HOME/.profile"; do
  grep -qs 'cebp/env.sh' "$rc" || echo ". \"$OUT/env.sh\" # cebp" >> "$rc"
done
[ -n "${GITHUB_PATH:-}" ] && { echo "$OUT/bin" >> "$GITHUB_PATH"; [ -n "$REPRO_BIN" ] && echo "$REPRO_BIN" >> "$GITHUB_PATH"; echo "REPRO_STORE_ROOT=/var/tmp/cebp/repro-store" >> "$GITHUB_ENV"; }
# shellcheck disable=SC1091
. "$OUT/env.sh"

REPRO=$(command -v repro || true)
REPRO_VERSION=$([ -n "$REPRO" ] && "$REPRO" --version 2>/dev/null | head -1 || echo none)
NIX_STORE_GIB=$(du -sb /nix/store 2>/dev/null | awk '{printf "%.2f",$1/1073741824}')
TOTAL_S=$(since "$T0")

cat > "$OUT/setup.json" <<JSON
{"bundle":"$BUNDLE","repo":"$REPO","latest":"$REF","nix_half":"$NIX_HALF","host":"$(hostname)",
 "nproc":$(nproc),"nix_preinstalled":$NIX_PREINSTALLED,
 "nix_s":$NIX_S,"resolve_s":$RESOLVE_S,"restore_s":$RESTORE_S,"total_s":$TOTAL_S,
 "disk_used_before_gib":$DISK_BEFORE,"disk_used_after_gib":$(gib_used),"disk_avail_after_gib":$(gib_avail),
 "nix_store_gib":${NIX_STORE_GIB:-0},"mem_used_gib":$(mem_used_gib),
 "restore_ok":$RESTORE_OK,"dev_env":"$DEVENV","activate":"$ACTIVATE","restore_problem":"${WHY# }",
 "repro":"$REPRO","repro_version":"$REPRO_VERSION",
 "finished":"$(date -u +%Y-%m-%dT%H:%M:%SZ)"}
JSON
echo "cebp: metrics in $OUT/setup.json"
cat "$OUT/setup.json"
# Fail the step only when asked to (CI); a provider's setup must not abort the session.
[ "$RESTORE_OK" = true ] || [ "${REPRO_BUNDLE_STRICT:-0}" != 1 ] || exit 1
