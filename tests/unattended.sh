#!/usr/bin/env bash
# tests/unattended.sh -- checks the decisions unattended mode makes without a
# person in front of the screen. Runs anywhere: logx and lsblk are replaced by
# stubs driven by a fake topology, so no USB stick, disk or root is needed.
#
# What reading the code does not prove, and this does:
#   - a config file written on Windows (CRLF, quoted values, lowercase keys,
#     comments, an unknown key) still yields the right values;
#   - a missing or non-yes WIPE= does not become a yes;
#   - the disk eligibility rules are the same ones the menu uses: the boot
#     medium, the disk holding the image, an iso9660 carrier and a Ventoy stick
#     are never offered, and an internal disk is not flagged as removable;
#   - the config template that ships in the ISO is still inert.
#
# Usage: bash tests/unattended.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
SRC=haos-installer.sh
fail=0

ko(){ fail=$((fail + 1)); printf '  FAIL  %s\n' "$*"; }

# ---- extract the functions under test --------------------------------------
for fn in cfg_clean config_supported_lang default_keymap parse_config_line parse_config_file \
        cfg_has_keys cfg_candidate cfg_medium_disk cfg_source load_config target_rows \
        unattended_target disk_gb disk_has_haos wt_msg write_info_txt prefer_haos_boot; do
  chunk=$(awk -v n="$fn" '$0 ~ "^" n "\\(\\)\\{" {f=1} f{print} f&&/^}$/{exit}' "$SRC")
  [ -n "$chunk" ] || { printf '%s not found in %s\n' "$fn" "$SRC"; exit 1; }
  eval "$chunk"
  declare -F "$fn" >/dev/null || { printf '%s did not load\n' "$fn"; exit 1; }
done

logx(){ :; }                      # the installer logs to a file; not needed here

# ---- stubs for the parts load_config() talks to ----------------------------
# find_config() mounts media; what is under test is the decision it feeds, so it
# is replaced by a fixed answer. die() would power the machine off, so here it
# only records what it was told. set_strings()/apply_keymap() need a terminal.
CFG_NEXT=""
find_config(){ [ -n "$CFG_NEXT" ] && { CFG_FILE="$CFG_NEXT"; CFG_MNT=$(dirname "$CFG_NEXT"); return 0; }; return 1; }
# die() ends the run in the real script, so only its FIRST message can ever be
# seen; the stub keeps that property, or a second die further down would
# overwrite the one under test.
die(){ [ -n "$DIE_MSG" ] || DIE_MSG="$1"; }
set_strings(){ :; }
apply_keymap(){ KEYMAP_USED="$1|$2"; }
DIE_MSG=""; KEYMAP_USED=""
UI_LANG="en"
LOG=/dev/null
S_UNAT_NOWIPE="no-wipe:%s"
S_TITLE="t"
HAOS_CMDLINE=""""

# ---- stubs -----------------------------------------------------------------
declare -a DISKS=()
declare -A FSTYPE=() LABEL=() SIZE=() MODEL=() VENDOR=() TRAN=() RM=()
declare -A BLOCKDEV=()          # exact byte size per disk, for disk_gb()
blockdev(){ local last="${*: -1}"; printf '%s\n' "${BLOCKDEV[${last#/dev/}]:-0}"; }
S_UNAT_MULTI='%s usable disks found:\n%s'
S_UNAT_NODISK='DISK=%s is not a usable disk here.'
S_UNAT_TOOSMALL='No disk of 32 GB or more was found:\n%s'
S_UNAT_INSTALLED='%s already holds a Home Assistant installation. Add REINSTALL=yes to wipe it.'
S_DISK_SMALL='The disk %s is %s GB. Home Assistant needs at least 32 GB.'
S_DISK_NONE='No internal disk detected.'
describe_part(){ printf 'described'; }

lsblk(){
  local args="$*" last="${*: -1}" dev d
  dev=${last#/dev/}
  case "$args" in
    *NAME,TYPE*)
      for d in ${DISKS[@]+"${DISKS[@]}"}; do printf '%s disk\n' "$d"; done
      return 0 ;;
  esac
  case "$args" in
    *FSTYPE*)  [ -n "${FSTYPE[$dev]:-}" ] && printf '%s\n' "${FSTYPE[$dev]}";  return 0 ;;
    *LABEL*)   [ -n "${LABEL[$dev]:-}" ]  && printf '%s\n' "${LABEL[$dev]}";   return 0 ;;
    *SIZE*)    printf '%s\n' "${SIZE[$dev]:-128G}";   return 0 ;;
    *MODEL*)   printf '%s\n' "${MODEL[$dev]:-SomeDisk}"; return 0 ;;
    *VENDOR*)  printf '%s\n' "${VENDOR[$dev]:-ACME}"; return 0 ;;
    *TRAN*)    printf '%s\n' "${TRAN[$dev]:-sata}";   return 0 ;;
    *HOTPLUG*) printf '0\n'; return 0 ;;
    *RM*)      printf '%s\n' "${RM[$dev]:-0}";        return 0 ;;
    *ROTA*)    printf '0\n'; return 0 ;;
  esac
  return 1
}

# The installer declares its own defaults on one line each, just before it
# starts. Taking them from there instead of keeping a list here means a key that
# is used but never declared -- fatal under 'set -u', which is how unattended
# mode could die on the ISO while this test stayed green -- fails here instead.
DECLS=$(grep -E '^(UNATTENDED|CFG_[A-Z_]+|TARGET|IMG_URL|WIFI_[A-Z_]+)=' "$SRC")

reset(){
  DISKS=(); FSTYPE=(); LABEL=(); SIZE=(); MODEL=(); VENDOR=(); TRAN=(); RM=()
  BLOCKDEV=()
  eval "$DECLS"                  # the same empty defaults the real script starts with
  live_dev=""; IMG_DISK=""
}

# Prints the /dev/name field of every record target_rows() emits.
devs(){ target_rows | cut -f1 | tr '\n' ' '; }

# ---- 1. a config file written on Windows -----------------------------------
reset
tmp=$(mktemp -d)
printf 'UNATTENDED=yes\r\nWIPE=yes\r\nDISK=/dev/nvme0n1\r\nLANG=da\r\n' > "$tmp/haos-installer.cfg"
parse_config_file "$tmp/haos-installer.cfg"
[ "$CFG_UNATTENDED" = "yes" ] || ko "UNATTENDED with CRLF not read (got '$CFG_UNATTENDED')"
[ "$CFG_WIPE" = "yes" ]       || ko "WIPE with CRLF not read (got '$CFG_WIPE')"
[ "$CFG_DISK" = "/dev/nvme0n1" ] || ko "DISK kept a CR (got '$CFG_DISK')"
[ "$CFG_LANG" = "da" ]        || ko "LANG not read (got '$CFG_LANG')"

# ---- 2. comments, blanks, spaces, quotes, lowercase, unknown keys ----------
reset
cat > "$tmp/c2.cfg" <<'EOF'
# written for the mini-pc in the basement
   UNATTENDED = yes

  wipe=yes
DISK="/dev/sda"
IMAGE = "haos_generic-x86-64-18.1.img.xz"
LANG=da
KEYBOARD=dk
POWEROFF=yes
STREAM=yes
FORMAT=yes
NONSENSE=whatever
this line has no equals sign
EOF
parse_config_file "$tmp/c2.cfg"
[ "$CFG_UNATTENDED" = "yes" ] || ko "spaced UNATTENDED not read"
[ "$CFG_WIPE" = "yes" ]       || ko "lowercase wipe= not normalised"
[ "$CFG_DISK" = "/dev/sda" ]  || ko "quotes not stripped from DISK (got '$CFG_DISK')"
[ "$CFG_IMAGE" = "haos_generic-x86-64-18.1.img.xz" ] || ko "IMAGE quotes not stripped (got '$CFG_IMAGE')"
[ "$CFG_KEYMAP" = "dk" ]      || ko "KEYBOARD not read"
[ "$CFG_POWEROFF" = "yes" ]   || ko "POWEROFF not read"
[ "$CFG_STREAM" = "yes" ]     || ko "STREAM not read"
[ "$CFG_FORMAT" = "yes" ]     || ko "FORMAT not read"

# ---- 3. a missing or sloppy WIPE= must never become a yes ------------------
reset
printf 'UNATTENDED=yes\nDISK=/dev/sda\n' > "$tmp/c3.cfg"
parse_config_file "$tmp/c3.cfg"
[ -z "$CFG_WIPE" ] || ko "WIPE must stay empty when absent, got '$CFG_WIPE'"

reset
printf 'UNATTENDED=yes\nWIPE=maybe\nWIPE=1\n' > "$tmp/c4.cfg"
parse_config_file "$tmp/c4.cfg"
[ "$CFG_WIPE" = "yes" ] || ko "WIPE=1 should be accepted as yes, got '$CFG_WIPE'"

reset
printf 'UNATTENDED=yes\nWIPE=maybe\n' > "$tmp/c5.cfg"
parse_config_file "$tmp/c5.cfg"
[ -z "$CFG_WIPE" ] || ko "WIPE=maybe must be ignored, got '$CFG_WIPE'"

# ---- 4. OFF must be respected, not treated as "set" ------------------------
reset
printf 'UNATTENDED=yes\nWIPE=yes\nPOWEROFF=no\nSTREAM=0\nFORMAT=false\n' > "$tmp/c6.cfg"
parse_config_file "$tmp/c6.cfg"
[ -z "$CFG_POWEROFF" ] || ko "POWEROFF=no must clear it, got '$CFG_POWEROFF'"
[ -z "$CFG_STREAM" ]   || ko "STREAM=0 must clear it, got '$CFG_STREAM'"
[ -z "$CFG_FORMAT" ]   || ko "FORMAT=false must clear it, got '$CFG_FORMAT'"

# ---- 5. language helpers ---------------------------------------------------
[ "$(default_keymap da)" = "dk" ] || ko "da must map to dk"
[ "$(default_keymap cs)" = "cz" ] || ko "cs must map to cz"
[ "$(default_keymap sv)" = "se" ] || ko "sv must map to se"
[ "$(default_keymap de)" = "de" ] || ko "de must map to de"
[ "$(default_keymap en)" = "us" ] || ko "en must map to us"
config_supported_lang da || ko "da must be a supported language"
config_supported_lang xx && ko "xx must not be a supported language"

# ---- 6. disk eligibility: the boot medium and the image disk are out -------
reset
DISKS=(sda sdb); TRAN[sda]=sata; TRAN[sdb]=usb; RM[sdb]=1
live_dev=sdb
[ "$(devs)" = "/dev/sda " ] || ko "boot medium offered as target: '$(devs)'"

reset
DISKS=(sda sdb); TRAN[sdb]=usb; RM[sdb]=1
IMG_DISK=sdb
[ "$(devs)" = "/dev/sda " ] || ko "image-carrying disk offered as target: '$(devs)'"

# ---- 6b. the stick that only carries the config is a medium, not a target ---
# Otherwise a 64 MB stick next to the SSD reads as "two eligible disks" and an
# otherwise ready machine refuses to install.
reset
DISKS=(sda sdb); TRAN[sda]=sata; TRAN[sdb]=usb; RM[sdb]=1
CFG_DISK_DEV=sdb
[ "$(devs)" = "/dev/sda " ] || ko "config stick offered as target: '$(devs)'"

# ---- 7. a disk carrying an iso9660 or a Ventoy stick is never a target -----
reset
DISKS=(sda sdb sdc); TRAN[sdb]=usb; RM[sdb]=1; TRAN[sdc]=usb; RM[sdc]=1
FSTYPE[sdb]="iso9660"
LABEL[sdc]="VTOYEFI"
[ "$(devs)" = "/dev/sda " ] || ko "iso9660/Ventoy carrier offered as target: '$(devs)'"

# ---- 8. the removable flag survives into the record ------------------------
reset
DISKS=(sda sdb); TRAN[sda]=sata; TRAN[sdb]=usb; RM[sdb]=1
[ "$(target_rows | awk -F'\t' '$1=="/dev/sda"{print $6}')" = "0" ] || ko "internal disk flagged removable"
[ "$(target_rows | awk -F'\t' '$1=="/dev/sdb"{print $6}')" = "1" ] || ko "USB disk not flagged removable"

# ---- 9. the record carries what the menu shows -----------------------------
reset
DISKS=(sda); SIZE[sda]="465.8G"; MODEL[sda]="Samsung SSD"; VENDOR[sda]="ATA"
rec=$(target_rows)
[ "$(printf '%s' "$rec" | cut -f2)" = "465.8G" ]        || ko "size missing from the record: '$rec'"
[ "$(printf '%s' "$rec" | cut -f4)" = "SSD" ]           || ko "SSD/HDD column missing: '$rec'"
[ "$(printf '%s' "$rec" | cut -f5)" = "ATA Samsung SSD" ] || ko "vendor/model missing: '$rec'"

# ---- 10. the consent gate: no WIPE=yes, no unattended run ------------------
reset
printf 'UNATTENDED=yes\nDISK=/dev/sda\n' > "$tmp/c10.cfg"
CFG_NEXT="$tmp/c10.cfg"; DIE_MSG=""; : > "$tmp/cmd10"; HAOS_CMDLINE="$tmp/cmd10"
load_config
[ -n "$DIE_MSG" ] || ko "missing WIPE=yes must stop the run"
case "$DIE_MSG" in *"c10.cfg"*) ;; *) ko "the refusal must name the config file, got '$DIE_MSG'" ;; esac
[ "$UNATTENDED" = "yes" ] || ko "UNATTENDED should be yes when the file says so"
CFG_NEXT=""; DIE_MSG=""; HAOS_CMDLINE=""

# ---- 11. a file without UNATTENDED=yes leaves the wizard alone -------------
reset
printf 'WIPE=yes\nDISK=/dev/sda\n' > "$tmp/c11.cfg"
CFG_NEXT="$tmp/c11.cfg"; DIE_MSG=""; UNATTENDED=""
load_config
[ -z "$UNATTENDED" ] || ko "UNATTENDED must stay empty without UNATTENDED=yes"
[ -z "$DIE_MSG" ] || ko "nothing should be refused without UNATTENDED=yes, got '$DIE_MSG'"
CFG_NEXT=""

# ---- 12. the command line wins over the file, and can stand alone ----------
reset
printf 'UNATTENDED=yes\nWIPE=yes\nDISK=/dev/sda\nLANG=da\n' > "$tmp/c12.cfg"
printf 'quiet haos.disk=/dev/sdb\n' > "$tmp/cmd12"
CFG_NEXT="$tmp/c12.cfg"; DIE_MSG=""; HAOS_CMDLINE="$tmp/cmd12"
load_config
[ "$CFG_DISK" = "/dev/sdb" ] || ko "command line must win over the file, got '$CFG_DISK'"
[ "$UI_LANG" = "da" ] || ko "LANG=da not applied (got '$UI_LANG')"
[ "$KEYMAP_USED" = "dk|" ] || ko "Danish must set layout dk, got '$KEYMAP_USED'"

reset
printf 'quiet haos.unattended=yes haos.wipe=yes haos.disk=/dev/nvme0n1 haos.lang=sv\n' > "$tmp/cmd13"
CFG_NEXT=""; DIE_MSG=""; UI_LANG="en"; HAOS_CMDLINE="$tmp/cmd13"
load_config
[ "$UNATTENDED" = "yes" ] || ko "haos.unattended=yes on the cmdline must activate it"
[ "$CFG_DISK" = "/dev/nvme0n1" ] || ko "haos.disk not read (got '$CFG_DISK')"
[ "$UI_LANG" = "sv" ] || ko "haos.lang not applied (got '$UI_LANG')"
[ -z "$DIE_MSG" ] || ko "a complete cmdline must not be refused, got '$DIE_MSG'"

# ---- 13. an unsupported LANG falls back to English instead of breaking -----
reset
printf 'UNATTENDED=yes\nWIPE=yes\nLANG=xx\n' > "$tmp/c14.cfg"
CFG_NEXT="$tmp/c14.cfg"; DIE_MSG=""; UI_LANG="en"; HAOS_CMDLINE=""
load_config
[ "$UI_LANG" = "en" ] || ko "unsupported LANG must keep English, got '$UI_LANG'"
[ -z "$DIE_MSG" ] || ko "unsupported LANG must not stop the run"
CFG_NEXT=""

# ---- 14. the template on the ISO sets nothing -------------------------------
# build-iso.sh puts haos-installer.cfg.example on the ISO surface under the real
# name, so find_config() finds it on every boot of the image. A template that
# grew an active WIPE=yes would turn the normal installer into a disk wiper, and
# nobody would have been asked twice.
reset
TPL=haos-installer.cfg.example
if [ ! -r "$TPL" ]; then
  ko "shipped template missing: $TPL"
else
  parse_config_file "$TPL"
  [ -z "$CFG_UNATTENDED$CFG_WIPE$CFG_DISK$CFG_IMAGE$CFG_LANG$CFG_KEYMAP$CFG_POWEROFF$CFG_STREAM$CFG_FORMAT" ] \
    || ko "the shipped template must set nothing, got UNATTENDED='$CFG_UNATTENDED' WIPE='$CFG_WIPE' DISK='$CFG_DISK'"
  # ... and it must not count as a config at all, or it would end the search
  # before a real file on another partition is reached.
  cfg_has_keys "$TPL" && ko 'the shipped template must not read as a config'
  printf '#DISK=/dev/sda\n#WIPE=yes\n' > "$tmp/commented.cfg"
  cfg_has_keys "$tmp/commented.cfg" && ko 'an all-commented file must not read as a config'
  printf 'DISK=/dev/sda\n' > "$tmp/active.cfg"
  cfg_has_keys "$tmp/active.cfg" || ko 'a file with one active key must read as a config'
  printf 'WIPE=n\n' > "$tmp/typo.cfg"
  cfg_has_keys "$tmp/typo.cfg" || ko 'a file with only a worthless key still asks for something'
  CFG_EMPTY=""; CFG_FILE=""
  cfg_candidate "$tmp/commented.cfg" && ko 'cfg_candidate must refuse an empty file'
  [ "$CFG_FILE" = "" ] || ko "cfg_candidate must not set CFG_FILE for an empty file, got '$CFG_FILE'"
  cfg_candidate "$tmp/active.cfg" || ko 'cfg_candidate must accept a file with keys'
  [ "$CFG_FILE" = "$tmp/active.cfg" ] || ko "cfg_candidate picked the wrong file: '$CFG_FILE'"
  [ "$CFG_MNT" = "$tmp" ] || ko "cfg_candidate set the wrong mount point: '$CFG_MNT'"
  # ... and the build has to actually ship it, or the guard above guards air.
  grep -q 'haos-installer.cfg.example' build-iso.sh \
    || ko 'build-iso.sh does not copy the template into the ISO'
fi

# ---- 15. every key the script reads is declared (see DECLS above) ----------
# 'set -u' is on in the script: a CFG_* key read but never declared stops the
# wizard dead -- on the ISO that is a service that restarts into the same error,
# with no menu at all. Nothing here would have noticed before.
for v in $(grep -oE '\$\{?(CFG_[A-Z_]+|UNATTENDED)\b' "$SRC" | tr -d '${' | sort -u); do
  grep -qE "^$v=" "$SRC" || ko "$v is read but never declared: 'set -u' would end the run"
done
[ -n "$DECLS" ] || ko "no declarations extracted from $SRC"

# ---- 16. the unattended image carries a config inside the image ------------
# It cannot sit at the ISO root: find_config() skips the iso9660 partition, since
# that one carries the live system. So the build puts it in the chroot, and
# load_config() reads it as the weakest layer. Exercised against the real
# find_config() where it matters, with the media search stubbed out (this runs on
# a developer machine, not a live ISO).
STUB_FIND_CONFIG=$(declare -f find_config)
eval "$(awk -v n=find_config '$0 ~ "^" n "\\(\\)\\{" {f=1} f{print} f&&/^}$/{exit}' "$SRC")"
# A stub that prints the one mount point the search should walk, if any.
findmnt(){
  case "$*" in
    *TARGET*) if [ -n "$FINDMNT_TARGETS" ]; then printf '%s\n' "$FINDMNT_TARGETS"; fi; return 0 ;;
  esac
  return 1
}
mount(){ return 1; }

reset
printf 'UNATTENDED=yes\nWIPE=yes\n' > "$tmp/baked.cfg"
printf 'UNATTENDED=yes\nWIPE=yes\nDISK=/dev/sdz\n' > "$tmp/haos-installer.cfg"
# find_config() searches media only: the image's own file is load_config()'s
# business, so a stick must still be found when one is built in.
HAOS_IMAGE_CFG="$tmp/baked.cfg"; FINDMNT_TARGETS="$tmp"; CFG_FILE=""
find_config || ko 'a mounted medium is not searched'
[ "$CFG_FILE" = "$tmp/haos-installer.cfg" ] \
  || ko "find_config returned '$CFG_FILE' instead of the medium's file"

eval "$STUB_FIND_CONFIG"           # load_config() above needs its fixed answer
FINDMNT_TARGETS=""

# The file the unattended build installs must ask for exactly that and nothing
# else: an unexpected DISK= or IMAGE= would aim the image at other hardware.
reset
[ -f haos-installer.cfg.unattended ] || ko 'haos-installer.cfg.unattended is missing'
parse_config_file haos-installer.cfg.unattended
[ "$CFG_UNATTENDED" = yes ] || ko 'the unattended image does not ask for unattended'
[ "$CFG_WIPE" = yes ] || ko 'the unattended image does not carry the consent'
rest="$CFG_DISK$CFG_IMAGE$CFG_LANG$CFG_KEYMAP$CFG_POWEROFF$CFG_STREAM$CFG_FORMAT"
[ -z "$rest" ] || ko "the unattended image sets more than it should: '$rest'"

# ---- 17. the layers: image, then medium, then kernel command line -----------
# The point of the layering: changing one key on the unattended image must not
# mean rebuilding an image. A two-line file on a stick has to win over the baked
# one, while the keys it does not mention stay as the image set them.
reset
printf 'UNATTENDED=yes\nWIPE=yes\nPOWEROFF=yes\nLANG=da\n' > "$tmp/baked17.cfg"
printf 'LANG=sv\n' > "$tmp/disk17.cfg"
HAOS_IMAGE_CFG="$tmp/baked17.cfg"; CFG_NEXT="$tmp/disk17.cfg"
UI_LANG=en; HAOS_CMDLINE=""
load_config || ko 'the layered config did not load'
[ "$UNATTENDED" = yes ]      || ko 'the UNATTENDED=yes from the image was lost'
[ "$CFG_POWEROFF" = yes ]    || ko 'POWEROFF=yes from the image config was lost'
[ "$UI_LANG" = sv ]          || ko "a key on the medium did not win (UI_LANG='$UI_LANG')"
[ "$CFG_IMAGE_FILE" = "$tmp/baked17.cfg" ] || ko 'the image config was not recorded as its own layer'

# ... and the kernel command line still wins over both, which is how a VM is
# given one key without any file at all.
reset
printf 'UNATTENDED=yes\nWIPE=yes\nLANG=da\n' > "$tmp/baked17b.cfg"
printf 'LANG=sv\n' > "$tmp/disk17b.cfg"
printf 'quiet haos.lang=de\n' > "$tmp/cmd17"
HAOS_IMAGE_CFG="$tmp/baked17b.cfg"; CFG_NEXT="$tmp/disk17b.cfg"
UI_LANG=en; HAOS_CMDLINE="$tmp/cmd17"
load_config || ko 'the config with a command line layer did not load'
[ "$UI_LANG" = de ] || ko "the kernel command line did not win (UI_LANG='$UI_LANG')"
CFG_NEXT=""; HAOS_CMDLINE=""; HAOS_IMAGE_CFG="$tmp/none.cfg"
[ "$(cfg_source)" != "" ] || ko 'cfg_source prints nothing'

# ---- 18. unattended never waits for a keypress -----------------------------
# The verification screen is the last place to stall: install done, disk written,
# and the run sits on an OK button for ever because nobody is there. wt_msg is
# the box with that button, so under UNATTENDED it must not open one.
WHIPTAIL_CALLS=0
whiptail(){ WHIPTAIL_CALLS=$((WHIPTAIL_CALLS + 1)); return 0; }
wt_dims(){ WT_H=10; WT_W=60; WT_SCROLL=""; }
UNATTENDED=yes
wt_msg "Home Assistant OS installation" "Verification passed."
[ "$WHIPTAIL_CALLS" -eq 0 ] \
  || ko 'unattended opened a message box: the run would wait for an OK'
UNATTENDED=""
wt_msg "Home Assistant OS installation" "Verification passed."
[ "$WHIPTAIL_CALLS" -eq 1 ] || ko 'the wizard lost its message box'

# The steps that must not even be reached unattended: no image menu, no disk
# menu, no typed YES. A prompt here is a hang, and the run has no timeout.
grep -q 'unattended_image_source' "$SRC" || ko 'no unattended image source'
grep -q 'unattended_target' "$SRC" || ko 'no unattended disk choice'

# ---- 19. the summary file a human can read --------------------------------
# The log explains everything and is unreadable to the person who just wants the
# address of a machine in a cupboard. The summary has to name the disk, say
# whether the read-back matched, and carry the address -- in CRLF, or Notepad
# shows one very long line.
reset
TARGET=/dev/sda; VERIFY_STATE="read back from the disk and matched the image"
VERIFY_SHA=deadbeefcafe; BUILD_STAMP="build 2026-11-02 aff04a4"
nmcli(){
  case "$*" in
    *IP4.ADDRESS*)   printf '192.168.1.42/24\n' ;;
    *DEVICE,STATE*)  printf 'eth0:connected\n'    ;;
    *) return 1 ;;
  esac
}
mkdir -p "$tmp/info"
write_info_txt "$tmp/info" || ko 'write_info_txt failed'
info="$tmp/info/haos-install-info.txt"
[ -s "$info" ] || ko 'no summary file was written'
grep -q '/dev/sda' "$info"            || ko 'the summary does not name the disk'
grep -q 'matched the image' "$info"   || ko 'the summary does not say the disk was verified'
grep -q '192.168.1.42' "$info"        || ko 'the summary does not carry the address'
grep -q 'homeassistant.local' "$info" || ko 'the summary does not hint at the mDNS name'
# Checked with od: MSYS grep on Windows drops the CR before matching, so a
# 'grep $'\r'' passes on LF and proves nothing here.
od -An -v -c "$info" | grep -q '\\r' \
  || ko 'the summary is not CRLF: Windows shows it as one line'
write_info_txt "$tmp/absent" && ko 'write_info_txt accepted a directory that does not exist'

# It has to be written where the log goes, or a user finds one file and not the
# other -- the two calls are in copy_log_to_part() and reformat_stick().
[ "$(grep -c 'write_info_txt' "$SRC")" -ge 3 ] \
  || ko 'the summary is not written next to the log'

# ---- 20. the disk count is what a person can act on ------------------------
# A disk under 32 GB can never be the target: the write dies AFTER erasing. It
# must therefore not turn "one usable disk" into "two found" and stop a machine
# that was ready -- and when the run does stop, the refusal has to say which disk
# is which, or two identical drives are just /dev/sda and /dev/sdb.
reset
DISKS=(sda sdb); BLOCKDEV[sda]=500000000000; BLOCKDEV[sdb]=16000000000
SIZE[sda]="465.8G"; MODEL[sda]="Samsung"; SIZE[sdb]="14.9G"; MODEL[sdb]="OldStick"
CFG_DISK=""; TARGET=""; DIE_MSG=""
unattended_target
[ -z "$DIE_MSG" ] || ko "a 16 GB disk stopped a machine with one usable disk: $DIE_MSG"
[ "$TARGET" = /dev/sda ] || ko "the 500 GB disk was not chosen (TARGET='$TARGET')"

reset
DISKS=(sda sdb); BLOCKDEV[sda]=500000000000; BLOCKDEV[sdb]=2000000000000
SIZE[sda]="465.8G"; MODEL[sda]="Samsung"; SIZE[sdb]="1.8T"; MODEL[sdb]="WD"
CFG_DISK=""; TARGET=""; DIE_MSG=""
unattended_target
case "$DIE_MSG" in *2*) ;; *) ko "the refusal does not say how many: '$DIE_MSG'" ;; esac
case "$DIE_MSG" in *"/dev/sda"*|*"/dev/sdb"*) ;; *) ko "the refusal does not name the disks: '$DIE_MSG'" ;; esac
case "$DIE_MSG" in *"465.8G"*) ;; *) ko "the refusal does not show sizes: '$DIE_MSG'" ;; esac
[ -z "$TARGET" ] || ko "a target was chosen with two usable disks: $TARGET"

reset
DISKS=(sda sdb); BLOCKDEV[sda]=500000000000; BLOCKDEV[sdb]=16000000000
SIZE[sdb]="14.9G"; CFG_DISK=/dev/sdb; TARGET=""; DIE_MSG=""
unattended_target
case "$DIE_MSG" in *16*) ;; *) ko "DISK= on a small disk lost its size: '$DIE_MSG'" ;; esac

reset
DISKS=(sda); BLOCKDEV[sda]=16000000000; SIZE[sda]="14.9G"
CFG_DISK=""; TARGET=""; DIE_MSG=""
unattended_target
case "$DIE_MSG" in *"/dev/sda"*) ;; *) ko "only a small disk: the refusal does not name it: '$DIE_MSG'" ;; esac

# ---- 21. the boot loop is broken where Linux can break it -----------------
# Unattended reboots by itself. If the stick is still first in the firmware's
# boot order, the installer runs again and erases the disk it just wrote. The
# HAOS entry is moved in front of everything else -- this checks the order we
# hand to efibootmgr, and that nothing is moved when there is nothing to move.
EFI_OUT=""; EFI_SET=""; EFI_NEXT=""; EFI_FAIL_ORDER=0
# -o writes the order, -n writes BootNext, neither writes anything else.
efibootmgr(){
  local a setnext=0 next=0
  for a in "$@"; do
    case "$a" in
      -o|-O) setnext=1; continue ;;
      -n|-N) next=1; continue ;;
    esac
    if [ "$setnext" = 1 ]; then
      EFI_SET="$a"
      [ "$EFI_FAIL_ORDER" = 1 ] && return 1
      return 0
    fi
    if [ "$next" = 1 ]; then EFI_NEXT="$a"; return 0; fi
  done
  printf '%s\n' "$EFI_OUT"
}
BOOT_ORDER_STATE=""

boot_case(){ EFI_OUT="$1"; EFI_SET=""; EFI_NEXT=""; BOOT_ORDER_STATE=""; prefer_haos_boot; }

boot_case 'BootCurrent: 0001
BootOrder: 0001,0003
Boot0001* UEFI: SanDisk Cruzer 1.00
Boot0003* HAOS	HD(1,GPT,x)/File(\EFI\BOOT\bootx64.efi)'
[ "$EFI_SET" = "0003,0001" ] || ko "the stick stayed first (efibootmgr -o '$EFI_SET')"

boot_case 'BootOrder: 0001,0003
Boot0001* UEFI: SanDisk Cruzer 1.00
Boot0003* HAOS	HD(1,GPT,x)'
[ "$EFI_SET" = "0003,0001" ] || ko "the other entries were not kept in order: '$EFI_SET'"

# Every other entry, in its original order, exactly once.
boot_case 'BootOrder: 0001,0003,0002
Boot0001* UEFI: SanDisk Cruzer 1.00
Boot0003* HAOS	HD(1,GPT,x)/File(\EFI\BOOT\bootx64.efi)
Boot0002  Windows Boot Manager'
[ "$EFI_SET" = "0003,0001,0002" ] || ko "three entries came out as '$EFI_SET'"

# Already first: writing to NVRAM for no reason is a risk taken for nothing.
boot_case 'BootOrder: 0003,0001
Boot0001* UEFI: SanDisk Cruzer 1.00
Boot0003* HAOS	HD(1,GPT,x)'
[ -z "$EFI_SET" ] || ko "NVRAM written although HAOS was already first: '$EFI_SET'"
case "$BOOT_ORDER_STATE" in *already*) ;; *) ko "an unchanged order was not reported: '$BOOT_ORDER_STATE'" ;; esac

# A firmware entry that merely mentions HAOS is not our entry.
boot_case 'BootOrder: 0001,0002
Boot0001* UEFI: HAOS stick
Boot0002* UEFI: SanDisk Cruzer 1.00'
[ -z "$EFI_SET" ] || ko "a 'UEFI: HAOS stick' entry was taken for ours: '$EFI_SET'"
case "$BOOT_ORDER_STATE" in *unchanged*) ;; *) ko "a missing entry was not reported: '$BOOT_ORDER_STATE'" ;; esac

# An empty BootOrder: -o must get one bare entry, not a leading comma.
boot_case 'Boot0003* HAOS	HD(1,GPT,x)'
[ "$EFI_SET" = "0003" ] || ko "an empty boot order produced '$EFI_SET'"

# Firmware that refuses the order may still take BootNext -- one boot only, the
# one that must not fall back to the stick.
EFI_FAIL_ORDER=1
boot_case 'BootOrder: 0001,0003
Boot0001* UEFI: SanDisk Cruzer 1.00
Boot0003* HAOS	HD(1,GPT,x)'
[ "$EFI_NEXT" = "0003" ] || ko "-o was refused and BootNext was not set ('$EFI_NEXT')"
case "$BOOT_ORDER_STATE" in *next*) ;; *) ko "the BootNext fallback was not reported: '$BOOT_ORDER_STATE'" ;; esac
EFI_FAIL_ORDER=0

# Both refused: say so, and do not pretend it worked.
EFI_FAIL_ORDER=1
boot_case 'BootOrder: 0001,0003
Boot0001* UEFI: SanDisk Cruzer 1.00
Boot0003* HAOS	HD(1,GPT,x)'
case "$BOOT_ORDER_STATE" in *unchanged*) ;; *) ko "nothing worked but the state says '$BOOT_ORDER_STATE'" ;; esac
EFI_FAIL_ORDER=0

# ---- 22. a second unattended boot does not erase the first result ---------
# WIPE=yes is standing consent, so without a guard the same stick booting again
# erases the disk it just wrote -- and on Legacy/CSM there is no boot order to
# fix that. A disk that already carries Home Assistant stops the run; wiping it
# on purpose takes a written REINSTALL=yes.
reset
DISKS=(sda); BLOCKDEV[sda]=500000000000; SIZE[sda]="465.8G"; LABEL[sda]="hassos-boot"
CFG_DISK=""; TARGET=""; DIE_MSG=""; CFG_REINSTALL=""
unattended_target
case "$DIE_MSG" in *"/dev/sda"*) ;; *) ko "a disk holding HAOS was not refused: '$DIE_MSG'" ;; esac
case "$DIE_MSG" in *REINSTALL=yes*) ;; *) ko "the refusal does not name the override: '$DIE_MSG'" ;; esac

reset
DISKS=(sda); BLOCKDEV[sda]=500000000000; SIZE[sda]="465.8G"; LABEL[sda]="hassos-data"
CFG_DISK=""; TARGET=""; DIE_MSG=""; CFG_REINSTALL="yes"
unattended_target
[ -z "$DIE_MSG" ] || ko "REINSTALL=yes did not let the wipe through: $DIE_MSG"
[ "$TARGET" = /dev/sda ] || ko "REINSTALL=yes left no target: '$TARGET'"

# A label that merely looks similar is not an installation: refusing there would
# block a legitimate first install.
reset
DISKS=(sda); BLOCKDEV[sda]=500000000000; SIZE[sda]="465.8G"; LABEL[sda]="hassos-boot-old"
CFG_DISK=""; TARGET=""; DIE_MSG=""; CFG_REINSTALL=""
unattended_target
[ -z "$DIE_MSG" ] || ko "a look-alike label stopped the install: $DIE_MSG"
[ "$TARGET" = /dev/sda ] || ko "a look-alike label left no target: '$TARGET'"

[ "$(grep -c 'S_UNAT_INSTALLED=' "$SRC")" -eq 14 ] \
  || ko 'S_UNAT_INSTALLED is not in all 14 languages'

# No new message may be added in one language only: the strings tests check the
# key sets, this one checks the one key added last didn't slip through.
[ "$(grep -c 'S_UNAT_TOOSMALL=' "$SRC")" -eq 14 ] \
  || ko 'S_UNAT_TOOSMALL is not in all 14 languages'

grep -q 'HAOS_VARIANT' build-iso.sh || ko 'build-iso.sh has no variant switch'
grep -q 'haos-installer.cfg.unattended' build-iso.sh \
  || ko 'build-iso.sh does not use the unattended config'
grep -q 'includes.chroot/etc/haos-installer.cfg' build-iso.sh \
  || ko 'build-iso.sh does not bake the config into the image'

# ---- 23. the reformat step never waits for a typed YES unattended ----------
# reformat_stick() asks the wizard user to type YES. Under UNATTENDED nobody can
# type anything, so FORMAT=yes in the config is the consent and no box may open:
# a box there would hang the run after a finished installation.
eval "$(awk -v n=reformat_confirm '$0 ~ "^" n "\\(\\)\\{" {f=1} f{print} f&&/^}$/{exit}' "$SRC")"
declare -F reformat_confirm >/dev/null || ko 'reformat_confirm not found in the script'
S_FMT_ASK='reformat %s?'
S_FMT_TYPE='type YES'
S_WARN='warning'
ANS=""
# The call runs in a command substitution, so a counter variable would not
# survive; a file records whether a box was opened. The real call swaps fds
# (3>&1 1>&2 2>&3), so the answer is printed on stderr.
WHIP_LOG="$tmp/whiptail-calls"
: > "$WHIP_LOG"
whiptail(){ printf 'x\n' >> "$WHIP_LOG"; [ -n "$ANS" ] && printf '%s\n' "$ANS" >&2; return 0; }
UNATTENDED=yes
reformat_confirm sdb || ko 'reformat_confirm refused unattended FORMAT=yes'
[ ! -s "$WHIP_LOG" ] \
  || ko 'reformat_confirm opened a box in unattended mode: the run would wait for a typed YES'
UNATTENDED=""; ANS="YES"
reformat_confirm sdb || ko 'reformat_confirm did not accept a typed YES'
[ "$(wc -l < "$WHIP_LOG")" -eq 1 ] || ko 'reformat_confirm lost its typed-YES box in the wizard'
ANS="no"
reformat_confirm sdb && ko 'reformat_confirm accepted anything other than YES'

rm -rf "$tmp"

if [ "$fail" -ne 0 ]; then
  printf '\n%s check(s) failed\n' "$fail"
  exit 1
fi

printf 'ok    unattended: CRLF, quotes, lowercase and unknown keys handled, WIPE\n'
printf '      never assumed, consent gate stops a config without it, cmdline wins\n'
printf '      over the file, language keys right, and the same disk exclusions\n'
printf '      as the menu (boot medium, image disk, config stick, iso9660, Ventoy).\n'
printf '      The template shipped in the ISO sets nothing.\n'
printf '\nall checks passed\n'
