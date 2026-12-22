#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
git rev-parse --is-inside-work-tree >/dev/null
bad=$(git ls-files -z | LC_ALL=C tr '\0' '\n' | awk 'tolower($0) ~ /(^|\/)(\.env($|\.)|\.venv\/|__pycache__\/|\.ds_store$|\.codegraph\/|build\/|[^\/]+\.app\/|node_modules\/|deriveddata\/)|\.(pyc|log|ips|zip|pem|p12|key|mobileprovision|sqlite3?|db)$/')
if [[ -n $bad ]]; then
    printf '추적 대상에서 제외할 파일:\n%s\n' "$bad" >&2
    exit 1
fi
# 소스는 Sources, 검사는 Tests, 도구는 scripts에 둔다. 루트에는 아래 파일만 허용한다.
stray=$(git ls-files | awk '!/\// && !/^(\.gitignore|AGENTS\.md|CHANGELOG\.md|CLAUDE\.md|Makefile|Package\.swift|PROGRESS\.md|README\.md|SECURITY\.md|build\.sh)$/')
if [[ -n $stray ]]; then
    printf '루트에 둘 수 없는 파일(docs/architecture.md의 배치 규칙 참고):\n%s\n' "$stray" >&2
    exit 1
fi
# Report filenames only. Never print the matching credential or personal path.
if git grep --cached -IlE '(/Users/[^ /]+/|gh[pousr]_[[:alnum:]]{30,}|github_pat_[[:alnum:]_]{40,}|-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----)' -- .; then
    echo '개인 경로나 인증 자료를 제거하세요.' >&2
    exit 1
else
    status=$?
    [[ $status == 1 ]] || exit "$status"
fi
echo '추적 파일 검사 통과'
