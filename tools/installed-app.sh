# install.sh と uninstall.sh が管理するバンドルだけを対象にする。
matches_bundle_id() {
  [[ -d "$1" && ! -L "$1" ]] &&
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null)" == "$2" ]]
}

stop_installed_app() {
  local executable="$1/Contents/MacOS/$2"
  local pid command_path
  while IFS= read -r pid; do
    command_path="$(ps -p "$pid" -o comm= 2>/dev/null)" || continue
    if [[ "$command_path" == "$executable" ]]; then kill -TERM "$pid" 2>/dev/null || true; fi
  done < <(pgrep -x "$2" || true)
}
