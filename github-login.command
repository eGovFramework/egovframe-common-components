#!/bin/bash
set -eu
export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
if ! command -v gh >/dev/null;then echo 'GitHub CLI를 먼저 설치하세요.';exit 1;fi
echo 'GitHub CLI에서 표시한 일회용 코드를 GitHub 공식 페이지에 입력하세요.'
echo '인증을 마친 후 MARU의 관리 → Git → 계정 및 인증에서 ⌘R을 누르세요.'
exec gh auth login --hostname github.com --web --skip-ssh-key
