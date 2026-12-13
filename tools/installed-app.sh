# install.sh と uninstall.sh が管理するバンドルだけを対象にする。
BUNDLE_ID="local.git-tag-sync" # 既存の署名と macOS のプライバシー設定で使う識別子
LABEL="local.reposlet"
LEGACY_LABEL="$BUNDLE_ID"
APP="$HOME/Applications/Reposlet.app"
LEGACY_APP="$HOME/Applications/Git Tag Sync.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LEGACY_PLIST="$HOME/Library/LaunchAgents/$LEGACY_LABEL.plist"
SUPPORT="$HOME/Library/Application Support/Reposlet"
LEGACY_SUPPORT="$HOME/Library/Application Support/Git Tag Sync"
LOG="$HOME/Library/Logs/reposlet.log"
LEGACY_LOG="$HOME/Library/Logs/git-tag-sync.log"
DOMAIN="gui/$(id -u)"

matches_bundle_id() {
  [[ -d "$1" && ! -L "$1" ]] &&
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null)" == "$BUNDLE_ID" ]]
}

bundle_executable() {
  local name
  name="$(plutil -extract CFBundleExecutable raw -o - "$1/Contents/Info.plist" 2>/dev/null)" || return 1
  [[ -n "$name" && "$name" == "${name:t}" && -x "$1/Contents/MacOS/$name" ]] || return 1
  print -r -- "$1/Contents/MacOS/$name"
}

stop_installed_app() {
  local executable pid command_path
  executable="$(bundle_executable "$1")" || return 0
  while IFS= read -r pid; do
    command_path="$(ps -p "$pid" -o comm= 2>/dev/null)" || continue
    if [[ "$command_path" == "$executable" ]]; then kill -TERM "$pid" 2>/dev/null || true; fi
  done < <(pgrep -x "${executable:t}" || true)
}
