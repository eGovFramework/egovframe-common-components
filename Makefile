PYTHON ?= $(if $(wildcard .venv/bin/python),.venv/bin/python,python3)
VERSION = $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
ARCHIVE = build/MARU-WorkBench-$(VERSION)-arm64.zip
UNITTEST = PYTHONPATH="$(CURDIR)/Sources/CLI:$(CURDIR)/scripts:$(CURDIR)/Tests/CLI" $(PYTHON) -B -m unittest

.PHONY: ci venv build test-cli test package check upgrade-check
ci:
	bash scripts/check-tree.sh
	$(UNITTEST) test_project_check test_project_tasks

venv:
	@if test -e .venv || test -L .venv; then test -f .venv/pyvenv.cfg && test -x .venv/bin/python || { echo '기존 .venv 경로를 확인하세요.' >&2; exit 1; }; else uv venv --no-project --python /usr/bin/python3 .venv; fi

build:
	MARU_POLICY_DIR="$$(Sources/CLI/repositories show chezmoi-dotfiles | sed -n '2p')/docs" ./build.sh

# 일부만 실행: make test-cli T="test_relay test_relay_policy"
test-cli:
	$(UNITTEST) $(or $(T),discover -s Tests/CLI)

test: ci build
	bash Tests/Mac/test-views.sh

package:
	scripts/package.sh
	bash Tests/Mac/test-release.sh

check: ci
	$(MAKE) package
	bash Tests/Mac/test-views.sh

upgrade-check:
	@test -n "$(PREVIOUS)" || { echo '이전 ZIP을 PREVIOUS=경로로 지정하세요.' >&2; exit 1; }
	bash Tests/Mac/test-stable-upgrade.sh "$(PREVIOUS)" "$(ARCHIVE)"
