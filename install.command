#!/bin/bash
# Fresh installations only. Does not replace existing apps or shell startup files.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
umask 077
app="$HOME/Applications/MARU WorkBench.app"
cli="$HOME/.local/bin/maru"
[[ "$(uname -m)" == arm64 ]] || { echo 'Apple Silicon이 필요합니다.'; exit 1; }
xcode-select -p >/dev/null || { echo 'xcode-select --install 후 다시 실행하세요.'; exit 1; }
[[ ! -e "$app" && ! -L "$app" && ! -e "$cli" && ! -L "$cli" ]] || { echo '기존 앱 또는 CLI가 있습니다. 기존 앱의 설치 및 운영을 이용하세요.'; exit 1; }
codesign --verify --strict "MARU WorkBench.app"
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
stage=$(mktemp -d "$HOME/Applications/.maru.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "MARU WorkBench.app" "$stage/MARU WorkBench.app"
codesign --verify --strict "$stage/MARU WorkBench.app"
cat > "$stage/maru" <<'WRAPPER'
#!/bin/bash
exec "$HOME/Applications/MARU WorkBench.app/Contents/Resources/maru" "$@"
WRAPPER
chmod 700 "$stage/maru"
mv "$stage/MARU WorkBench.app" "$app"
mv "$stage/maru" "$cli" || { mv "$app" "$stage/MARU WorkBench.app"; exit 1; }
echo "설치 완료 · $app"
echo "명령어 경로 · $cli"
if [[ "${1:-}" == --offline ]]; then exit 0; fi
if [[ ! -x /opt/homebrew/bin/brew ]]; then
  echo '패키지 설치에는 Homebrew가 필요합니다. https://brew.sh/ko/'
else
  read -r -p 'GitHub CLI로 저장소 준비를 진행할까요? [y/N] ' answer || answer=n
  if [[ "$answer" == y ]]; then
    if ! command -v gh >/dev/null; then
      read -r -p 'Homebrew로 gh를 설치할까요? [y/N] ' answer || answer=n
      if [[ "$answer" == y ]]; then brew install gh; fi
    fi
    if command -v gh >/dev/null; then
      gh auth status --hostname github.com >/dev/null 2>&1 || gh auth login --hostname github.com --web --skip-ssh-key
      for repo in chezmoi-dotfiles agent-workbench maru-workbench; do
        dir="$HOME/Developer/personal/$repo"
        if [[ "$repo" == chezmoi-dotfiles ]]; then dir="$HOME/.local/share/chezmoi"; fi
        if [[ -e "$dir" || -L "$dir" ]]; then echo "기존 경로 유지 · $dir"; continue; fi
        read -r -p "leejongyoung/$repo 복제 → $dir [y/N] " answer || answer=n
        if [[ "$answer" == y ]]; then
          mkdir -p "$(dirname "$dir")"
          gh repo clone "leejongyoung/$repo" "$dir"
        fi
      done
    fi
  fi
fi
open "$app"
