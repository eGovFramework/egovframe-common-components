#!/bin/bash
set -eu
cd "$(dirname "$0")"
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
