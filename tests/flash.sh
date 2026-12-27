#!/usr/bin/env bash
# tests/flash.sh -- checks flash(), prepare_disk(), verify() and finalize() with
# stubbed system commands: no disk, no network, no root.
#
# What reading the code does not prove, and this does:
#   - the unattended guard stops the one-pass write BEFORE the disk is touched
#     when the server sent no Content-Length, and STREAM=yes lets it through;
#   - the image is downloaded (and checked) BEFORE prepare_disk() erases;
#   - prepare_disk() wipes signatures and zeroes the first and last 16 MiB;
#   - verify() reports a match, a mismatch (stops) and a missing reference;
#   - finalize() in unattended mode reformats only with FORMAT=yes and reboots
#     without opening any box.
#
# Usage: bash tests/flash.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
SRC=haos-installer.sh
fail=0

ko(){ fail=$((fail + 1)); printf '  FAIL  %s\n' "$*"; }

for fn in flash prepare_disk verify finalize; do
  chunk=$(awk -v n="$fn" '$0 ~ "^" n "\\(\\)\\{" {f=1} f{print} f&&/^}$/{exit}' "$SRC")
  [ -n "$chunk" ] || { printf '%s not found in %s\n' "$fn" "$SRC"; exit 1; }
  eval "$chunk"
  declare -F "$fn" >/dev/null || { printf '%s did not load\n' "$fn"; exit 1; }
done

LOG=/dev/null
UI_LANG=en
tmp=$(mktemp -d)
trap 'rm -rf "$tmp" /tmp/haos-img.sha256 /tmp/haos-img.size' EXIT
CALLS="$tmp/calls"
DIE_FILE="$tmp/die"
WHIPTAIL_FILE="$tmp/whiptail"

logx(){ :; }
die(){ printf '%s' "$1" > "$DIE_FILE"; exit 42; }
whiptail(){ printf 'x\n' >> "$WHIPTAIL_FILE"; return 0; }
wt_yesno(){ printf 'x\n' >> "$WHIPTAIL_FILE"; return "${YESNO_RC:-0}"; }
wt_msg(){ printf 'x\n' >> "$WHIPTAIL_FILE"; return 0; }
sleep(){ :; }
clear(){ :; }
sync(){ :; }
wait(){ :; }
numfmt(){ printf '%s' "${*: -1}"; }
rate_mib(){ printf '0.0'; }

# Minimal strings the extracted functions printf into the log or screen.
S_TITLE=t; S_WARN=w; S_FAIL='fail %s: %s (log %s)'
S_PREP='preparing %s'; S_WRITE_HEAD='writing %s'; S_WRITING='writing %s'
S_UNAT_NOSTAGE='nostage %s'; S_STAGE_INFO='staging %s'
S_UNAT_OFF_REBOOT='reboot %s'; S_UNAT_OFF_HALT='halt %s'
S_DONE='done %s'; S_DONE_LOG='log kept'
S_FMT_FAIL='fmt fail'; S_FMT_BROKEN='fmt broken'
S_DL_NOSIZE='nosize'; S_STAGE_STREAM='stream'; S_STOP='stop'; S_CANCELLED='cancelled'
S_VFY_ASK='verify %s %s'; S_VFY_SKIP='skip'; S_VFY_OK='ok %s'
S_VFY_KO='ko %s %s'; S_VFY_ABORT='abort mismatch'
S_VFY_RUN='verifying'

reset_state(){
  : > "$CALLS"; : > "$DIE_FILE"; : > "$WHIPTAIL_FILE"
  IMG_FILE=""; IMG_URL="https://example.invalid/img.xz"; IMG_MNT=""; IMG_DISK=""
  TARGET=/dev/sdz; live_dev=sdb
  UNATTENDED=""; CFG_STREAM=""; CFG_FORMAT=""; CFG_POWEROFF=""
  VERIFY_STATE=""; VERIFY_SHA=""; BOOT_ORDER_STATE=""
  STAGE_DIR=""; STAGE_MNT=""; HAOS_VERSION=18.4; BUILD_STAMP=""
  DD_RC=0
}

# ---- 1. prepare_disk(): wipe signatures, zero first and last 16 MiB ---------
reset_state
WIPE_SEEN=""; DD_COUNT=0; DD_ARGS=""
wipefs(){ WIPE_SEEN="$*"; return 0; }
dd(){ DD_COUNT=$((DD_COUNT + 1)); DD_ARGS="$DD_ARGS|$*"; return 0; }
blockdev(){ printf '%s\n' $((1000 * 1048576)); }
prepare_disk || ko 'prepare_disk returned non-zero'
case "$WIPE_SEEN" in *"-af /dev/sdz"*) ;; *) ko "wipefs not called with -af \$TARGET: '$WIPE_SEEN'" ;; esac
[ "$DD_COUNT" -eq 2 ] || ko "expected 2 dd calls (first and last 16 MiB), got $DD_COUNT"
case "$DD_ARGS" in *"seek=984 count=16"*) ;; *) ko "the end of the disk was not zeroed: '$DD_ARGS'" ;; esac

# ---- 2. verify(): match, mismatch, missing reference ------------------------
reset_state
EXPECT=$(printf 'a%.0s' $(seq 1 64))
printf '%s\n' "$EXPECT" > /tmp/haos-img.sha256
printf '1048576\n' > /tmp/haos-img.size
head(){ printf 'image-bytes'; }
pv(){ cat; }
sync(){ :; }
try_write_log(){ :; }
TARGET=/dev/sdz; UNATTENDED=yes
sha256sum(){ printf '%s  -\n' "$EXPECT"; }
verify 2>/dev/null || ko 'verify stopped on a matching checksum'
[ "$VERIFY_STATE" = "read back from the disk and matched the image" ] \
  || ko "verify did not record the match: '$VERIFY_STATE'"
[ "$VERIFY_SHA" = "$EXPECT" ] || ko "verify did not record the checksum: '$VERIFY_SHA'"
[ ! -s "$DIE_FILE" ] || ko 'verify stopped on a matching checksum'

reset_state
printf '%s\n' "$EXPECT" > /tmp/haos-img.sha256
printf '1048576\n' > /tmp/haos-img.size
TARGET=/dev/sdz; UNATTENDED=yes
sha256sum(){ printf '%s  -\n' "$(printf 'b%.0s' $(seq 1 64))"; }
( verify 2>/dev/null ); rc=$?
[ "$rc" -eq 42 ] || ko "verify did not stop on a mismatch (rc=$rc)"
case "$(cat "$DIE_FILE" 2>/dev/null)" in *mismatch*) ;; *) ko "mismatch stopped without the abort message: '$(cat "$DIE_FILE" 2>/dev/null)'" ;; esac
[ -z "$VERIFY_STATE" ] || ko "a mismatch must not record a passing state: '$VERIFY_STATE'"

reset_state
rm -f /tmp/haos-img.sha256 /tmp/haos-img.size
TARGET=/dev/sdz; UNATTENDED=yes
verify 2>/dev/null || ko 'verify stopped when the reference was missing'
case "$VERIFY_STATE" in *skipped*) ;; *) ko "missing reference not reported as skipped: '$VERIFY_STATE'" ;; esac
rm -f /tmp/haos-img.sha256 /tmp/haos-img.size

# ---- helpers for flash() ----------------------------------------------------
stub_write_pipeline(){       # dd returns DD_RC; records what it was given
  curl(){ case "$*" in *-I*) printf 'content-length: %s\r\n' "${DL:-0}" ;; esac; return 0; }
  pv(){ cat; }
  xz(){
    case "$1" in
      --robot) printf 'totals\t1\t2\t3\t1048576\t0\n' ;;
      -dc) shift; if [ "$#" -gt 0 ]; then cat "$1"; else cat; fi ;;
      *) cat ;;
    esac
  }
  tee(){ cat >/dev/null; }
  sha256sum(){ printf '%s  -\n' deadbeef; }
  wc(){ cat >/dev/null; printf '0\n'; }
  dd(){ printf 'write\n' >> "$CALLS"; return "$DD_RC"; }
}
stub_stage(){
  find_stage_dir(){ STAGE_DIR="$tmp/stage"; STAGE_MNT=""; return 0; }
}

# ---- 3. no Content-Length, unattended, no STREAM: refuse before erasing -----
reset_state
# The guard must fire before prepare_disk. die() exits, so nothing after it
# runs in the real script either.
: > "$DIE_FILE"
stub_stage
stub_write_pipeline
UNATTENDED=yes; CFG_STREAM=""; IMG_FILE=""; TARGET=/dev/sdz
( IMG_URL=x flash 2>/dev/null ); rc=$?
[ "$rc" -eq 42 ] || ko "unattended no-size run did not stop (rc=$rc)"
case "$(cat "$DIE_FILE")" in *nostage*) ;; *) ko "no-size refusal lacks the guard message: '$(cat "$DIE_FILE")'" ;; esac
grep -q '^prepare$' "$CALLS" && ko 'the disk was erased before the no-size guard stopped the run'
grep -q '^write$' "$CALLS" && ko 'the disk was written without STREAM=yes'

# ---- 4. the same run with STREAM=yes reaches the one-pass write -------------
reset_state
stub_stage
stub_write_pipeline
prepare_disk(){ printf 'prepare\n' >> "$CALLS"; return 0; }
UNATTENDED=yes; CFG_STREAM=yes; IMG_FILE=""; TARGET=/dev/sdz; DD_RC=1
( IMG_URL=x flash 2>/dev/null ); rc=$?
[ "$rc" -eq 42 ] || ko "streaming write failure did not stop (rc=$rc)"
grep -q '^prepare$' "$CALLS" || ko 'STREAM=yes did not reach prepare_disk (the disk would never be written)'
case "$(cat "$DIE_FILE")" in *fail*) ;; *) ko "write failure did not use the write error: '$(cat "$DIE_FILE")'" ;; esac

# ---- 5. download happens BEFORE the erase, and the write runs after ---------
reset_state
DL=$((9999 * 1048576 * 1024))          # huge -> staging branch regardless of RAM
curl(){ case "$*" in *-fsSLI*|*-I*) printf 'content-length: %s\r\n' "$DL" ;; esac; return 0; }
pv(){ cat; }
xz(){
  case "$1" in
    --robot) printf 'totals\t1\t2\t3\t1048576\t0\n' ;;
    -dc) shift; if [ "$#" -gt 0 ]; then cat "$1"; else cat; fi ;;
    *) cat ;;
  esac
}
tee(){ cat >/dev/null; }
sha256sum(){ printf '%s  -\n' deadbeef; }
wc(){ cat >/dev/null; printf '0\n'; }
dd(){ printf 'write\n' >> "$CALLS"; return 0; }
find_stage_dir(){ STAGE_DIR="$tmp/stage"; STAGE_MNT=""; return 0; }
download_image(){ printf 'download\n' >> "$CALLS"; : > "$1"; return 0; }
prepare_disk(){ printf 'prepare\n' >> "$CALLS"; return 0; }
mkdir -p "$tmp/stage"
UNATTENDED=yes; IMG_FILE=""; TARGET=/dev/sdz
flash >/dev/null 2>&1 || ko 'flash failed on the staged path'
order=$(tr '\n' ' ' < "$CALLS")
[ "$order" = "download prepare write " ] \
  || ko "wrong order, the disk must be erased after the download and before the write: '$order'"

# ---- 6. finalize(): unattended reformats only with FORMAT=yes ---------------
reset_state
push_wifi_config(){ return 3; }       # wired: nothing to do
command(){ return 1; }                # no efibootmgr block in the test
can_reformat_medium(){ return 0; }
reformat_stick(){ printf 'reformat %s\n' "$1" >> "$CALLS"; return 0; }
try_write_log(){ printf 'log\n' >> "$CALLS"; return 0; }
# reboot never returns on the real machine; exit here so finalize stops there.
reboot(){ printf 'reboot\n' >> "$CALLS"; exit 0; }
UNATTENDED=yes; CFG_FORMAT=yes; CFG_POWEROFF=""; live_dev=sdb; TARGET=/dev/sda
( finalize >/dev/null ) || ko 'finalize failed with FORMAT=yes'
grep -q '^reformat sdb$' "$CALLS" || ko 'FORMAT=yes did not reformat the installer stick'
grep -q '^reboot$' "$CALLS" || ko 'unattended finalize did not reboot'
[ ! -s "$WHIPTAIL_FILE" ] || ko 'unattended finalize opened a box: the run could hang'

reset_state
push_wifi_config(){ return 3; }
command(){ return 1; }
can_reformat_medium(){ return 0; }
reformat_stick(){ printf 'reformat %s\n' "$1" >> "$CALLS"; return 0; }
try_write_log(){ printf 'log\n' >> "$CALLS"; return 0; }
reboot(){ printf 'reboot\n' >> "$CALLS"; exit 0; }
UNATTENDED=yes; CFG_FORMAT=""; CFG_POWEROFF=""; live_dev=sdb; TARGET=/dev/sda
( finalize >/dev/null ) || ko 'finalize failed without FORMAT=yes'
grep -q '^reformat' "$CALLS" && ko 'the stick was reformatted although FORMAT=yes was not set'
grep -q '^reboot$' "$CALLS" || ko 'unattended finalize did not reboot without FORMAT=yes'

if [ "$fail" -ne 0 ]; then
  printf '\n%s check(s) failed\n' "$fail"
  exit 1
fi
printf 'ok    flash: download before erase, no-size guard honours STREAM=yes,\n'
printf '      prepare_disk wipes and zeroes both ends, verify matches/mismatches/\n'
printf '      skips, finalize reformats only with FORMAT=yes and never opens a box\n'
printf '\nall checks passed\n'
