PYTHON ?= $(if $(wildcard .venv/bin/python),.venv/bin/python,python3)
VERSION = $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
ARCHIVE = build/MARU-WorkBench-$(VERSION)-arm64.zip

.PHONY: ci venv test package check upgrade-check
ci:
	bash scripts/check-tree.sh
	$(PYTHON) -B -m unittest test_project_check test_project_tasks

venv:
	@if test -e .venv || test -L .venv; then test -f .venv/pyvenv.cfg && test -x .venv/bin/python || { echo '기존 .venv 경로를 확인하세요.' >&2; exit 1; }; else uv venv --no-project --python /usr/bin/python3 .venv; fi

test: ci
	MARU_POLICY_DIR="$$(./repositories show chezmoi-dotfiles | sed -n '2p')/docs" ./build.sh
	bash test-views.sh

package:
	./package.sh
	bash test-release.sh

check: ci
	$(MAKE) package
	bash test-views.sh

upgrade-check:
	@test -n "$(PREVIOUS)" || { echo '이전 ZIP을 PREVIOUS=경로로 지정하세요.' >&2; exit 1; }
	bash test-stable-upgrade.sh "$(PREVIOUS)" "$(ARCHIVE)"
