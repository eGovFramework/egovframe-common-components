#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "$1" >&2; exit 1; }
[[ ${ISSUE:-} =~ ^[1-9][0-9]*$ ]] || fail 'ISSUE=양의정수 형식으로 지정하세요.'
kit=.specify/scripts/bash
shopt -s nullglob
matches=(specs/[0-9]*-issue-"$ISSUE")
(( ${#matches[@]} <= 1 )) || fail '같은 Issue의 명세가 여러 개입니다.'
if (( ${#matches[@]} == 0 )); then
    [[ $1 == start ]] || fail '먼저 make issue를 실행하세요.'
    state=$(gh api "repos/{owner}/{repo}/issues/$ISSUE" --jq 'select(.pull_request == null) | .state')
    [[ $state == open ]] || fail '열린 Issue만 시작할 수 있습니다.'
    exec bash "$kit/create-new-feature.sh" --number "$ISSUE" --short-name "issue-$ISSUE" "Issue #$ISSUE"
fi
dir=${matches[0]}
[[ -d $dir && ! -L $dir && -s $dir/spec.md ]] || fail '명세 디렉터리를 확인하세요.'
case $1 in
    start)
        source "$kit/common.sh"
        _persist_feature_json "$PWD" "$dir"
        echo "$dir/spec.md" ;;
    check)
        SPECIFY_FEATURE_DIRECTORY="$dir" SPECIFY_FEATURE_NO_PERSIST=1 bash "$kit/check-prerequisites.sh" --require-spec --require-tasks
        awk '/^[[:space:]]*[-*] \[[xX]\] .+/ { done++ }
             /^[[:space:]]*[-*] \[ \]/ { pending++ }
             END { exit !(done && !pending) }' "$dir/tasks.md" || fail '미완료 작업이 있거나 완료 근거가 없습니다.' ;;
    *) fail 'start 또는 check를 지정하세요.' ;;
esac
