#!/bin/bash
# Eject, unmount and mount external drives on a Mac. Double-click it, or run it with "help".
# Needs no password and never forces: if a drive is in use, it says so and leaves it alone.
# Written for the bash 3.2 that comes with macOS.

DISKUTIL=/usr/sbin/diskutil
PLISTBUDDY=/usr/libexec/PlistBuddy
LSOF=/usr/sbin/lsof

if [ "$(uname)" != "Darwin" ]; then
  echo "  This version is for macOS. On Windows, use 'Eject USB.exe'."
  exit 1
fi

cd / || exit 1 # do not hold a drive open by sitting in one of its folders
PLIST=$(mktemp -t ejectusb) || exit 1
trap 'rm -f "$PLIST"' EXIT

TAB=$'\t'
if [ -t 1 ]; then RED=$'\033[31m' GREEN=$'\033[32m' YELLOW=$'\033[33m' CYAN=$'\033[36m' OFF=$'\033[0m'
else RED='' GREEN='' YELLOW='' CYAN='' OFF=''; fi
good() { echo "  $GREEN$1$OFF"; }
warn() { echo "  $YELLOW$1$OFF"; }
bad() { echo "  $RED$1$OFF"; }

# ---- Finding drives ----------------------------------------------------------

get() {
  local value
  value=$("$PLISTBUDDY" -c "Print :$1" "$PLIST" 2>/dev/null) || return 1
  echo "$value"
}
whole() { echo "$1" | sed -E 's/^(disk[0-9]+).*/\1/'; }
info() { "$DISKUTIL" info -plist "$1" >"$PLIST" 2>/dev/null; }

# One line per volume: owning physical disk, name, mount point.
VOLUMES=''
add_volume() { VOLUMES="$VOLUMES$1$TAB$2$TAB$3"$'\n'; }

read_volumes() {
  local i=0 j base id owner store name mount
  VOLUMES=''
  "$DISKUTIL" list -plist >"$PLIST" 2>/dev/null
  while id=$(get "AllDisksAndPartitions:$i:DeviceIdentifier"); do
    base="AllDisksAndPartitions:$i"
    owner=$id
    # APFS volumes sit on a virtual disk, which points back to the physical one.
    if store=$(get "$base:APFSPhysicalStores:0:DeviceIdentifier"); then owner=$(whole "$store"); fi

    name=$(get "$base:VolumeName"); mount=$(get "$base:MountPoint")
    if [ -n "$name$mount" ]; then add_volume "$owner" "$name" "$mount"; fi

    j=0
    while get "$base:Partitions:$j:DeviceIdentifier" >/dev/null; do
      name=$(get "$base:Partitions:$j:VolumeName"); mount=$(get "$base:Partitions:$j:MountPoint")
      if [ "$(get "$base:Partitions:$j:Content")" != "EFI" ] && [ -n "$name$mount" ]; then
        add_volume "$owner" "$name" "$mount"
      fi
      j=$((j + 1))
    done

    j=0
    while get "$base:APFSVolumes:$j:DeviceIdentifier" >/dev/null; do
      name=$(get "$base:APFSVolumes:$j:VolumeName"); mount=$(get "$base:APFSVolumes:$j:MountPoint")
      case "$name" in
        Preboot | Recovery | VM | Update) ;; # macOS system volumes
        *) if [ -n "$name$mount" ]; then add_volume "$owner" "$name" "$mount"; fi ;;
      esac
      j=$((j + 1))
    done
    i=$((i + 1))
  done
}

# Fills these, one entry per external drive.
find_drives() {
  local id boot store external size
  IDS=() MODELS=() SIZES=() NAMES=() STATES=()

  # Never offer the drive macOS is running from.
  info /
  boot=$(get ParentWholeDisk)
  if store=$(get "APFSPhysicalStores:0:APFSPhysicalStore"); then boot="$boot $(whole "$store")"; fi

  external=$("$DISKUTIL" list external physical 2>/dev/null | sed -n -E 's|^/dev/(disk[0-9]+) .*|\1|p')
  if [ -z "$external" ]; then return; fi
  read_volumes
  for id in $external; do
    case " $boot " in *" $id "*) continue ;; esac
    info "$id"
    size=$(get TotalSize || get Size)
    IDS+=("$id")
    MODELS+=("$(get MediaName)")
    SIZES+=("${size:-0}")
    NAMES+=("$(echo "$VOLUMES" | awk -F'\t' -v d="$id" '$1 == d && $2 != "" { printf "%s%s", s, $2; s = ", " }')")
    STATES+=("$(echo "$VOLUMES" | awk -F'\t' -v d="$id" '
      $1 == d { if ($3 != "") m++; else u++ }
      END { print m && u ? "part mounted" : m ? "mounted" : u ? "unmounted" : "no volume" }')")
  done
}

title() { if [ -n "${NAMES[$1]}" ]; then echo "${NAMES[$1]} (${MODELS[$1]})"; else echo "${MODELS[$1]} (${IDS[$1]})"; fi; }
is_mounted() { case "${STATES[$1]}" in mounted | "part mounted") return 0 ;; *) return 1 ;; esac; }
is_unmounted() { case "${STATES[$1]}" in unmounted | "part mounted") return 0 ;; *) return 1 ;; esac; }

show_drives() {
  local i
  echo
  printf '  %s#  %-22s %-8s %-13s %s%s\n' "$CYAN" Name Size Status Device "$OFF"
  for ((i = 0; i < ${#IDS[@]}; i++)); do
    printf '  %d  %-22s %-8s %-13s %s\n' $((i + 1)) "${NAMES[$i]:---}" \
      "$(awk -v b="${SIZES[$i]}" 'BEGIN { if (b > 0) printf "%.0f GB", b / 1e9; else print "--" }')" \
      "${STATES[$i]}" "${MODELS[$i]} (${IDS[$i]})"
  done
  echo
}

# Sets PICK from a list number, a volume name or an identifier such as disk4.
pick_drive() {
  local want i
  want=$(echo "$1" | tr '[:upper:]' '[:lower:]')
  PICK=''
  if [[ $want =~ ^[0-9]{1,3}$ ]] && ((10#$want >= 1 && 10#$want <= ${#IDS[@]})); then
    PICK=$((10#$want - 1))
    return 0
  fi
  for ((i = 0; i < ${#IDS[@]}; i++)); do
    if [ "$want" = "${IDS[$i]}" ] || echo "$VOLUMES" | tr '[:upper:]' '[:lower:]' |
      WANT="$want" awk -F'\t' -v d="${IDS[$i]}" '$1 == d && $2 == ENVIRON["WANT"] { f = 1 } END { exit !f }'; then
      if [ -n "$PICK" ]; then warn "More than one drive is called '$1'. Use its number instead."; PICK=''; return 1; fi
      PICK=$i
    fi
  done
  [ -n "$PICK" ]
}

# ---- Actions -----------------------------------------------------------------

# macOS reuses disk numbers, so check this is still the drive that was listed.
still_there() {
  local size
  info "${IDS[$1]}"
  size=$(get TotalSize || get Size)
  if [ "$(get MediaName)" = "${MODELS[$1]}" ] && [ "${size:-0}" = "${SIZES[$1]}" ]; then return 0; fi
  warn "That drive is no longer connected."
  return 1
}

show_blockers() {
  local mount users
  users=$(echo "$VOLUMES" | awk -F'\t' -v d="${IDS[$1]}" '$1 == d && $3 != "" { print $3 }' |
    while IFS= read -r mount; do
      "$LSOF" -- "$mount" 2>/dev/null | awk 'NR > 1 { gsub(/\\x20/, " ", $1); print "    - " $1 " (process " $2 ")" }'
    done | sort -u)
  if [ -n "$users" ]; then
    echo "  Possibly using it:"
    echo "$users"
  else
    echo "  No app was found using it. Check for files, or a Terminal window, open on the drive."
  fi
}

# Runs a diskutil command on a drive, offering a retry when macOS refuses.
run_diskutil() {
  local verb=$1 i=$2 output choice
  while true; do
    still_there "$i" || return 1
    if output=$("$DISKUTIL" "$verb" "${IDS[$i]}" 2>&1); then return 0; fi
    case "$verb" in
      eject) bad "NOT ejected, do not unplug. macOS said:" ;;
      unmountDisk) bad "NOT unmounted. macOS said:" ;;
      *) bad "NOT mounted. macOS said:" ;;
    esac
    echo "$output" | sed 's/^/    /'
    if [ "$verb" != mountDisk ]; then show_blockers "$i"; fi
    echo
    echo "  [R] Retry"
    echo "  [Enter] Cancel"
    read -r -p "  Choose: " choice
    case "$choice" in r | R) ;; *) warn "Cancelled. The drive is still connected."; return 1 ;; esac
  done
}

do_eject() {
  echo "  Ejecting $(title "$1")..."
  run_diskutil eject "$1" || return 1
  good "Done. $(title "$1") is safe to unplug."
  echo "  To use it again, unplug it and plug it back in."
}

do_unmount() {
  if ! is_mounted "$1"; then warn "It is not mounted."; return 1; fi
  echo "  Unmounting $(title "$1")..."
  run_diskutil unmountDisk "$1" || return 1
  good "Done. It is unmounted but still connected: eject it before unplugging."
}

do_mount() {
  if ! is_unmounted "$1"; then warn "There is nothing to mount on it."; return 1; fi
  echo "  Mounting $(title "$1")..."
  run_diskutil mountDisk "$1" || return 1
  good "Done. The drive is mounted."
}

# ---- Menu and command line ---------------------------------------------------

show_help() {
  cat <<'EOF'

  Double-click for a menu, or run it in Terminal with one of these:

    list                show external drives and their status
    eject NAME          safely eject a drive so it can be unplugged
    unmount NAME        hide a drive but keep it connected
    mount NAME          bring an unmounted drive back

  NAME is the drive's name, its number in the list, or an identifier such as disk4.
  Only external drives are listed. After an eject, replug the drive to use it again.

EOF
}

menu() {
  local choice
  while true; do
    find_drives
    if [ ${#IDS[@]} -eq 0 ]; then echo "  No external drives are connected."; return; fi
    show_drives
    read -r -p "  Number or name (Enter to quit): " choice || return
    if [ -z "$choice" ] || [ "$choice" = q ]; then return; fi
    if ! pick_drive "$choice"; then warn "Nothing was chosen for '$choice'."; continue; fi

    echo "  $(title "$PICK")"
    echo "  [E] Eject, so it can be unplugged"
    if is_mounted "$PICK"; then echo "  [U] Unmount: hide it but keep it connected"; fi
    if is_unmounted "$PICK"; then echo "  [M] Mount: bring it back"; fi
    echo "  [Enter] Back"
    read -r -p "  Choose: " choice
    case "$choice" in
      e | E) do_eject "$PICK" ;;
      u | U) do_unmount "$PICK" ;;
      m | M) do_mount "$PICK" ;;
    esac
  done
}

case "$1" in
  '')
    menu
    if [ -t 0 ]; then read -r -p "  Press Enter to close "; fi
    ;;
  list)
    find_drives
    if [ ${#IDS[@]} -eq 0 ]; then echo "  No external drives are connected."; else show_drives; fi
    ;;
  eject | unmount | mount)
    if [ -z "$2" ]; then warn "Say which drive, for example: $1 \"My SSD\""; exit 1; fi
    find_drives
    if ! pick_drive "$2"; then warn "'$2' was not matched to an external drive. Use 'list' to see the choices."; exit 1; fi
    "do_$1" "$PICK"
    ;;
  help | -h | --help) show_help ;;
  *) warn "Unknown command '$1'."; show_help; exit 1 ;;
esac
