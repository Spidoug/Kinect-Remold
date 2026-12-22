#!/usr/bin/env bash
set -euo pipefail
umask 022

script="$(readlink -f "$0")"
root="$(cd "$(dirname "$script")/../.." && pwd)"
source_dir="$root/binaries/linux"
target=/opt/kinect-remold
studio=applications/SynKinectStudio
log=/var/log/kinect-remold-setup.log

report_step(){
  if [[ -n "${progress_fd:-}" ]]; then
    printf '%s\n# %s\n' "$1" "$2" >&3
  fi
}

install_bundle(){
  report_step 10 'Preparing SynKinect Studio and six built-in modules'
  local previous="$target.previous" module
  [[ ! -e "$previous" && ! -L "$previous" ]] || { echo "Check $previous before retrying."; return 1; }
  if [[ -L "$target" || ( -e "$target" && ! -f "$target/$studio/SynKinectStudio.sh" ) ]]; then
    echo "Unrecognized install directory: $target"
    return 1
  fi
  mkdir -p /opt
  stage="$(mktemp -d /opt/.kinect-remold.XXXXXXXX)"
  trap '[[ ! -d "$stage" ]] || rm -rf -- "$stage"' EXIT
  mkdir -p "$stage/applications" "$stage/drivers"
  mkdir -p "$stage/$studio"
  find "$source_dir/$studio" -mindepth 1 -maxdepth 1 ! -name UserData -exec cp -a --no-preserve=ownership -t "$stage/$studio" -- {} +
  local caller_uid="${PKEXEC_UID:-${SUDO_UID:-$EUID}}" caller_name
  [[ "$caller_uid" =~ ^[0-9]+$ ]] || return 1
  caller_name="$(id -nu "$caller_uid")"
  [[ -n "$caller_name" && "$caller_name" != */* && "$caller_name" != . && "$caller_name" != .. ]] || return 1
  [[ ! -L "$target/UserData" && ! -L "$target/UserData/$caller_name" ]] || return 1
  for module in kinect-xbox-360-remold kinect-one-remold; do
    cp -a --no-preserve=ownership "$source_dir/drivers/$module" "$stage/drivers/"
    [[ -f "$stage/drivers/$module/INSTALL.sh" && -f "$stage/drivers/$module/UNINSTALL.sh" ]] || return 1
  done
  # Always deploy the user-writable log configuration from this release.
  install -m 0755 "$root/applications/runtime-templates/linux-x64/SynKinectStudio.sh" "$stage/$studio/SynKinectStudio.sh"
  # Some ZIP extractors discard the Unix executable bits.
  chmod 0755 "$stage/$studio/java/bin/"* "$stage/$studio/java/lib/jspawnhelper" \
    "$stage/drivers/kinect-one-remold/kinect-one-remold" \
    "$stage/drivers/kinect-xbox-360-remold/bin/kinect360-remoldctl" \
    "$stage/drivers/kinect-xbox-360-remold/libexec/kinect360-remold/"kinect360-remold-* || return 1
  [[ -x "$stage/$studio/java/bin/java" && -s "$stage/$studio/lib/SynKinectStudio.jar" ]] || return 1
  (cd "$stage" && find applications drivers ! -type d -print0) >"$stage/.setup-files"
  mkdir -p "$stage/$studio/modules"
  if [[ -d "$target/$studio/modules" ]]; then
    cp -an "$target/$studio/modules/." "$stage/$studio/modules/"
  fi
  chmod -R u+rwX,go+rX,go-w,a-s "$stage"
  if [[ -d "$target" ]]; then mv -T -- "$target" "$previous"; fi
  if ! mv -T -- "$stage" "$target"; then
    if [[ -d "$previous" ]]; then mv -T -- "$previous" "$target"; fi
    return 1
  fi
  # Move recordings on the same filesystem after switching images. On failure
  # leave the previous tree intact, never delete an untransferred recording.
  if [[ -d "$previous/UserData" ]]; then
    mv -T -- "$previous/UserData" "$target/UserData" || return 1
  fi
  mkdir -p "$target/UserData"
  if [[ ! -d "$target/UserData/$caller_name" ]]; then
    install -d -o "$caller_uid" -m 0700 "$target/UserData/$caller_name"
  fi
  if [[ -d "$previous" ]]; then rm -rf -- "$previous"; fi
  mkdir -p /usr/local/share/applications
  cat >/usr/local/share/applications/synkinect-studio.desktop <<EOF
[Desktop Entry]
Type=Application
Name=SynKinect Studio
Exec=$target/$studio/SynKinectStudio.sh
Icon=$target/$studio/synkinect-studio-icon.png
Terminal=false
Categories=Utility;Graphics;
StartupWMClass=SynKinectStudio
EOF
  run_drivers INSTALL
}

run_drivers(){
  local action="$1" module failed=0
  for module in kinect-xbox-360-remold kinect-one-remold; do
    local percent=40 label='Kinect for Xbox 360'
    if [[ "$action" == UNINSTALL ]]; then percent=10; fi
    if [[ "$module" == kinect-one-remold ]]; then percent=$((percent+30)); label='Kinect for Xbox One'; fi
    report_step "$percent" "$label driver"
    echo "$action $module"
    if ! bash "$target/drivers/$module/$action.sh" 3>&- 9>&-; then
      echo "$action failed for $module"
      failed=1
    fi
  done
  return "$failed"
}

uninstall_bundle(){
  local module file saved='' manifest="$target/.setup-files"
  local -A owned=()
  [[ -d "$target" && ! -L "$target" && -f "$target/$studio/SynKinectStudio.sh" ]] || {
    echo 'No recognized Studio installation.'; return 1
  }
  for module in kinect-xbox-360-remold kinect-one-remold; do
    file="$target/drivers/$module/UNINSTALL.sh"
    [[ -f "$file" && "$(readlink -f "$file")" == "$file" ]] || {
      echo "Missing or unsafe driver uninstaller. Reinstall first: $file"; return 1
    }
  done
  if [[ -f "$manifest" && ! -L "$manifest" ]]; then
    while IFS= read -r -d '' file; do owned["$file"]=1; done <"$manifest"
  fi
  run_drivers UNINSTALL || return 1
  report_step 75 "Removing Studio and the applications menu entry"
  if [[ -d "$target/UserData" && ! -L "$target/UserData" ]]; then
    local retained
    retained="$(mktemp -d /opt/kinect-remold-data.XXXXXXXX)"
    chmod 0711 "$retained"
    mv -T -- "$target/UserData" "$retained/UserData" || return 1
    echo "User data retained at $retained/UserData"
  fi
  local list
  list="$(mktemp /opt/.kinect-remold-files.XXXXXXXX)"
  (cd "$target" && find . ! -type d -print0) >"$list"
  while IFS= read -r -d '' file; do
    file="${file#./}"
    [[ "$file" == .setup-files || -n "${owned[$file]:-}" ]] && continue
    if [[ ! -f "$manifest" && ( -f "$source_dir/$file" || -L "$source_dir/$file" ) ]]; then continue; fi
    if [[ -z "$saved" ]]; then
      saved="$(mktemp -d /opt/kinect-remold-saved.XXXXXXXX)"
      echo "Additional files saved in $saved"
    fi
    mkdir -p "$saved/$(dirname "$file")"
    cp -a -- "$target/$file" "$saved/$file"
  done <"$list"
  rm -f -- "$list"
  local entry=/usr/local/share/applications/synkinect-studio.desktop
  if [[ -f "$entry" ]] && grep -Fxq "Exec=$target/$studio/SynKinectStudio.sh" "$entry"; then
    rm -f -- "$entry"
  fi
  rm -rf -- "$target"
}

if [[ "${1:-}" == --apply ]]; then
  (( EUID == 0 )) || { echo 'Administrator privileges required.' >&2; exit 1; }
  if command -v flock >/dev/null; then
    exec 9>/run/kinect-remold-setup.lock
    flock -n 9 || exit 3
  fi
  exec 3>&1
  progress_fd=3
  case "${2:-}" in
    Install) install_bundle >"$log" 2>&1 ;;
    Uninstall) uninstall_bundle >"$log" 2>&1 ;;
    *) exit 2 ;;
  esac
  exit 0
fi

title="Kinect Remold $(<"$root/VERSION") Setup"
install_label='Install'
[[ ! -d "$target" ]] || install_label='Update or repair'
action=Install
dialog=terminal
if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
  if command -v zenity >/dev/null; then dialog=zenity
  elif command -v kdialog >/dev/null; then dialog=kdialog
  fi
fi
if [[ "${1:-}" == --uninstall ]]; then
  action=Uninstall
elif [[ -d "$target" ]]; then
  case "$dialog" in
    zenity) action="$(zenity --list --title="$title" --width=480 --height=260 --text="Manage SynKinect Studio and both drivers" --hide-column=1 --print-column=1 --column=ID --column=Action Install "$install_label" Uninstall Uninstall)" || exit 0 ;;
    kdialog) action="$(kdialog --title "$title" --menu 'Manage SynKinect Studio and both drivers' Install "$install_label" Uninstall Uninstall)" || exit 0 ;;
    terminal)
      read -r -p 'Update or repair [i], uninstall [u] or cancel [Enter]? ' answer || exit 0
      case "$answer" in [Uu]) action=Uninstall ;; [Ii]) action=Install ;; *) exit 0 ;; esac ;;
  esac
fi
case "$action" in
  Install) label="$install_label"; message="$label SynKinect Studio and both drivers?" ;;
  Uninstall) label=Uninstall; message="Remove Studio, its menu entry, both drivers and their system configuration? Personal profile folders will be kept." ;;
  *) exit 0 ;;
esac
message="$message

SynKinect Studio and six built-in modules
Kinect for Xbox 360 driver
Kinect for Xbox One driver

Installation folder
$target

Close Studio before continuing. Administrator access is required."
case "$dialog" in
  zenity) zenity --question --default-cancel --title="$title" --width=500 --ok-label="$label" --cancel-label=Cancel --text="$message" || exit 0 ;;
  kdialog) kdialog --title "$title" --defaultno --yesno "$message" || exit 0 ;;
  terminal)
    printf '\n%s\n\n%s\n' "$title" "$message"
    read -r -p "$label [y/N] " answer || exit 0
    [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]] || exit 0 ;;
esac
if (( EUID == 0 )); then command_line=(bash)
elif [[ "$dialog" != terminal ]] && command -v pkexec >/dev/null; then command_line=(pkexec /bin/bash)
else command_line=(sudo /bin/bash)
fi
echo "$action Studio and drivers..."
code=0
run_setup(){
  "${command_line[@]}" "$script" --apply "$action"
}
if [[ "$dialog" == zenity ]]; then
  # Keep draining the pipe if the progress window is closed during a driver operation.
  set +e
  run_setup | { zenity --progress --title="$title" --text="Preparing setup..." --width=480 --no-cancel --auto-close; cat >/dev/null; }
  code=${PIPESTATUS[0]}
  set -e
else
  run_setup | while IFS= read -r line; do
    if [[ "$line" == '# '* ]]; then printf '%s\n' "${line#\# }"; fi
  done || code=$?
fi
if (( code == 0 )); then
  message='Installation complete. Open SynKinect Studio from the applications menu.'
  if [[ "$action" == Uninstall ]]; then message="Uninstallation complete. See $log for any saved files."; fi
  zenity_mode=--info
  kde_mode=--msgbox
else
  message="$action canceled or incomplete. If setup started, check $log."
  if (( code == 3 )); then message="Another setup is running. Wait for it to finish and retry."; fi
  zenity_mode=--error
  kde_mode=--error
fi
case "$dialog" in
  zenity) zenity "$zenity_mode" --title="$title" --width=460 --text="$message" || true ;;
  kdialog) kdialog --title "$title" "$kde_mode" "$message" || true ;;
  terminal) echo "$message" ;;
esac
exit "$code"
