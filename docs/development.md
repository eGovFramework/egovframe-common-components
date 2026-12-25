# 개발, 검증과 릴리스

[README](../README.md) · [구조](architecture.md) · [보안](../SECURITY.md) · [변경 기록](../CHANGELOG.md)

## 준비물

| 구분 | 항목 | 용도 |
| --- | --- | --- |
| 필수 | Apple Silicon Mac, macOS 14 이상 | 앱 빌드와 실행 |
| 필수 | Xcode 또는 Command Line Tools의 Swift, Clang, macOS SDK | 앱과 도우미 빌드 |
| 필수 | Git, make, `/usr/bin/python3` | 검사와 CLI |
| 선택 | 연결한 `chezmoi-dotfiles`의 개발용 규격 | `make build`, `make test` |
| 선택 | uv | `make venv` |
| 선택 | GitHub CLI | 비공개 저장소 복제와 릴리스 |
| 정식 패키지·소스 업데이트 | 기존 개인 코드 서명 인증서와 키 | 앱·헬퍼 서명 |

```sh
gh repo clone leejongyoung/maru-workbench
cd maru-workbench
make check
```

## Issue 반복 작업

Swift 6 도구 체인과 GitHub CLI를 사용합니다. `make issues`에서 승인된 번호를 고른 뒤 별도 브랜치에서 `make issue ISSUE=3`처럼 실행합니다. 새 번호는 열린 Issue인지 확인하고 Spec Kit 1.5.1의 명세를 만듭니다. 같은 번호로 다시 실행하면 기존 명세를 사용합니다. 본문은 저장하거나 실행하지 않습니다.

`spec.md`에 사용자 시나리오와 실패·취소 조건, `plan.md`에 영향과 검증 방법, `tasks.md`에 `- [ ]` 단위 작업을 작성합니다. [에이전트 절차](../AGENTS.md)에 따라 구현과 검사를 반복하고 통과한 항목만 `- [x]`로 바꿉니다. `make issue-check ISSUE=3`은 명세·계획·작업 완료와 기본 회귀를 검사합니다. `make test-session`은 Node 24 이상에서 권한과 게시 범위를 별도로 검사합니다. PR 검토 후 다시 `make issues`로 다음 대상을 정합니다. 명령은 외부 이슈를 변경하지 않습니다.

`make env-source`는 별도 접근 권한이 필요한 [chezmoi-dotfiles](https://github.com/leejongyoung/chezmoi-dotfiles)를 `Dependencies/maru-env-dotfiles`에 독립 복제합니다. `Makefile`의 `ENV_REV`로 고정하며 기존 폴더를 덮어쓰거나 개인 설정을 적용하지 않습니다. 일반 빌드와 검사는 복제 없이 동작합니다.

`Resources/Policies`는 고정한 환경 저장소의 `docs/`에서 가져온 배포용 JSON 7개입니다. 갱신 시 `ENV_REV`와 이 파일만 함께 변경하고 `make policy-check`로 대조한 뒤 설치·복구를 검사합니다. 개인 환경 설정은 앱과 분리합니다.

## 명령

| 명령 | 하는 일 |
| --- | --- |
| `make ci` | 파일 검사와 Python 프로젝트 점검·작업·목록 테스트 |
| `swift test` | `Package.swift`를 Xcode에서 열거나 SwiftPM으로 앱 타깃과 Swift 단위 검사 실행. 설치용 번들은 `make build` 사용 |
| `make build` | 앱 번들 생성. 미연결 시 `Resources/Policies` 사용, 저장된 연결이 고장 났으면 중단 |
| `make test-build` | 모의 컴파일러로 빌드 실패·중단·동시 실행 때 이전 앱이 보존되는지 확인 |
| `make test-cli` | 전체 Python 테스트. `T="test_relay"`로 일부만 실행. `.venv`가 없으면 앱과 같은 `/usr/bin/python3` 사용 |
| `make test` | `make ci`, `make test-build`, 앱 빌드와 Mac Swift 화면 검사 |
| `make package` | 앱과 ZIP·SHA-256을 `build/`에 만들고 `Tests/Mac/test-release.sh`로 임시 홈 설치 검증 |
| `make check` | `make test`와 `make package` |
| `make upgrade-check PREVIOUS=이전.zip` | 이전 ZIP에서의 업그레이드 검증 |
| `make venv` | uv로 저장소 로컬 가상환경 생성 |

`make ci`와 `make test`는 전체 Python 테스트를 대신하지 않습니다. 변경한 모듈의 테스트를 함께 실행하세요.

```sh
make test-cli T="test_relay test_relay_policy"
node --test Tests/CLI/test_relay_session.mjs Tests/CLI/test_relay_commit.mjs
```

[자동 검사](../.github/workflows/ci.yml)는 기본 브랜치 변경, PR, 주간 일정과 수동 실행에서 Linux로 `make ci`, macOS로 `swift test`와 `make test-build`를 실행합니다. 저장소 읽기만 허용하며 앱을 설치하거나 배포하지 않습니다. Swift 화면과 설치·복구는 Mac에서 별도로 검증합니다.

## 변경 절차

1. [AGENTS.md](../AGENTS.md)에 따라 CodeGraph로 호출부를 먼저 찾습니다. MCP를 사용할 수 없으면 저장소에서 `codegraph explore`를 실행합니다.
2. 변경한 Python 모듈의 테스트와 관련 Swift 화면만 먼저 확인합니다.
3. 사용자에게 보이는 변경은 [CHANGELOG.md](../CHANGELOG.md)의 **미배포** 항목에 적습니다.
4. 비밀 값, 개인 경로, 보고서, 빌드 산출물은 커밋하지 않습니다.

## 버그 재현

[보고 양식](../.github/ISSUE_TEMPLATE/bug.md)을 사용합니다.

- 임시 홈이나 새 샘플 프로젝트와 합성 자료로 먼저 재현합니다. 개인 설정, 세션, 프로젝트를 지워 재현하지 않습니다.
- 앱 버전과 빌드 번호는 **관리 → 앱 업데이트·복구** 또는 `Resources/Info.plist`에서 확인합니다.
- 화면 문제는 이동 경로와 누른 순서를, CLI 문제는 명령과 종료 코드를 적습니다.
- 느림은 **관리 → 앱 업데이트·복구 → 성능 진단**의 화면 전환 시간과 외부 명령 완료 시간을 구분해 적습니다.
- 환경 문제는 [프로젝트 진단](../README.md#프로젝트-진단)의 상태값을 적습니다. 원문 출력에는 경로가 포함될 수 있으므로 필요한 항목만 옮깁니다.

## 사용성 검증 기준

화면이나 흐름을 바꾸면 해당 화면에서 아래를 확인합니다. 확인하지 못한 항목은 **미검증**으로 남깁니다. CLI나 모델 테스트 통과를 실제 화면 확인으로 기록하지 않습니다.

| 항목 | 통과 기준 |
| --- | --- |
| 문구 | 한국어로 표시하고, 오류에는 원인과 다음에 할 일이 있다 |
| 상태 구분 | 확인 전, 조회 중, 결과 없음, 실패, 미설치를 서로 다르게 표시한다. 조회 실패를 0건이나 비활성으로 표시하지 않는다 |
| 진행과 중복 실행 | 작업 중에는 진행 표시가 있고 같은 동작을 다시 시작할 수 없다 |
| 승인 | 파일·설치·권한을 바꾸기 전에 대상과 영향을 보여 주고, 취소하면 아무것도 바뀌지 않는다 |
| 전환 중 상태 | 프로젝트를 빠르게 바꿔도 이전 결과나 승인이 남지 않는다 |
| 키보드와 접근성 | 키보드만으로 조작할 수 있고, 아이콘 버튼에 이름이 있으며, 상태를 색만으로 전달하지 않는다 |
| 창 크기와 긴 값 | 최소 창 크기와 긴 한글·공백 경로에서 버튼이 가려지지 않는다 |
| 보존 | 업데이트와 설정 변경 뒤에도 기존 개인 설정과 세션이 유지된다 |
| 복구 | 실패 후 다시 시도할 수 있고 부분 적용 상태를 알린다 |

수정한 버그는 고치기 전의 재현 순서를 다시 수행해 확인합니다.

## 화면 검토와 배포 후보 관리

[11.0 요구사항 추적표](requirements/trace.md)에서 인수 조건과 검증 경로를 확인합니다. `make ui-review`는 로그인된 Mac에서 예제 데이터로 프로젝트 목록·상세, 시스템 보호 설정, 작업 검색을 렌더링합니다. `build/ui-review/`의 PNG는 사람이 검토하는 자료입니다. 화면 캡처 생성 자체는 사용성 통과를 뜻하지 않습니다.

`make candidate PREVIOUS=build/MARU-WorkBench-10.24.0-arm64.zip`은 **커밋된 HEAD**를 별도 로컬 복제본에서 검사합니다. 직전 정식판의 ZIP과 같은 이름의 `.zip.sha256`을 신뢰할 수 있는 출처에서 함께 받으세요. 작업 트리의 미커밋 변경은 포함되지 않습니다. Swift·세션·패키지·업그레이드 검사와 화면 출력을 거친 뒤에만 `build/candidates/버전-빌드-커밋/`을 만듭니다. 같은 후보는 덮어쓰지 않습니다.

`manifest.json`에서 소스 커밋, 전후 버전과 빌드, 서명 방식, 실행한 검사와 파일 해시를 대조하세요. `ui-review/`와 명세는 내부 검토용이고, 배포 대상은 검토한 ZIP과 SHA-256 파일입니다. 실패 시에는 이전 후보를 보존하고 원인 수정 후 새 커밋에서 재검사합니다. 후보 검사는 업로드·설치 승인이나 Apple 공증을 대신하지 않습니다.

## 서명

개인용으로 계속 같은 서명을 쓰려면 로그인 키체인에 코드 서명 인증서와 개인 키를 보관합니다. 자체 서명 인증서는 현재 사용자의 코드 서명 용도로만 신뢰합니다. `~/Library/Application Support/MARU WorkBench/signing/personal.cer`에는 해당 **공개 인증서만 DER 형식**으로 저장합니다. 개인 키는 저장소에 넣지 않습니다.

로컬 개발용 `make build`는 개인 설정이 없으면 임시 서명합니다. 서명 폴더가 있는데 인증서나 유효한 키가 없으면 중단합니다. 개발 빌드에서만 `MARU_SIGN_IDENTITY`로 개인 설정을 재정의할 수 있습니다. 개인 서명은 Apple 공증이 아니며 다른 Mac에서 자동으로 신뢰되지 않습니다.

정식 버전의 `make package`, `make candidate`와 앱 내 소스 업데이트는 기존 `MARU WorkBench Personal Code Signing` 인증서와 개인 키가 필요합니다. `MARU_SIGN_IDENTITY`를 해제하고, 정식 패키지 생성 시에는 `MARU_NOTARY_PROFILE`도 해제하세요. 키가 없거나 검증에 실패하면 중단합니다. 임시 서명으로 바꾸거나 새 인증서를 발급하지 마세요.

ZIP의 `install.command --upgrade`에는 개인 키가 필요 없습니다. ZIP을 풀고 `signing.py`를 포함한 파일을 같은 폴더에 둡니다. 이 경로와 소스 업데이트 모두 설치본과 교체본의 서명을 확인합니다. 기존 임시 서명 앱은 개인 서명으로 업데이트할 수 있지만 개인 서명 앱은 동일한 인증서와 앱 식별 조건을 유지해야 합니다. 예전 버전에 없던 헬퍼는 교체본에서 검사합니다.

- 개인용 빌드는 직접 빌드했거나 이 비공개 저장소의 릴리스에서 받아 SHA-256을 대조한 파일만 실행합니다.
- macOS가 실행을 차단해도 Gatekeeper를 끄지 않습니다. 출처를 확인하고 해당 앱 하나만 **시스템 설정 → 개인정보 보호 및 보안**에서 허용합니다. 악성 코드나 손상 경고가 뜨면 중단합니다.
- 다시 서명한 설치본은 macOS가 접근 권한을 다시 요청할 수 있습니다.

배포 전에 `make upgrade-check PREVIOUS=<직전 정식 ZIP>`으로 두 버전의 호환성을 확인합니다. 직전 정식 ZIP과 새 ZIP에서 각각 꺼낸 앱에서 `codesign --verify --deep --strict`가 성공하고 `codesign -dr-`의 `designated =>` 조건이 같아야 합니다. 앱과 각 `Contents/Helpers` 실행 파일에 대해 빈 임시 폴더에서 `codesign -d --extract-certificates`로 추출한 `codesign0`의 SHA-256 지문을 대조하세요. 인증서 이름만으로 판단하지 않습니다.

## 릴리스

버전의 원본은 `Resources/Info.plist` 하나입니다. 빌드와 패키지 이름은 여기서 읽습니다.

1. `CFBundleShortVersionString`과 `CFBundleVersion`을 올립니다. 빌드 번호는 이전보다 커야 업그레이드됩니다.
2. CHANGELOG의 **미배포** 내용을 새 버전 항목으로 옮기고, README의 설치 명령 파일명을 맞춥니다.
3. `make check`와 `make upgrade-check PREVIOUS=<직전 정식 ZIP>`을 실행합니다.
4. 변경한 화면을 위 기준으로 확인하고, 확인하지 못한 항목을 기록합니다.
5. 커밋한 뒤 깨끗한 복제본에서 패키지를 만듭니다.
6. 저장소가 비공개인지 확인하고 새 태그의 GitHub Release에 ZIP과 SHA-256 파일을 올립니다. 기존 태그와 자산은 덮어쓰지 않습니다.
7. 내려받은 자산의 SHA-256을 다시 대조합니다.

패키지 생성은 설치된 앱을 바꾸지 않습니다. 적용은 [설치 안내](install.md)에 따라 앱을 종료한 뒤 `./install.command --upgrade`로 합니다. 되돌리려면 **관리 → 앱 업데이트·복구**에서 백업의 서명과 버전을 확인하고 복원합니다.
