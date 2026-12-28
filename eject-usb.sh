#!/bin/bash
# Eject, unmount and mount external USB drives on Linux. Run it for a menu, or with "help".
# It never forces: if a drive is in use, it says so and leaves the drive alone.
# Needs bash 4+, lsblk (util-linux) and udisksctl (udisks2).

LSBLK=lsblk
UDISKSCTL=udisksctl
LSOF=lsof
FINDMNT=findmnt

SELF=$(readlink -f "${BASH_SOURCE[0]}")
APP_BIN="$HOME/.local/bin/eject-usb"
APP_ENTRY="${XDG_DATA_HOME:-$HOME/.local/share}/applications/eject-usb.desktop"
EFI=c12a7328-f81f-11d2-ba4b-00a0c93ec93b

if [ "$(uname)" != Linux ]; then
  echo "  This version is for Linux. Use 'Eject USB.command' on a Mac, or 'Eject USB.exe' on Windows."
  exit 1
fi
cd / || exit 1 # do not hold a drive open by sitting in one of its folders

if [ -t 1 ]; then RED=$'\e[31m' GREEN=$'\e[32m' YELLOW=$'\e[33m' CYAN=$'\e[36m' OFF=$'\e[0m'
else RED='' GREEN='' YELLOW='' CYAN='' OFF=''; fi
good() { echo "  $GREEN$1$OFF"; }
warn() { echo "  $YELLOW$1$OFF"; }
bad() { echo "  $RED$1$OFF"; }

# ---- Finding drives ----------------------------------------------------------

# Sets FIELD to one value from a line of "lsblk -P" output. lsblk writes special characters
# as \xNN, so the line is matched and decoded here, never evaluated as code.
field() {
  local re="(^| )$1=\"([^\"]*)\""
  FIELD=''
  if [[ $2 =~ $re ]]; then
    printf -v FIELD '%b' "${BASH_REMATCH[2]}"
    FIELD=${FIELD//[[:cntrl:]]/}
    FIELD="${FIELD#"${FIELD%%[![:space:]]*}"}"
    FIELD="${FIELD%"${FIELD##*[![:space:]]}"}"
  fi
}

# Fills these, one entry per external USB drive.
find_drives() {
  local line kname parent path type tran size fs label mount part model serial disk i running
  local -A disk_of index system children
  local -a locked_part locked_disk
  DEVS=() MODELS=() SIZES=() SERIALS=() NAMES=() MOUNTED=() UNMOUNTED=() LOCKED=()

  # What this system runs from. Asked directly, as lsblk may show another mount point instead.
  running=$(for mount in / /boot /boot/efi /usr /var /home; do "$FINDMNT" -n -o SOURCE "$mount"; done 2>/dev/null | sed 's/\[.*//')

  while IFS= read -r line; do
    field KNAME "$line"; kname=$FIELD
    field PKNAME "$line"; parent=$FIELD
    field PATH "$line"; path=$FIELD
    field TYPE "$line"; type=$FIELD
    field TRAN "$line"; tran=$FIELD
    field SIZE "$line"; size=$FIELD
    field FSTYPE "$line"; fs=$FIELD
    field LABEL "$line"; label=$FIELD
    field MOUNTPOINT "$line"; mount=$FIELD
    field PARTTYPE "$line"; part=$FIELD
    if [ -z "$kname" ]; then continue; fi

    if [ -n "$parent" ]; then disk=${disk_of[$parent]}; children[$parent]=1; else disk=$kname; fi
    disk_of[$kname]=$disk
    if [ "$type" = disk ] && [ "$tran" = usb ]; then
      field VENDOR "$line"; model=$FIELD
      field MODEL "$line"; model="$model $FIELD"
      field SERIAL "$line"; serial=$FIELD
      model=${model# }
      index[$kname]=${#DEVS[@]}
      DEVS+=("$path") MODELS+=("${model:-USB drive}") SIZES+=("${size:-0}") SERIALS+=("$serial")
      NAMES+=('') MOUNTED+=(0) UNMOUNTED+=(0) LOCKED+=(0)
    fi
    if [ -z "$disk" ] || [ -z "${index[$disk]}" ]; then continue; fi
    i=${index[$disk]}

    # Never offer a drive this system is running from.
    case "$mount" in / | /boot | /boot/* | /usr | /var | /home | '[SWAP]') system[$i]=1 ;; esac
    if [[ $'\n'"$running"$'\n' == *$'\n'"$path"$'\n'* ]]; then system[$i]=1; fi

    if [ -n "$mount" ]; then MOUNTED[i]=$((MOUNTED[i] + 1))
    else
      if [ "$part" = $EFI ]; then continue; fi
      case "$fs" in
        '' | swap | LVM2_member | linux_raid_member) continue ;;
        crypto_LUKS) locked_part+=("$kname"); locked_disk+=("$i"); continue ;;
      esac
      UNMOUNTED[i]=$((UNMOUNTED[i] + 1))
    fi
    if [ -n "$label" ]; then NAMES[i]="${NAMES[i]:+${NAMES[i]}, }$label"; fi
  done < <("$LSBLK" -b -P -o KNAME,PKNAME,PATH,TYPE,TRAN,SIZE,FSTYPE,LABEL,MOUNTPOINT,PARTTYPE,VENDOR,MODEL,SERIAL 2>/dev/null)

  # An encrypted partition with nothing opened inside it is locked.
  for i in "${!locked_part[@]}"; do
    if [ -z "${children[${locked_part[i]}]}" ]; then LOCKED[${locked_disk[i]}]=1; fi
  done
  for i in "${!system[@]}"; do
    unset "DEVS[i]" "MODELS[i]" "SIZES[i]" "SERIALS[i]" "NAMES[i]" "MOUNTED[i]" "UNMOUNTED[i]" "LOCKED[i]"
  done
  DEVS=("${DEVS[@]}") MODELS=("${MODELS[@]}") SIZES=("${SIZES[@]}") SERIALS=("${SERIALS[@]}")
  NAMES=("${NAMES[@]}") MOUNTED=("${MOUNTED[@]}") UNMOUNTED=("${UNMOUNTED[@]}") LOCKED=("${LOCKED[@]}")
}

status() {
  if [ "${SIZES[$1]}" = 0 ]; then echo "not readable"
  elif ((MOUNTED[$1] && UNMOUNTED[$1])); then echo "part mounted"
  elif ((MOUNTED[$1])); then echo mounted
  elif ((UNMOUNTED[$1])); then echo unmounted
  elif ((LOCKED[$1])); then echo locked
  else echo "no volume"; fi
}

title() { if [ -n "${NAMES[$1]}" ]; then echo "${NAMES[$1]} (${MODELS[$1]})"; else echo "${MODELS[$1]} (${DEVS[$1]})"; fi; }

show_drives() {
  local i size
  echo
  printf '  %s#  %-22s %-8s %-13s %s%s\n' "$CYAN" Name Size Status Device "$OFF"
  for i in "${!DEVS[@]}"; do
    size=--
    if [ "${SIZES[i]}" != 0 ]; then size="$(((SIZES[i] + 500000000) / 1000000000)) GB"; fi
    printf '  %d  %-22s %-8s %-13s %s\n' $((i + 1)) "${NAMES[i]:---}" "$size" "$(status "$i")" "${MODELS[i]} (${DEVS[i]})"
  done
  echo
}

# Sets PICK from a list number, a drive's name, or a device such as sdb or /dev/sdb.
pick_drive() {
  local want=${1,,} i
  PICK=''
  if [[ $want =~ ^[0-9]{1,3}$ ]] && ((10#$want >= 1 && 10#$want <= ${#DEVS[@]})); then
    PICK=$((10#$want - 1))
    return 0
  fi
  for i in "${!DEVS[@]}"; do
    if [ "/dev/${want#/dev/}" = "${DEVS[i]}" ] || [[ ", ${NAMES[i],,}, " == *", $want, "* ]]; then
      if [ -n "$PICK" ]; then warn "More than one drive is called '$1'. Use its number instead."; PICK=''; return 1; fi
      PICK=$i
    fi
  done
  [ -n "$PICK" ]
}

# ---- Actions -----------------------------------------------------------------

# Linux reuses names such as /dev/sdb, so check this is still the drive that was listed.
still_there() {
  local line serial size
  line=$("$LSBLK" -b -d -P -o PATH,SIZE,SERIAL "${DEVS[$1]}" 2>/dev/null)
  field SERIAL "$line"; serial=$FIELD
  field SIZE "$line"; size=$FIELD
  if [ -n "$line" ] && [ "$serial" = "${SERIALS[$1]}" ] && [ "${size:-0}" = "${SIZES[$1]}" ]; then return 0; fi
  warn "That drive is no longer connected."
  return 1
}

# Lists "device<tab>mount point<tab>type<tab>filesystem" for everything on a drive, as it is now.
parts() {
  local line path mount type
  while IFS= read -r line; do
    field PATH "$line"; path=$FIELD
    field MOUNTPOINT "$line"; mount=$FIELD
    field TYPE "$line"; type=$FIELD
    field FSTYPE "$line"
    printf '%s\t%s\t%s\t%s\n' "$path" "$mount" "$type" "$FIELD"
  done < <("$LSBLK" -P -o PATH,MOUNTPOINT,TYPE,FSTYPE "${DEVS[$1]}" 2>/dev/null)
}

show_blockers() {
  local mount users
  users=$(parts "$1" | cut -f2 | while IFS= read -r mount; do
    if [ -n "$mount" ]; then
      "$LSOF" -w -- "$mount" 2>/dev/null | awk 'NR > 1 { print "    - " $1 " (process " $2 ")" }'
    fi
  done | sort -u)
  if [ -n "$users" ]; then
    echo "  Possibly using it:"
    echo "$users"
  else
    echo "  No app was found using it. Check for files, or a terminal, open on the drive."
  fi
}

# Runs udisksctl, keeping its message in OUTPUT.
udisks() { OUTPUT=$("$UDISKSCTL" "$@" 2>&1); }

unmount_all() {
  local round path
  local -a mounted
  for round in 1 2 3 4 5; do # a volume can be mounted in more than one place
    mapfile -t mounted < <(parts "$1" | awk -F'\t' '$2 != "" { print $1 }')
    if [ ${#mounted[@]} -eq 0 ]; then return 0; fi
    for path in "${mounted[@]}"; do udisks unmount -b "$path" || return 1; done
  done
  OUTPUT="It is still mounted."
  return 1
}

lock_all() {
  local path kind fs
  local -a open=()
  local previous=''
  # An opened encrypted volume is listed right after the partition that holds it.
  while IFS=$'\t' read -r path kind fs; do
    if [ "$kind" = crypt ] && [ -n "$previous" ]; then open+=("$previous"); fi
    if [ "$fs" = crypto_LUKS ]; then previous=$path; fi
  done < <(parts "$1" | cut -f1,3,4)
  for path in "${open[@]}"; do udisks lock -b "$path" || return 1; done
}

eject_steps() { unmount_all "$1" && lock_all "$1" && udisks power-off -b "${DEVS[$1]}"; }
unmount_steps() { unmount_all "$1" && lock_all "$1"; }

# Runs the steps for an action, offering a retry when Linux refuses.
attempt() {
  local steps=$1 i=$2 message=$3 choice
  while true; do
    still_there "$i" || return 1
    if "$steps" "$i"; then return 0; fi
    bad "$message It said:"
    echo "    ${OUTPUT//$'\n'/$'\n'    }"
    show_blockers "$i"
    echo
    echo "  [R] Retry"
    echo "  [Enter] Cancel"
    read -r -p "  Choose: " choice
    if [ "${choice,,}" != r ]; then warn "Cancelled. The drive is still connected."; return 1; fi
  done
}

do_eject() {
  local try
  echo "  Ejecting $(title "$1")..."
  attempt eject_steps "$1" "NOT ejected, do not unplug." || return 1
  for try in {1..20}; do
    if ! "$LSBLK" -d -n -o PATH "${DEVS[$1]}" >/dev/null 2>&1; then
      good "Done. $(title "$1") is safe to unplug."
      echo "  To use it again, unplug it and plug it back in."
      return 0
    fi
    sleep 0.25
  done
  warn "The eject was accepted but the drive is still listed. Do not unplug it yet."
  return 1
}

do_unmount() {
  if ((!MOUNTED[$1])); then warn "It is not mounted."; return 1; fi
  echo "  Unmounting $(title "$1")..."
  attempt unmount_steps "$1" "NOT unmounted." || return 1
  good "Done. It is unmounted but still connected: eject it before unplugging."
}

do_mount() {
  local path mount fs part line failed=0
  if ((!UNMOUNTED[$1])); then
    if ((LOCKED[$1])); then warn "It is encrypted and locked. Unlock it in your file manager first."
    else warn "There is nothing to mount on it."; fi
    return 1
  fi
  still_there "$1" || return 1
  echo "  Mounting $(title "$1")..."
  while IFS= read -r line; do
    field PATH "$line"; path=$FIELD
    field MOUNTPOINT "$line"; mount=$FIELD
    field PARTTYPE "$line"; part=$FIELD
    field FSTYPE "$line"; fs=$FIELD
    if [ -n "$mount" ] || [ "$part" = $EFI ]; then continue; fi
    case "$fs" in '' | swap | LVM2_member | linux_raid_member | crypto_LUKS) continue ;; esac
    if udisks mount -b "$path" </dev/null; then good "$OUTPUT"; else bad "$OUTPUT"; failed=1; fi
  done < <("$LSBLK" -P -o PATH,MOUNTPOINT,PARTTYPE,FSTYPE "${DEVS[$1]}" 2>/dev/null)
  return $failed
}

# ---- App menu entry ----------------------------------------------------------

do_install() {
  if [ -e "$APP_BIN" ] && ! grep -q '^# Eject, unmount and mount external USB drives on Linux' "$APP_BIN"; then
    warn "$APP_BIN already exists and is a different program. Nothing was changed."
    return 1
  fi
  mkdir -p "${APP_BIN%/*}" "${APP_ENTRY%/*}" || return 1
  if [ "$SELF" != "$APP_BIN" ]; then cp -- "$SELF" "$APP_BIN" || return 1; fi
  chmod 755 "$APP_BIN" || return 1
  cat >"$APP_ENTRY" <<EOF || return 1
[Desktop Entry]
Type=Application
Name=Eject USB
Comment=Safely eject, unmount and mount external drives
Exec="$APP_BIN"
Icon=drive-removable-media
Terminal=true
Categories=Utility;
EOF
  good "Installed. Open 'Eject USB' from your app menu."
}

do_uninstall() {
  if [ -e "$APP_BIN" ] && ! grep -q '^# Eject, unmount and mount external USB drives on Linux' "$APP_BIN"; then
    warn "$APP_BIN is a different program. Nothing was changed."
    return 1
  fi
  rm -f -- "$APP_BIN" "$APP_ENTRY" && good "Removed from your app menu."
}

# ---- Menu and command line ---------------------------------------------------

show_help() {
  cat <<'EOF'

  Run it without anything for a menu, or with one of these:

    list                show external USB drives and their status
    eject NAME          safely eject a drive so it can be unplugged
    unmount NAME        hide a drive but keep it connected
    mount NAME          bring an unmounted drive back
    install             add "Eject USB" to your app menu, just for you
    uninstall           remove it from your app menu

  NAME is the drive's name, its number in the list, or a device such as sdb.
  Only external USB drives are listed. After an eject, replug the drive to use it again.

EOF
}

need_tools() {
  local tool
  for tool in "$LSBLK" "$UDISKSCTL"; do
    if ! command -v "$tool" >/dev/null; then
      bad "'${tool##*/}' is needed but not installed."
      if [ "$tool" = "$UDISKSCTL" ]; then echo "  Install the 'udisks2' package with your package manager, then try again."; fi
      return 1
    fi
  done
}

menu() {
  local choice
  while true; do
    find_drives
    if [ ${#DEVS[@]} -eq 0 ]; then echo "  No external USB drives are connected."; return; fi
    show_drives
    read -r -p "  Number or name (Enter to quit): " choice || return
    if [ -z "$choice" ] || [ "$choice" = q ]; then return; fi
    if ! pick_drive "$choice"; then warn "Nothing was chosen for '$choice'."; continue; fi

    echo "  $(title "$PICK")"
    echo "  [E] Eject, so it can be unplugged"
    if ((MOUNTED[PICK])); then echo "  [U] Unmount: hide it but keep it connected"; fi
    if ((UNMOUNTED[PICK])); then echo "  [M] Mount: bring it back"; fi
    echo "  [Enter] Back"
    read -r -p "  Choose: " choice
    case "${choice,,}" in
      e) do_eject "$PICK" ;;
      u) do_unmount "$PICK" ;;
      m) do_mount "$PICK" ;;
    esac
  done
}

# Keeps the window open when started from an app menu or file manager instead of a shell.
pause_if_own_window() {
  if [ ! -t 0 ]; then return; fi
  case "$(ps -o comm= -p $PPID 2>/dev/null)" in
    bash | sh | dash | zsh | fish | ksh | tcsh | -*) ;;
    *) read -r -p "  Press Enter to close " ;;
  esac
}

case "$1" in
  '')
    if need_tools; then menu; code=0; else code=1; fi
    pause_if_own_window
    exit $code
    ;;
  list)
    need_tools || exit 1
    find_drives
    if [ ${#DEVS[@]} -eq 0 ]; then echo "  No external USB drives are connected."; else show_drives; fi
    ;;
  eject | unmount | mount)
    if [ -z "$2" ]; then warn "Say which drive, for example: $1 \"My SSD\""; exit 1; fi
    need_tools || exit 1
    find_drives
    if ! pick_drive "$2"; then warn "'$2' was not matched to an external USB drive. Use 'list' to see the choices."; exit 1; fi
    "do_$1" "$PICK"
    ;;
  install) do_install ;;
  uninstall) do_uninstall ;;
  help | -h | --help) show_help ;;
  *) warn "Unknown command '$1'."; show_help; exit 1 ;;
esac
