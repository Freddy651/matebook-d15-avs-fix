#!/usr/bin/env bash
set -euo pipefail

firmware=/usr/lib/firmware/intel/avs/tgl/dsp_basefw.bin
firmware_hash=c9d5e942c13e826ce0effeeb1e3c97963113c3c4823a4e23462d52862841111f
config=/etc/modprobe.d/99-matebook-d15-avs.conf
unit=/etc/systemd/system/matebook-d15-dmic.service
rule=/etc/udev/rules.d/90-matebook-d15-dmic.rules
state=/var/lib/matebook-d15-avs-fix
pci=/sys/bus/pci/devices/0000:00:1f.3
targets=("$firmware" "$config" "$unit" "$rule")

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
note() { printf '%s\n' "$*" >&2; }
require() { command -v "$1" >/dev/null || die "Required command missing: $1"; }
exists() { [[ -e $1 || -L $1 ]]; }

usage() {
  cat <<'HELP'
Usage:
  ./matebook-avs-fix.sh --status
  ./matebook-avs-fix.sh --prepare-only HUAWEI_ISST.zip
  sudo ./matebook-avs-fix.sh --install [PATH_TO_DSP_FIRMWARE]
  sudo ./matebook-avs-fix.sh --revert

Preparation prints the path to the verified firmware. Install without a path
reuses the known firmware if it is already present. Install and revert both
require a full shutdown and power-on afterwards.
HELP
}

read_id() {
  if [[ -r $1 ]]; then cat "$1"; else printf 'unknown'; fi
}

status() {
  printf 'Model: %s / %s\n' "$(read_id /sys/class/dmi/id/product_name)" \
    "$(read_id /sys/class/dmi/id/board_name)"
  printf 'Audio PCI ID: %s:%s (subsystem %s:%s)\n' \
    "$(read_id "$pci/vendor")" "$(read_id "$pci/device")" \
    "$(read_id "$pci/subsystem_vendor")" "$(read_id "$pci/subsystem_device")"
  if [[ -L $pci/driver ]]; then
    printf 'Driver: %s\n' "$(basename "$(readlink "$pci/driver")")"
  fi
  if [[ -f $firmware ]]; then sha256sum -- "$firmware"; fi
  if [[ -r /proc/asound/cards ]]; then cat /proc/asound/cards; fi
  if command -v amixer >/dev/null; then
    amixer -c DMIC sget DMIC || note 'DMIC mixer unavailable in this session.'
  fi
}

check_hardware() {
  local board codec
  board=$(read_id /sys/class/dmi/id/board_name)
  [[ $(read_id /sys/class/dmi/id/product_name) == BoDE-WXX9 &&
     ( $board == BoDE-WXX9-PCB-B3 || $board == BoDE-WXX9-PCB-B4 ) ]] ||
    die "Unsupported MateBook board: $board"
  [[ $(read_id "$pci/vendor") == 0x8086 && $(read_id "$pci/device") == 0xa0c8 &&
     $(read_id "$pci/subsystem_vendor") == 0x152d &&
     $(read_id "$pci/subsystem_device") == 0x1371 ]] ||
    die 'Expected Intel Tiger Lake audio controller 8086:a0c8 / 152d:1371.'
  for codec in /sys/class/sound/hwC*D*/vendor_id; do
    [[ -r $codec ]] || continue
    case $(read_id "$codec") in
      0x14f11f87) return ;;
    esac
  done
  note 'SN6140 is currently not visible. Only the exact DMI and PCI IDs could be checked.'
}

verify_firmware() {
  local checksum
  [[ -f $1 ]] || die "Firmware file missing: $1"
  checksum=$(sha256sum < "$1")
  [[ ${checksum%% *} == "$firmware_hash" ]] || die 'Firmware SHA-256 differs from the known working image.'
}

extract_one() {
  local archive=$1 destination=$2 pattern=$3
  local -a matches
  7z x -y -r -o"$destination" -- "$archive" "$pattern" >&2 || die "Could not extract $archive"
  mapfile -d '' -t matches < <(find "$destination" -type f -iname "$pattern" -print0)
  (( ${#matches[@]} == 1 )) || die "Expected one $pattern in $archive"
  printf '%s\n' "${matches[0]}"
}

prepare() {
  local archive=$1 nested outer inner image
  (( EUID != 0 )) || die 'Run firmware preparation as a regular user.'
  require 7z
  archive=$(realpath -e -- "$archive")
  [[ -f $archive ]] || die "Expected a ZIP file: $archive"
  make_workdir
  nested=$(extract_one "$archive" "$workdir/zip" '*.zip')
  outer=$(extract_one "$nested" "$workdir/installer" '*.exe')
  inner=$(extract_one "$outer" "$workdir/isst" 'ISST_*.exe')
  # This member has a fixed path in the supported package.
  7z x -y -o"$workdir/payload" -- "$inner" 'IntelSST/Fw/dsp_fw_release.bin' >&2
  image=$workdir/payload/IntelSST/Fw/dsp_fw_release.bin
  verify_firmware "$image"
  rm -rf -- "$workdir/zip" "$workdir/installer" "$workdir/isst"
  printf '%s\n' "$image"
  trap - EXIT
}

make_workdir() {
  workdir=$(mktemp -d -- /tmp/matebook-avs.XXXXXXXX)
  trap 'rm -rf -- "$workdir"' EXIT
}

lock_state() {
  (( EUID == 0 )) || die 'Run this command with sudo.'
  require mkinitcpio
  require systemctl
  require flock
  install -d -m 0700 -- "$state"
  exec {lock_fd}<"$state"
  flock -n "$lock_fd" || die 'Another install or revert is running.'
}

check_options() {
  local configured option
  local -a boot_options
  configured=$(modprobe --showconfig)
  while IFS= read -r option; do
    [[ $option == dsp_driver=4 ]] || die "Conflicting modprobe setting: $option"
  done < <(awk '
    $1 == "options" && $2 ~ /^snd[-_]intel[-_]dspcfg$/ {
      for (i = 3; i <= NF; i++) if ($i ~ /^dsp_driver=/) print $i
    }' <<< "$configured")

  read -r -a boot_options < /proc/cmdline
  for option in "${boot_options[@]}"; do
    case ${option//-/_} in
      snd_intel_dspcfg.dsp_driver=4) ;;
      snd_intel_dspcfg.dsp_driver=*) die "Conflicting kernel boot parameter: $option" ;;
    esac
  done
}

# Remember exactly which files this installer creates. An identical file that
# already exists is left in place and never acquires an ownership record.
check_file() {
  local source=$1 destination=$2 record=$state/${2##*/}
  if exists "$destination" &&
     { [[ -L $destination || ! -f $destination ]] || ! cmp -s -- "$source" "$destination"; }; then
    die "Existing file differs: $destination"
  fi
  if exists "$record" && ! cmp -s -- "$source" "$record"; then
    die "Installation record differs: $record"
  fi
}

place_file() {
  local source=$1 destination=$2 record=$state/${2##*/} staged
  exists "$destination" && return 0
  if ! exists "$record"; then
    install -m 0600 -- "$source" "$workdir/record"
    mv -T -- "$workdir/record" "$record"
  fi
  install -d -- "${destination%/*}"
  staged=$(mktemp -- "${destination%/*}/.matebook-avs.XXXXXXXX")
  if ! install -m 0644 -- "$source" "$staged" || ! ln -T -- "$staged" "$destination"; then
    rm -f -- "$staged"
    die "Could not create $destination. Run --revert or retry after resolving the error."
  fi
  rm -f -- "$staged"
}

install_fix() {
  local source=${1:-$firmware} target
  lock_state
  check_hardware
  require modprobe
  require modinfo
  [[ -x /usr/bin/amixer ]] || die 'Install alsa-utils first.'
  modinfo snd_soc_avs >/dev/null || die 'The running kernel has no snd_soc_avs module.'
  check_options
  make_workdir

  if ! exists "$firmware" && { exists "$firmware.zst" || exists "$firmware.xz"; }; then
    die 'Compressed AVS firmware already exists. Inspect it before installing another image.'
  fi
  [[ -f $source ]] || die 'Provide the firmware path from --prepare-only.'
  install -m 0600 -- "$source" "$workdir/${firmware##*/}"
  verify_firmware "$workdir/${firmware##*/}"

  printf 'options snd-intel-dspcfg dsp_driver=4\n' > "$workdir/${config##*/}"
  cat > "$workdir/${unit##*/}" <<'UNIT'
[Unit]
Description=Set Huawei MateBook D 15 internal microphone capture gain
After=sound.target alsa-restore.service alsa-state.service
StartLimitIntervalSec=15s
StartLimitBurst=3

[Service]
Type=oneshot
ExecStart=/usr/bin/amixer -c DMIC sset DMIC 100%%
Restart=on-failure
RestartSec=1s
UNIT
  cat > "$workdir/${rule##*/}" <<'RULE'
ACTION=="add", SUBSYSTEM=="sound", KERNEL=="controlC[0-9]*", ATTRS{id}=="DMIC", TAG+="systemd", ENV{SYSTEMD_WANTS}+="matebook-d15-dmic.service"
RULE

  for target in "${targets[@]}"; do check_file "$workdir/${target##*/}" "$target"; done
  set -E
  trap 'note "Installation stopped. Fix the reported error and retry, or run --revert."' ERR
  for target in "${targets[@]}"; do place_file "$workdir/${target##*/}" "$target"; done
  systemctl daemon-reload
  mkinitcpio -P
  note 'Installation complete. Shut down fully, then power on and run --status.'
}

revert_fix() {
  local target record managed=0
  lock_state
  for target in "${targets[@]}"; do
    record=$state/${target##*/}
    [[ -f $record ]] || continue
    managed=1
    if exists "$target" &&
       { [[ -L $target || ! -f $target ]] || ! cmp -s -- "$record" "$target"; }; then
      die "File changed since installation: $target. Review it before retrying."
    fi
  done
  if (( ! managed )); then
    note 'No files recorded by this installer.'
    return
  fi
  for target in "${targets[@]}"; do
    if [[ -f $state/${target##*/} ]]; then rm -f -- "$target"; fi
  done
  systemctl daemon-reload
  mkinitcpio -P
  for target in "${targets[@]}"; do rm -f -- "$state/${target##*/}"; done
  note 'Rollback complete. Shut down fully, then power on.'
}

case ${1:---help} in
  -h|--help)       [[ $# -le 1 ]] || die 'Unexpected arguments.'; usage ;;
  --status)        [[ $# == 1 ]] || die 'Unexpected arguments.'; status ;;
  --prepare-only)  [[ $# == 2 ]] || die 'Provide a Huawei ISST ZIP file.'; prepare "$2" ;;
  --install)       [[ $# -le 2 ]] || die 'Provide at most one firmware file.'; install_fix "${2:-}" ;;
  --revert)        [[ $# == 1 ]] || die 'Unexpected arguments.'; revert_fix ;;
  *)               die 'Unknown command. See --help.' ;;
esac
