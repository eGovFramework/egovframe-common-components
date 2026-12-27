# 앱의 maru CLI와 같은 시스템 Python을 기본으로 사용한다.
PYTHON ?= $(if $(wildcard .venv/bin/python),.venv/bin/python,/usr/bin/python3)
VERSION = $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
ARCHIVE = build/MARU-WorkBench-$(VERSION)-arm64.zip
UNITTEST = PYTHONPATH="$(CURDIR)/Sources/CLI:$(CURDIR)/scripts:$(CURDIR)/Tests/CLI" $(PYTHON) -B -m unittest

.DEFAULT_GOAL := ci
ENV_REV := 04e0477e248de53d43d1845ea88b2974f16cf5e1
ENV_DIR := Dependencies/maru-env-dotfiles
.PHONY: issues issue issue-check test-session env-source policy-check
env-source:
	@if ! test -e "$(ENV_DIR)"; then \
		git clone --no-checkout https://github.com/leejongyoung/chezmoi-dotfiles.git "$(ENV_DIR)" && \
		git -C "$(ENV_DIR)" switch --detach "$(ENV_REV)"; \
	fi
	$(MAKE) policy-check

policy-check:
	@test "$$(git -C "$(ENV_DIR)" rev-parse HEAD)" = "$(ENV_REV)" || { echo '환경 저장소 버전을 확인하세요. 기존 작업은 변경하지 않습니다.' >&2; exit 1; }
	@set -e; for file in Resources/Policies/*.json; do \
		cmp "$$file" "$(ENV_DIR)/docs/$${file##*/}"; \
	done
export ISSUE
issues:
	gh issue list --state open --limit 100 --json number,title,url --jq 'sort_by(.number)[] | [.number,.title,.url] | @tsv'

issue:
	bash scripts/issue.sh start

issue-check:
	bash scripts/issue.sh check
	$(MAKE) ci

test-session:
	$(UNITTEST) test_agent_hub test_agent_board test_agent_sidebar test_agent_claude test_herdr_spaces test_mobile_server test_relay test_relay_policy test_relay_journal test_relay_timeline test_next_task test_space_memory test_essential
	node --test Tests/CLI/test_agent_activity.mjs Tests/CLI/test_relay_session.mjs Tests/CLI/test_relay_commit.mjs

.PHONY: ci venv build test-cli test-build test package check upgrade-check ui-review candidate
ui-review:
	MARU_UI_REVIEW=1 swift test --filter InterfaceReview

export PREVIOUS
candidate:
	/usr/bin/python3 -I scripts/candidate.py
ci:
	bash scripts/check-tree.sh
	$(UNITTEST) test_project_check test_project_tasks test_portfolio test_deliverables test_candidate

venv:
	@if test -e .venv || test -L .venv; then test -f .venv/pyvenv.cfg && test -x .venv/bin/python || { echo '기존 .venv 경로를 확인하세요.' >&2; exit 1; }; else uv venv --no-project --python /usr/bin/python3 .venv; fi

build:
	@state=$$(Sources/CLI/repositories show chezmoi-dotfiles) || { echo 'chezmoi-dotfiles 연결을 복구한 뒤 다시 빌드하세요.' >&2; exit 1; }; \
	case "$$state" in \
	연결됨*) \
		dir=$$(printf '%s\n' "$$state" | sed -n 2p); \
		test -f "$$dir/docs/maru-install-v1.json" || { echo '연결된 chezmoi-dotfiles에 설치 규격이 없습니다. 저장소를 동기화하세요.' >&2; exit 1; }; \
		MARU_POLICY_DIR="$$dir/docs" ./build.sh ;; \
	*) \
		MARU_POLICY_DIR="$(CURDIR)/Resources/Policies" ./build.sh ;; \
	esac

# 일부만 실행: make test-cli T="test_relay test_relay_policy"
test-cli:
	$(UNITTEST) $(or $(T),discover -s Tests/CLI)

# 모의 컴파일러로 빌드 실패·중단·동시 실행과 규격 연결 상태를 확인
test-build:
	bash Tests/Mac/test-build.sh

test: ci test-build build
	bash Tests/Mac/test-views.sh

package:
	scripts/package.sh
	bash Tests/Mac/test-release.sh

check: ci test-build
	$(MAKE) package
	bash Tests/Mac/test-views.sh

upgrade-check:
	@test -n "$(PREVIOUS)" || { echo '이전 ZIP을 PREVIOUS=경로로 지정하세요.' >&2; exit 1; }
	bash Tests/Mac/test-stable-upgrade.sh "$(PREVIOUS)" "$(ARCHIVE)"
