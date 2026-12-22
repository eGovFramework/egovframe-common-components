#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
git rev-parse --is-inside-work-tree >/dev/null
bad=$(git ls-files -z | LC_ALL=C tr '\0' '\n' | awk 'tolower($0) ~ /(^|\/)(\.env($|\.)|\.venv\/|__pycache__\/|\.ds_store$|\.codegraph\/|build\/|[^\/]+\.app\/|node_modules\/|deriveddata\/)|\.(pyc|log|ips|zip|pem|p12|key|mobileprovision|sqlite3?|db)$/')
if [[ -n $bad ]]; then
    printf '추적 대상에서 제외할 파일:\n%s\n' "$bad" >&2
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
