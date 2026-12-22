#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
cli="$PWD/MARU WorkBench.app/Contents/Resources/maru"
export HOME=$(mktemp -d)
trap 'rm -rf "$HOME"' EXIT
repo="$HOME/테스트 repo"
git init -q "$repo"
git -C "$repo" remote add origin git@github.com:leejongyoung/agent-workbench.git
if "$cli" repos connect chezmoi-dotfiles "$repo"; then exit 1; fi
"$cli" repos connect agents-workbench "$repo" | grep 연결됨
touch "$repo/한글 파일"
"$cli" repos show agents-workbench | grep '한글 파일'
git -C "$repo" remote set-url origin https://github.com/leejongyoung/chezmoi-dotfiles.git
if "$cli" repos show agents-workbench; then exit 1; fi
"$cli" repos connect chezmoi-dotfiles "$repo" | grep 연결됨
"$cli" repos reset chezmoi-dotfiles
test -f "$repo/한글 파일"
echo PASS
"$cli" repos connect chezmoi-dotfiles "$repo"
git config --global user.email default@example.org
"$cli" github email chezmoi-dotfiles local+test@example.org
test "$(git -C "$repo" config user.email)" = local+test@example.org
if "$cli" github email chezmoi-dotfiles invalid; then exit 1;fi
test "$(git config --global user.email)" = default@example.org
"$cli" github inherit chezmoi-dotfiles
test "$(git -C "$repo" config user.email)" = default@example.org
echo 'Email PASS'
mkdir -p "$HOME/mock"
cat > "$HOME/mock/gh" <<'MOCK'
#!/bin/bash
case "$*" in
 "api --hostname github.com user --jq .login") echo test-account;;
 "auth logout --hostname github.com --user test-account --no-revoke") touch "$HOME/logout-ok";;
 "auth login --hostname github.com --web --skip-ssh-key") touch "$HOME/login-ok";;
 *) exit 1;;
esac
MOCK
chmod +x "$HOME/mock/gh"
export PATH="$HOME/mock:$PATH"
if Sources/CLI/github-check logout wrong; then exit 1;fi
test ! -e "$HOME/logout-ok"
Sources/CLI/github-check logout test-account
sed '/^export PATH=/d' Sources/CLI/github-login.command | bash
test -e "$HOME/logout-ok" && test -e "$HOME/login-ok"
echo 'Mock authentication PASS'
