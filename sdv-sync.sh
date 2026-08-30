#!/usr/bin/env bash
# sdv-sync.sh — sync Stardew Valley saves between Android (adb) and PC.
# Compares newest save mtime on each side, transfers the winner, backs up both.
set -euo pipefail

PC_SAVES="${PC_SAVES:-$HOME/.config/StardewValley/Saves}"
ANDROID_ROOT="${ANDROID_ROOT:-storage/emulated/0}"
ANDROID_SAVES="$ANDROID_ROOT/Android/data/com.chucklefish.stardewvalley/files/Saves"
BACKUP_DIR="${BACKUP_DIR:-$HOME/.config/StardewValley/SyncBackups}"
KEEP_BACKUP_DAYS=30
MEM_LIMIT_PCT="${MEM_LIMIT_PCT:-90}"
TIME_LIMIT_SEC="${TIME_LIMIT_SEC:-600}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

log()  { printf "[sdv] %s\n" "$*"; }
info() { printf "${GREEN}[sdv]${NC} %s\n" "$*"; }
warn() { printf "${YELLOW}[sdv]${NC} %s\n" "$*"; }
die()  { printf "${RED}[sdv]${NC} %s\n" "$*" >&2; exit 1; }

usage() {
  cat <<EOF
sdv-sync — sync Stardew Valley saves Android <-> PC over adb

Usage: $0 [sync|pull|push|backup|help] [--farm NAME]

  sync     compare mtimes, pull newer from Android, push newer from PC
  pull     force-pull all Android saves to PC (backup PC first)
  push     force-push all PC saves to Android (backup Android first)
  backup   back up every save on both sides
  help     this help

Options:
  -f, --farm NAME   only act on save slots whose name matches NAME (regex)
                    e.g. --farm 'MyFarm' or --farm 'MyFarm_[0-9]+'

Config (env vars):
  PC_SAVES       PC save dir   (default ~/.config/StardewValley/Saves)
  ANDROID_ROOT   device base   (default storage/emulated/0)
  BACKUP_DIR     backup dir    (default ~/.config/StardewValley/SyncBackups)
  KEEP_BACKUP_DAYS              (default 30)
  MEM_LIMIT_PCT   kill adb transfer above this mem% (default 90)
  TIME_LIMIT_SEC  kill hung adb transfer after this (default 600)

Requirements: adb, device attached with USB debugging + authorized.
Android save folder: <base>/Android/data/com.chucklefish.stardewvalley/files/Saves
Note: Android files carry .bin extension; stripped on pull, added on push.
EOF
}

require_adb() {
  command -v adb >/dev/null 2>&1 || die "adb not found in PATH"
  adb devices | tail -n +2 | grep -q "device$" || \
    die "no device attached — enable USB debugging and authorize this PC"
}

mem_pct() {
  awk '/MemTotal/{t=$2} /MemAvailable/{a=$2} END{printf "%d", (t-a)*100/t}' /proc/meminfo
}

# run "$@" in background; kill if memory >= MEM_LIMIT_PCT or runtime >= TIME_LIMIT_SEC.
run_memwatch() {
  local pid start pct now
  "$@" &
  pid=$!
  start=$(date +%s)
  while kill -0 "$pid" 2>/dev/null; do
    pct=$(mem_pct)
    now=$(date +%s)
    if [ "$pct" -ge "$MEM_LIMIT_PCT" ]; then
      warn "memory ${pct}% >= ${MEM_LIMIT_PCT}% — killing: $*"
      kill -9 "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      return 1
    fi
    if [ $(( now - start )) -ge "$TIME_LIMIT_SEC" ]; then
      warn "timeout ${TIME_LIMIT_SEC}s — killing: $*"
      kill -9 "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      return 1
    fi
    sleep 1
  done
  wait "$pid"
}

pc_mtime() { stat -c %Y "$1" 2>/dev/null || echo -1; }
an_mtime() {
  adb shell stat -c %Y "$1" 2>/dev/null | tr -d '\r' | grep -E '^[0-9]+$' || echo -1
}

pc_slots() {
  find "$PC_SAVES" -maxdepth 1 -mindepth 1 -type d -name '*_[0-9]*' -printf '%f\n' 2>/dev/null | sort
}
an_slots() {
  adb shell ls "$ANDROID_SAVES" 2>/dev/null | tr -d '\r' | grep -E '.*_[0-9]+$' || true
}

# filter a slot list to those matching the --farm regex; passthrough if none set.
filter_slots() {
  if [ -n "$farm" ]; then
    grep -E "$farm" || true
  else
    cat
  fi
}

backup_pc_slot() {
  local slot=$1 stamp=$2 dst="$BACKUP_DIR/$stamp/pc/$slot"
  mkdir -p "$dst"
  cp -a "$PC_SAVES/$slot/." "$dst/"
  info "backed up PC   '$slot'"
}

backup_android_slot() {
  local slot=$1 stamp=$2 dst="$BACKUP_DIR/$stamp/android/$slot"
  mkdir -p "$dst"
  run_memwatch adb pull "$ANDROID_SAVES/$slot/." "$dst/" >/dev/null || \
    die "backup pull of '$slot' failed/killed — see $dst"
  info "backed up Android '$slot'"
}

an_uses_bin() {
  local slot=$1
  adb shell ls "$ANDROID_SAVES/$slot/$slot.bin" >/dev/null 2>&1
}

an_main() {
  local slot=$1
  if an_uses_bin "$slot"; then echo "$ANDROID_SAVES/$slot/$slot.bin"; else echo "$ANDROID_SAVES/$slot/$slot"; fi
}

pull_slot() {
  local slot=$1 tmp bin_mode
  tmp=$(mktemp -d)
  bin_mode=0; an_uses_bin "$slot" && bin_mode=1
  if [ "$bin_mode" -eq 1 ]; then
    info "pulling '$slot' Android -> PC [.bin]"
  else
    info "pulling '$slot' Android -> PC"
  fi
  if ! run_memwatch adb pull "$ANDROID_SAVES/$slot" "$tmp/"; then
    rm -rf "$tmp"
    die "pull of '$slot' failed/killed — PC save unchanged"
  fi
  if [ "$bin_mode" -eq 1 ]; then
    for f in "$tmp/$slot"/*.bin; do
      [ -f "$f" ] && mv "$f" "${f%.bin}"
    done
  fi
  rm -rf "$PC_SAVES/$slot"
  mv "$tmp/$slot" "$PC_SAVES/$slot"
  rm -rf "$tmp"
  info "pulled '$slot' to $PC_SAVES/$slot"
}

push_slot() {
  local slot=$1 tmp bin_mode f
  tmp=$(mktemp -d)
  bin_mode=0; an_uses_bin "$slot" && bin_mode=1
  if [ "$bin_mode" -eq 1 ]; then
    info "pushing '$slot' PC -> Android [.bin]"
  else
    info "pushing '$slot' PC -> Android"
  fi
  cp -a "$PC_SAVES/$slot" "$tmp/$slot"
  if [ "$bin_mode" -eq 1 ]; then
    for f in "$tmp/$slot"/*; do
      [ -f "$f" ] && mv "$f" "$f.bin"
    done
  fi
  adb shell mkdir -p "$ANDROID_SAVES/$slot"
  for f in "$tmp/$slot"/*; do
    [ -f "$f" ] || continue
    if ! run_memwatch adb push "$f" "$ANDROID_SAVES/$slot/"; then
      rm -rf "$tmp"
      die "push of '$f' failed/killed — Android slot may be half-updated; backups in $BACKUP_DIR"
    fi
  done
  adb shell "chmod 666 $ANDROID_SAVES/$slot/"\*
  rm -rf "$tmp"
  info "pushed '$slot' to $ANDROID_SAVES/$slot"
}

prune_backups() {
  [ -d "$BACKUP_DIR" ] || return 0
  find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -mtime "+$KEEP_BACKUP_DAYS" -exec rm -rf {} + 2>/dev/null || true
}

sync() {
  require_adb
  mkdir -p "$PC_SAVES"
  local stamp touched=0 slot pm am
  stamp=$(date +%Y%m%d-%H%M%S)
  mapfile -t slots < <({ pc_slots; an_slots; } | sort -u | filter_slots)
  if [ "${#slots[@]}" -eq 0 ]; then
    [ -n "$farm" ] && die "no save slots matching '$farm' on either side" \
                 || die "no save slots found on either side"
  fi

  for slot in "${slots[@]}"; do
    pm=$(pc_mtime "$PC_SAVES/$slot/$slot")
    am=$(an_mtime "$(an_main "$slot")")

    if   [ "$pm" -lt 0 ] && [ "$am" -gt 0 ]; then
      info "$slot: only on Android — pulling"
      pull_slot "$slot"; touched=1
    elif [ "$am" -lt 0 ] && [ "$pm" -gt 0 ]; then
      info "$slot: only on PC — pushing"
      push_slot "$slot"; touched=1
    elif [ "$pm" -lt 0 ] && [ "$am" -lt 0 ]; then
      warn "$slot: no main save file found on either side — skipped"
    elif [ "$am" -gt "$pm" ]; then
      info "$slot: Android ($am) newer than PC ($pm) — pulling"
      backup_pc_slot "$slot" "$stamp"
      pull_slot "$slot"; touched=1
    elif [ "$pm" -gt "$am" ]; then
      info "$slot: PC ($pm) newer than Android ($am) — pushing"
      backup_android_slot "$slot" "$stamp"
      push_slot "$slot"; touched=1
    else
      info "$slot: identical, nothing to do"
    fi
  done

  prune_backups
  [ "$touched" -eq 1 ] && info "done — backups in $BACKUP_DIR/$stamp" || info "done — nothing changed"
}

pull_all() {
  require_adb; mkdir -p "$PC_SAVES"
  local stamp=$(date +%Y%m%d-%H%M%S) slot
  mapfile -t slots < <(an_slots | filter_slots)
  for slot in "${slots[@]}"; do
    backup_pc_slot "$slot" "$stamp" || true
    pull_slot "$slot"
  done
  info "done — backups in $BACKUP_DIR/$stamp"
}

push_all() {
  require_adb
  local stamp=$(date +%Y%m%d-%H%M%S) slot
  mapfile -t slots < <(pc_slots | filter_slots)
  for slot in "${slots[@]}"; do
    backup_android_slot "$slot" "$stamp" || true
    push_slot "$slot"
  done
  info "done — backups in $BACKUP_DIR/$stamp"
}

backup_all() {
  require_adb
  local stamp=$(date +%Y%m%d-%H%M%S) slot
  mapfile -t slots < <(pc_slots | filter_slots)
  for slot in "${slots[@]}"; do
    backup_pc_slot "$slot" "$stamp"
  done
  mapfile -t slots < <(an_slots | filter_slots)
  for slot in "${slots[@]}"; do
    backup_android_slot "$slot" "$stamp"
  done
  info "done — backups in $BACKUP_DIR/$stamp"
}

cmd="${1:-sync}"
shift 2>/dev/null || true
case "$cmd" in
  help|-h|--help) usage; exit 0 ;;
esac
farm=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -f|--farm) [ $# -ge 2 ] || die "'$1' requires a farm name"; farm="$2"; shift 2 ;;
    --farm=*)  farm="${1#*=}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option '$1' — see usage" ;;
  esac
done

case "$cmd" in
  sync)         sync ;;
  pull)         pull_all ;;
  push)         push_all ;;
  backup)       backup_all ;;
  help)         usage ;;
  *) die "unknown command '$cmd' — use: sync | pull | push | backup | help" ;;
esac
