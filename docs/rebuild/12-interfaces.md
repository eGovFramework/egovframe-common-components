# 12 · 인터페이스 설계서 — 준비 근거부터 실행 영수증까지

[재구축 기준서](README.md) · [요구사항](06-needs.md) · [아키텍처](08-architecture.md) · [판정과 흐름](09-flows.md) · [데이터 규칙](11-data.md) · [보안](13-security.md)

**제안 계약 v1.** 한 사용자 Mac 안에서 Swift 작업표가 번들 Python CLI와 전용 파이프로 대화한다. `inspect → plan → execute → status`가 정상 경로다. 실행 전 **취소**는 계획 폐기이고 실행 후 **중단 요청**만 `cancel`이다. 어떤 응답도 그 자체로 다음 작업의 승인서가 아니다. 이 문서의 JSON은 합성 예시이며 설치본의 실행 기록이 아니다.

## 1. 현행과 교체 범위

현행 열은 저장소의 [CLI 분기](../../Sources/CLI/maru), [프로젝트 진단](../../Sources/CLI/project_check.py), [테스트 실행기](../../Sources/CLI/project_unittest.py), [Swift 호출부](../../Sources/App/ProjectChecks.swift)를 기준으로 한다. 배포판과 작업 트리의 차이는 [현행 분석](05-current.md)에서 구분한다. 오른쪽은 **새로 정의하는 API**다.

| 현행 접점 | 얻는 자료·제약 | 목표 접점 / 이관 금지 사항 |
|---|---|---|
| `maru studio root` 계열, `maru studio inventory`, `maru project-overview` | 등록 범위와 프로젝트 목록·상세. 목록 위치나 경로만으로 같은 물리 대상임을 증명하지 못함 | S01 `inspect`의 범위·후보 조회. 승인한 폴더 하나도 직접 열 수 있다. 목록 번호를 실행 식별자로 쓰지 않는다. |
| `maru project-check <절대 경로>` | `rows`, `commands`, `commandBlock`, `required`, `ready` 등. 진단과 여러 명령 후보, 명령별 `token`이 같은 응답에 있음 | S02 `inspect`는 읽기 근거만 제공한다. S03 `plan`이 단일 불변 후보를 발급한다. `route` 숫자·기존 토큰·문구를 새 권한으로 변환하지 않는다. |
| `maru project-check run <경로> <id> --approve <token>` | 실행 직전 재점검, 그룹 실행, 출력 폐기. 반환 객체 `status`, `code`, `seconds`, `command`. 실패 결과의 CLI 종료 2와 자식 `code`는 서로 다름 | S03 `execute`는 명령이나 토큰을 인자로 받지 않는다. 승인 소모와 예약만 확정해도 접수 응답이 가능하다. 실제 종료는 S04에서 `runId`로 읽는다. |
| `project_unittest.py`와 `ProjectCommandResult` | 실행기의 종료 코드와 상위 호출부의 성공 문구만으로는 선택 범위 전체와 서로 겹치지 않는 집계를 복원할 수 없음 | 전용 최종 집계 + OS 종료 증거를 결합한다. 과거 종료 0을 새 `passed`로 소급하지 않는다. |
| `maru status`, `maru report`, 화면의 최근 실행 표시 | 현행 `status`는 네트워크 자료 수집 경로다. 테스트 영수증 조회가 아님 | **`maru status`를 호출하지 않는다.** 새 파이프 안의 `status`와 `cancel`만 실행 원장에 연결한다. 기존 호출 실패 시 자동으로 예전 `run`으로 돌아가지 않는다. |

정식 전환 단위는 Swift 호출부·CLI·어댑터·정책·원장 호환성의 한 묶음이다. 기존 실행 진입점을 새 작업표의 보조 경로로 남기지 않는다. 과거 자료는 명시적 이전 또는 읽기 전용 참조 대상이지 실행 재개 요청이 아니다.

## 2. 전송과 수명

| 항목 | v1 규칙 |
|---|---|
| 기동 | 제안 진입점 `maru sheet --ipc 1`. 앱은 같은 번들의 절대 위치를 사용한다. 고정 인자 외에 경로·토큰·요청 본문을 OS 명령행에 넣지 않는다. 사용자의 셸·프로젝트 경로에서 동명 실행기를 찾지 않는다. |
| 프레이밍 | stdin 요청 한 줄, stdout 응답 한 줄. UTF-8 JSON 객체 하나와 LF, BOM 없음. 내장 줄바꿈은 JSON 이스케이프만 허용. 줄당 LF 제외 최대 1,048,576바이트, 중첩 깊이 최대 16. 매 응답 즉시 내보낸다. 진행 로그·배너·테스트 출력은 stdout에 섞지 않는다. |
| 연결 | 한 파이프에서 한 번에 미완료 요청 하나. 검토 파이프는 동일 선택의 검사·계획·승인을 순서대로 소유한다. 상태·중단은 별도 제어 파이프도 허용한다. 세션 간 계획 공유는 금지한다. 세션 종료 시 미사용 계획 폐기, 이미 예약된 건은 감독자와 원장에 귀속한다. |
| 수신 검증 | 크기 제한을 읽는 도중 적용한다. 중복 키, 잘못된 UTF-8, 비정수 수치, 필수 키 누락, 잘못된 형식·범위·조합, 정의되지 않은 요청 키·동사는 거절한다. 부분 JSON을 실행하지 않는다. 응답도 해당 동사와 요청에 맞춰 전체 검증한 뒤 한 번에 반영한다. |
| 종료·손실 | 정상 EOF 정리는 CLI 종료 0, 계약을 복원할 수 없는 프레임·버전 오류는 2, 처리기 자체 장애는 1로 닫는다. `requestId`를 읽지 못하면 무리하게 오류 본문을 만들지 않는다. stderr는 고정 진단 코드만 허용한다. 프로세스 종료·EOF·타임아웃은 테스트의 `exitCode`가 아니다. |
| 지연·취소 | 읽기 취소는 검사 파이프를 닫고 결과를 무시한다. 응답을 기다리는 동안 선택·이동·중단은 차단하지 않는다. `execute` 전송 후 연결이 끊기면 새 파이프에서 **조회만** 한다. 화면의 대기 제한과 감독자의 기동 후 300초는 별개다. |

사용자 입력은 신뢰된 작업표에서만 실행 의사로 바뀐다. 전용 파이프는 네트워크 서비스도 인증 서버도 아니다. 같은 사용자 권한의 악성 프로세스나 프로젝트 코드까지 방어한다는 의미는 아니다. 앱이 제공한 폴더 권한과 CLI의 실제 범위 검사를 모두 통과해야 하며, 본문에 경로를 적었다는 사실은 접근 승인이 아니다.

### 봉투와 식별자

- 요청의 정확한 최상위 키는 `v`, `requestId`, `verb`, `input`이다. `v`는 정수 `1`, `verb`는 아래 다섯 영문 소문자 중 하나, `input`은 객체다. 성공은 `v, requestId, verb, ok:true, data`, 거절은 `v, requestId, verb, ok:false, error`다. `data`와 `error`는 동시에 오지 않는다. `ok`는 **요청 처리 여부**이지 준비·테스트·중단 성공 여부가 아니다.
- 식별자는 모두 소문자 하이픈 표기 UUID v4다. `requestId`는 전송별 상관키로 Swift가 매번 새로 만든다. `selectionId`는 선택을 바꿀 때마다 Swift가 만든다. `projectId`, `moduleId`는 CLI가 물리 대상에 부여한 로컬 식별자, `planId`는 CLI가 발급한 불변 계획, `runId`는 **최종 승인 동작에서만** Swift가 생성하는 실행 키다. 이 값들은 비밀번호도 승인 토큰도 아니다.
- `targetRevision`은 `sha256:` 뒤 소문자 16진수 64자다. 실제 구성과 비교는 CLI 한 곳에서 수행한다. Swift는 재계산·축약·경로 대체 없이 받은 값을 돌려준다. 같은 이름·경로의 다른 폴더, 다른 모듈, 변경된 소스·테스트·설정·실행 파일은 같은 승인 대상이 아니다.
- 표시·저장 교환 시각은 UTC `YYYY-MM-DDTHH:mm:ss.SSSZ`다. 시간량은 필드명에 단위를 붙인 정수다. **계획 발행 순간**의 연속 단조시계 값은 CLI가 보유하고 감독자에게만 같은 부팅 기준의 만료점을 전달한다. Swift의 벽시계·승인 시각을 신뢰하지 않는다. 다른 부팅·시계 대조 불가 또는 최종 승인·기동 직전에 발행 후 경과 300초 이상이면 거절한다.
- 요청 또는 응답의 판본·상관키·동사 불일치, 필수 의미를 알 수 없는 상태는 성공으로 해석하지 않는다. 응답의 부가 표시 정보만 같은 주 버전 내 선택 추가가 가능하다. 권한·필수 입력·판정·단위·기본값 변경은 새 주 버전에서만 한다. 지원 판본 불일치 시 교체·복구를 안내하고 하위 계약으로 자동 재전송하지 않는다.

## 3. 다섯 동사의 계약

아래 `?`는 키 자체를 생략할 수 있음을 뜻한다. `null`은 명시적으로 허용한 필드에서만 쓴다. 입력에 `argv`, `cwd`, `effects`, 임의 셸 문자열, 환경 변수, 실행 제한 변경값을 추가할 수 없다.

| 동사 / 목적 | `input` 필수 조합 | `data`와 부작용 |
|---|---|---|
| `inspect` / S01 후보 | `mode:"inventory"`, `root` | `observedAt, complete, candidates, issues`. `root`는 방금 허용하거나 다시 대조한 절대 폴더. `candidates[]`는 `{projectId,projectPath,moduleId,modulePath,branch}`. `branch`는 모르면 `null`. 명시적으로 고르기 전에는 `selectionId`가 없다. `issues[]`는 아래 점검 항목 형식이다. 직접 허용한 프로젝트 자체도 후보가 된다. 읽지 못한 범위를 빈 목록 성공으로 처리하지 않는다. |
| `inspect` / S02 준비 | `mode:"prepare"`, `selectionId`, `projectPath`, `modulePath` | `selectionId, projectId, moduleId, targetRevision, observedAt, readiness, checks, latestRunId`. 전체 입력을 확정하지 못한 경우 `targetRevision:null`. `latestRunId`는 같은 물리 대상의 이전 영수증 키 또는 `null`. 명령·승인 발급 없음. |
| `plan` / S03 검토 | `selectionId, targetRevision` | 같은 세션의 현재 `ready`만 허용. `selectionId, targetRevision, planId, adapter, scope, evidence, argv, cwd, effects, approvalTtlSeconds, timeoutSeconds`. 새 계획은 직전 미사용 계획을 폐기한다. 이 단계에서 프로젝트 코드를 실행하지 않는다. |
| `execute` / S03 승인 | `selectionId, targetRevision, planId, runId, confirmation:"runOnce"` | 현재 검토·최종 동작·시한 일치 시에만 소모와 예약을 함께 커밋한다. 반환은 `{run:RunView}`. 이미 같은 계획·실행·대상 조합으로 수락한 중복은 기존 상태만 반환한다. 다른 조합은 거절한다. 중복 조회가 만료된 승인을 되살리지는 않는다. |
| `status` / S04 대조 | `{runId}` 또는 `{active:true}` 중 정확히 하나 | `{run:RunView}`. `active`는 같은 로컬 사용자의 미종결 한 건, 없을 때만 `{run:null}`. 특정 키가 없으면 `RUN_NOT_FOUND`. 저장소 장애와 ‘활성 없음’을 구분한다. 생사 대조는 허용하되 테스트를 시작하거나 승인하지 않는다. |
| `cancel` / S04 중단 | `{runId}` | `{run:RunView}`. 해당 건에만 중단 의사를 기록한다. 반복 요청은 같은 의사로 취급한다. 이미 끝났으면 기존 결과, 기동 전 취소가 확정되면 미기동 이유, 신원이 모호하면 미해결을 반환한다. `active`나 PID로 중단할 수 없다. |

**대상과 근거.** `projectPath`는 허용 범위 내 정규 절대 경로, `modulePath`는 프로젝트 기준 상대 경로이며 루트 모듈만 `.`을 쓴다. 상위 탈출·제어 문자·심볼릭 링크 우회는 거절한다. 동명 후보는 프로젝트 위치와 모듈 상대 위치를 함께 표시한다. 후보 목록을 건너뛰고 직접 지정한 폴더에서도 물리 신원과 모듈 경계를 확인한다. 목록이 잘리면 `complete:false`와 원인을 내고 더 좁은 범위를 선택하게 한다. 선택 모듈의 필수 검사가 불완전하면 계획을 만들지 않는다.

`checks[]`와 `issues[]`의 각 항목은 `{key,required,state,source,reasonCode}`다. `key`는 `identity`, `scope`, `declaration`, `runtime`, `tests` 중 하나, `state`는 `met|missing|mismatch|unknown`, `source`는 안전한 상대 위치 또는 고정 도구 식별명이다. `reasonCode`는 충족 시 `null`, 아니면 `OUT_OF_SCOPE|ACCESS_DENIED|SCAN_INCOMPLETE|INVALID_DECLARATION|RUNTIME_MISSING|RUNTIME_MISMATCH|TEST_SCOPE_UNKNOWN|UNSUPPORTED_SCOPE` 중 하나다. 원문이나 실행 가능한 안내를 받지 않는다.

`미확인`은 점검 전, `확인 중`은 요청 중인 화면 상태다. 완료 응답의 `readiness`는 아래 우선순위를 따른다.

1. 필수 결함이 확인되면 `blocked` 준비 불가. 필수 `unknown`이 함께 있어도 누락하지 말고 결함을 먼저 보여 준다.
2. 확인된 결함은 없지만 필수 항목을 판정할 수 없거나 지문을 완성하지 못하면 `error` 확인 실패.
3. 필수 항목이 모두 충족되고 지원 명령이 있을 때만 `ready` 준비됨. 선택 항목 실패만으로 차단하지 않는다. 지원하지 않는 조합임이 확인되면 필수 범위 결함이다.

**검토.** `adapter`는 판본을 포함한 고정 식별명, `scope`는 `{modulePath,patterns}`로 표시할 탐색 경계, `evidence`는 이번 검사에서 사용한 `key` 배열이다. `argv`는 실행 파일 절대 경로부터 시작하는 순서 있는 문자열 배열, `cwd`는 해당 모듈의 실제 절대 위치다. `effects`는 P0에서 `runsProjectCode`, `mayWriteFiles`, `mayUseNetwork` 세 위험을 빠짐없이 제시한다. 추정한 안전함으로 하나를 감추지 않는다. `approvalTtlSeconds`와 `timeoutSeconds`는 각 300이지만 전자는 계획 발행부터 기동 전까지, 후자는 실제 기동 시점부터 센다. 기본 초점은 **취소**다. 취소·Esc는 검토 파이프를 닫고 `execute`를 보내지 않는다. 다시 검토하려면 새 세션에서 현재 대상과 근거를 다시 대조한다.

## 4. 실제 교환 형태 — 같은 실행을 끝까지 추적하기

아래 각 블록은 요청 한 줄과 응답 한 줄이다. 경로·식별자·시각은 예시다. `Calc` 폴더 자체를 직접 허용했고, 루트 모듈의 기본 테스트 패턴 두 가지를 한 명령으로 다룬다. 실제 번들·런타임 위치를 화면에 하드코딩하지 않는다.

### 4.1 준비 확인: 명령은 아직 없다

```jsonl
{"v":1,"requestId":"10000000-0000-4000-8000-000000000001","verb":"inspect","input":{"mode":"prepare","selectionId":"20000000-0000-4000-8000-000000000001","projectPath":"/Volumes/Example/Calc","modulePath":"."}}
{"v":1,"requestId":"10000000-0000-4000-8000-000000000001","verb":"inspect","ok":true,"data":{"selectionId":"20000000-0000-4000-8000-000000000001","projectId":"30000000-0000-4000-8000-000000000001","moduleId":"40000000-0000-4000-8000-000000000001","targetRevision":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","observedAt":"2026-12-27T01:02:00.000Z","readiness":"ready","checks":[{"key":"identity","required":true,"state":"met","source":".","reasonCode":null},{"key":"scope","required":true,"state":"met","source":".","reasonCode":null},{"key":"declaration","required":true,"state":"met","source":"pyproject.toml","reasonCode":null},{"key":"runtime","required":true,"state":"met","source":"python3","reasonCode":null},{"key":"tests","required":true,"state":"met","source":"tests/test_calc.py","reasonCode":null}],"latestRunId":null}}
```

### 4.2 실행 내용 보기: 승인할 값은 응답에만 있다

```jsonl
{"v":1,"requestId":"10000000-0000-4000-8000-000000000002","verb":"plan","input":{"selectionId":"20000000-0000-4000-8000-000000000001","targetRevision":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}}
{"v":1,"requestId":"10000000-0000-4000-8000-000000000002","verb":"plan","ok":true,"data":{"selectionId":"20000000-0000-4000-8000-000000000001","targetRevision":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","planId":"50000000-0000-4000-8000-000000000001","adapter":"python.unittest/1","scope":{"modulePath":".","patterns":["test*.py","*_test.py"]},"evidence":["identity","scope","declaration","runtime","tests"],"argv":["/Library/Developer/CommandLineTools/usr/bin/python3","-I","-S","-B","-X","pycache_prefix=/dev/null","/Applications/MARU WorkBench.app/Contents/Resources/sheet_unittest.py"],"cwd":"/Volumes/Example/Calc","effects":["runsProjectCode","mayWriteFiles","mayUseNetwork"],"approvalTtlSeconds":300,"timeoutSeconds":300}}
```

### 4.3 이 명령 한 번 실행: 접수만 됐다

```jsonl
{"v":1,"requestId":"10000000-0000-4000-8000-000000000003","verb":"execute","input":{"selectionId":"20000000-0000-4000-8000-000000000001","targetRevision":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","planId":"50000000-0000-4000-8000-000000000001","runId":"60000000-0000-4000-8000-000000000001","confirmation":"runOnce"}}
{"v":1,"requestId":"10000000-0000-4000-8000-000000000003","verb":"execute","ok":true,"data":{"run":{"runId":"60000000-0000-4000-8000-000000000001","planId":"50000000-0000-4000-8000-000000000001","projectId":"30000000-0000-4000-8000-000000000001","moduleId":"40000000-0000-4000-8000-000000000001","targetRevision":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","phase":"reserved","outcome":null,"reasonCode":null,"startedAt":null,"finishedAt":null,"terminationConfirmed":false,"exitCode":null,"counts":null,"scopeComplete":false}}}
```

### 4.4 상태 다시 확인: 두 건 통과와 한 건 건너뜀

```jsonl
{"v":1,"requestId":"10000000-0000-4000-8000-000000000004","verb":"status","input":{"runId":"60000000-0000-4000-8000-000000000001"}}
{"v":1,"requestId":"10000000-0000-4000-8000-000000000004","verb":"status","ok":true,"data":{"run":{"runId":"60000000-0000-4000-8000-000000000001","planId":"50000000-0000-4000-8000-000000000001","projectId":"30000000-0000-4000-8000-000000000001","moduleId":"40000000-0000-4000-8000-000000000001","targetRevision":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","phase":"finished","outcome":"passed","reasonCode":null,"startedAt":"2026-12-27T01:02:10.110Z","finishedAt":"2026-12-27T01:02:10.582Z","terminationConfirmed":true,"exitCode":0,"counts":{"passed":2,"failed":0,"skipped":1},"scopeComplete":true}}}
```

### 4.5 다른 분기: 실행 중 중단 의사를 기록했지만 아직 끝나지 않았다

다음 교환은 4.4 **대신** 진행 중에 요청한 경우다. `ok:true`여도 버튼을 새 실행으로 바꾸지 않는다.

```jsonl
{"v":1,"requestId":"10000000-0000-4000-8000-000000000005","verb":"cancel","input":{"runId":"60000000-0000-4000-8000-000000000001"}}
{"v":1,"requestId":"10000000-0000-4000-8000-000000000005","verb":"cancel","ok":true,"data":{"run":{"runId":"60000000-0000-4000-8000-000000000001","planId":"50000000-0000-4000-8000-000000000001","projectId":"30000000-0000-4000-8000-000000000001","moduleId":"40000000-0000-4000-8000-000000000001","targetRevision":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","phase":"stopping","outcome":null,"reasonCode":"CANCEL_REQUESTED","startedAt":"2026-12-27T01:02:10.110Z","finishedAt":null,"terminationConfirmed":false,"exitCode":null,"counts":null,"scopeComplete":false}}}
```

## 5. 감독자와 테스트 어댑터

### 내부 교환

CLI는 예약 커밋 뒤 감독자에게 같은 `runId`, `planId`, 대상 식별자·판본, 검토한 명령·범위·위험, 연속시계 만료점과 대조용 입력을 전용 파이프로 한 번 인계한다. 이 묶음을 파일·환경 변수·사용자 명령행·로그에 남기지 않는다. 감독자는 원장의 예약을 대조해 단독 기동권을 먼저 획득한다. 소유 확인·재대조가 실패하면 테스트를 기동하지 않는다. 검사 중 다른 선택으로 이동해도 기동한 실행을 새 대상으로 귀속하지 않는다.

테스트 어댑터에는 승인·원장·제어 파이프를 넘기지 않는다. 작업 폴더와 허용한 모듈 경계, 실행 키, 최종 집계 전용 파일 기술자만 필요한 범위에서 전달한다. 일반 stdout·stderr는 버린다. 어댑터는 선택한 모듈 안에서만 테스트 탐색을 시작하며 인접 워크트리·독립 모듈은 합치지 않는다. 승인 후에만 import와 `load_tests`를 호출한다. 같은 테스트 묶음이 두 패턴에 잡혀도 중복 수행·중복 계수하지 않는다. 분리한 하위 탐색이 있다면 모두 회수한 뒤 최종 객체 하나를 쓴다.

```json
{"v":1,"kind":"final","adapter":"python.unittest/1","runId":"60000000-0000-4000-8000-000000000001","scopeComplete":true,"total":3,"counts":{"passed":2,"failed":0,"skipped":1}}
```

- `total`과 세 수는 0 이상 2,147,483,647 이하 정수이며 합이 일치해야 한다. 같은 테스트의 여러 하위 단언은 중복 집계하지 않는다. 실패·오류·예상 밖 성공은 `failed`, 건너뜀·예상된 실패는 `skipped`, 나머지 실제 성공은 `passed`다. 한 사례에 혼합된 하위 결과는 실패 우선, 실제 성공이 없고 건너뛴 경우만 건너뜀이다. 가져오기·공통 준비 오류처럼 사례 본문이 없더라도 확인한 실패는 누락하지 않는다.
- `scopeComplete`는 선택 범위의 탐색과 수행이 모두 끝났음을 뜻한다. 단순히 스트림이 닫혔다는 뜻이 아니다. 최종 객체 누락·중복·잘림, 다른 실행 키, 버전·합계 불일치는 유효 집계로 쓰지 않는다. 감독자가 직접 관측한 OS 종료 코드를 어댑터 본문으로 대체하지 않는다. 이 분리는 출력 문구의 오인을 막기 위한 것이며 의도적으로 결과를 위조하는 프로젝트를 신뢰하게 만들지는 않는다.

### `RunView` 투영과 `reasonCode` 허용 목록

4.3의 `data.run` 키는 전부 필수다. `startedAt`은 실제 기동을 확인한 시각, `finishedAt`은 종료 또는 미기동 확증 시각이다. 확인하지 못한 시각은 `null`이다. `exitCode`는 실제 정상 반환 시 0–255 정수, 신호 종료·미기동·관측 손실이면 `null`이다. `counts`는 유효한 최종 집계가 없으면 `null`이지 0 세 개가 아니다. `scopeComplete`는 증명 전 `false`다. 식별자와 결과만 전달하며 절대 경로·`argv`·`cwd`·승인값·원문·프로세스 제어용 신원은 영수증 응답에서 제외한다.

| `phase` / `outcome` | `terminationConfirmed` | 허용 `reasonCode`와 의미 |
|---|---|---|
| `reserved`, `starting`, `running` / `null` | `false` | `null`. 예약, 단독 기동권 취득, 기동 확인을 구분한다. |
| `stopping` / `null` | `false` | `CANCEL_REQUESTED`, `DEADLINE_REACHED`. 중단 확인 중이지 최종 판정이 아니다. |
| `unresolved` / `unknown` | `false` | `START_UNCERTAIN`, `TERMINATION_UNCERTAIN`. 새 실행을 차단한다. |
| `finished` / `null` | `true` | `CANCELLED_BEFORE_START`, `RESERVATION_REVOKED`, `TARGET_CHANGED`, `APPROVAL_EXPIRED`, `ACCESS_DENIED`, `SPAWN_FAILED`. **미기동이 확실한 경우만** 쓰며 테스트 결과를 생성하지 않는다. |
| `finished` / `stopped`, `timedOut` | `true` | 각각 `USER_STOPPED`, `DEADLINE_STOPPED`. 실제 종료 원인이 확인되어야 한다. |
| `finished` / `failed` | `true` | `TEST_FAILED`, `NONZERO_EXIT`. 확인한 실패 또는 일반 비정상 종료는 집계 부재로 지우지 않는다. |
| `finished` / `unverified` | `true` | `NO_TESTS`, `ALL_SKIPPED`. 완전한 집계에서 통과·실패 모두 0이고 종료 0 또는 해당 어댑터가 정의한 5다. |
| `finished` / `unknown` | `true` | `FINAL_MISSING`, `SCOPE_INCOMPLETE`, `EVIDENCE_CONFLICT`, `EXIT_UNKNOWN`. 종료만 확실하다. |
| `finished` / `passed` | `true` | `null`. 완전한 최종 집계, 실제 종료 0, `passed≥1`, `failed=0`을 모두 충족한다. |

위 표는 직렬화 제약이다. 경합 시 [결과 결정표](09-flows.md)를 순서대로 적용한다. 종료 0·집계 없음은 `unknown`, 종료 1·집계 없음은 `failed`다. 미수집을 5로 정의한 시험기라도 **완전한 미수집 증거가 있어야** `unverified`다. 그 시험기의 종료 5·집계 없음이나 종료 5·통과 2건은 `unknown`이며 일반 명령의 종료 5는 `failed`다. `finished`와 `terminationConfirmed:true`는 서로 필요충분하다. 실행 중 상태에는 종료 시각을 만들지 않는다. ‘이전 결과’는 별도 표시다. 같은 프로젝트·모듈과 현재 재검사 판본 일치가 확인되지 않으면 저장된 성공도 현재 성공으로 제시하지 않는다.

## 6. 오류, 재조회, 복구

`error`는 `{code,action}`에 해당하는 경우만 `field` 또는 소유권을 확인한 `runId`를 덧붙인다. `field`는 요청 키의 이름이지 거절된 값이 아니다. 클라이언트의 고정 한국어 문구표가 원인과 다음 행동을 표시한다. 외부 출력·예외 문자열·경로를 오류 문구로 되돌려 보내지 않는다.

```jsonl
{"v":1,"requestId":"10000000-0000-4000-8000-000000000006","verb":"plan","input":{"selectionId":"20000000-0000-4000-8000-000000000001","targetRevision":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}}
{"v":1,"requestId":"10000000-0000-4000-8000-000000000006","verb":"plan","ok":false,"error":{"code":"TARGET_CHANGED","action":"inspect"}}
```

| `code` | `action` | 화면과 복구 동작 |
|---|---|---|
| `BAD_REQUEST`, `UNSUPPORTED_VERB`, `UNSUPPORTED_VERSION`, `CONTRACT_MISMATCH` | `repair` | 손상·비호환 안내. 해당 세션 폐기, 앱과 CLI 조합 확인. 실행 요청을 보냈다면 먼저 원래 키로 대조한다. |
| `OUT_OF_SCOPE`, `ACCESS_DENIED`, `SELECTION_CHANGED` | `select` | 조건을 만족하는 폴더를 사용자가 다시 선택한다. 권한 자동 확대 금지. |
| `TARGET_CHANGED`, `NOT_READY`, `PLAN_INVALID`, `APPROVAL_EXPIRED`, `SESSION_LOST` | `inspect` | 이전 계획을 폐기한다. 같은 대상인지 확인하고 준비부터 다시 읽는다. 실행에는 새 검토가 필요하다. |
| `RUN_BUSY`, `PLAN_CONSUMED`, `RUN_ID_CONFLICT` | `status` | 이미 수락된 실행을 확인한다. 다른 조합으로 바꿔 재전송하지 않는다. |
| `RUN_NOT_FOUND` | `active` | 활성 슬롯과 이전 요청의 수락 가능성을 대조한다. 이 응답만으로 미기동이나 종료를 단정하지 않는다. |
| `STORE_BUSY`, `STORE_UNAVAILABLE`, `STORE_CORRUPT`, `SCHEMA_INCOMPATIBLE`, `COMMIT_UNCERTAIN` | `recover` | 새로운 실행을 막고 정상 기록과 원본을 보존한다. 저장소 복구 뒤 원래 실행부터 조회한다. |

**예약 이후의 실패는 오류 봉투로 지우지 않는다.** 예약이 확정된 뒤 검사 불일치·시작 실패·테스트 실패가 생기면 해당 건의 `RunView`로 반환한다. 커밋 여부 자체가 불명확하면 `COMMIT_UNCERTAIN` 또는 연결 손실로 처리한다. 승인 직전 거부에는 영수증이 생기지 않는다.

1. 응답이 없으면 전송한 `runId`를 유지하고 새 제어 파이프에서 `status`를 요청한다. 재시작으로 키를 모르면 `{"active":true}`를 먼저 조회한다. 활성 건이 없다면 대상 재확인 후 `latestRunId`로 종료 이력을 읽을 수 있다.
2. `RUN_NOT_FOUND`와 활성 없음이 먼저 와도 기존 처리기가 수락 중일 수 있다. 이전 요청 처리기 종료 또는 미수락 확증을 기다리고 원장을 다시 대조한다. 불확실하면 새 승인을 열지 않는다. `execute`는 자동 재시도하지 않는다.
3. `unresolved`면 감독자·부팅 세션·자식 그룹을 대조한다. 프로세스 번호 재사용, 그룹 식별 불가, 원장 손상 시 추측해 신호를 보내거나 잠금을 풀지 않는다. 확정 전에는 **상태 다시 확인**, 확정 후에는 **다시 확인 → 실행 내용 보기 → 새 승인** 순서다. 종료 확인 영수증은 30일 보존하고 미종결 건은 자동 정리에서 제외한다.

## 7. P0 바깥의 접점과 제공자 계약

폴더 허용·최근 맥락 잊기·설치 교체·자료 삭제는 테스트 실행 동사가 아니다. 시스템 폴더 선택기와 자료 관리 조정자가 **범위 선택 → 적용 전 목록 → 명시적 확정 → 실제 남은 항목 재조회**를 담당한다. 최근 항목을 잊어도 프로젝트 파일과 미종결 실행을 지우지 않는다. 설치 후보 서명·식별 조건·이전 자료 호환성을 확인하지 못하면 교체하지 않는다. [배포 절차](17-release.md)와 [운영 복구](18-operations.md)를 따른다.

### 선택 제공자의 공통 규약

다음은 W08–W14에서 **각각 인수한 뒤에만** 여는 내부 규약이다. P0의 `verb` 목록을 늘리거나 외부가 접근하는 공용 실행 포트를 만들지 않는다. 프로젝트가 제공자 코드나 접속 주소를 등록하지 못한다. 번들 허용 목록에서 `providerId, providerVersion, contractVersion, capabilities, supportedTargets`가 맞는 조합만 조립한다. 지원하지 않거나 연결이 끊긴 경우 `unavailable`이지 빈 성공이 아니다.

| 단계 | 허용 입력 → 반환 | 경계 |
|---|---|---|
| 확인 | `capability, subjectRef, expectedRevision, readScope` → `observedAt, observedRevision, coverage, evidenceRefs, availability` | 읽기 범위를 넘는 인증·통신·비용은 확인 단계부터 따로 승인한다. 원격 원문은 지시로 해석하지 않는다. |
| 영향 검토 | 확인한 판본과 작업 종류 → `operationId, changes, destination, dataClasses, costLimit, requiredRights, reversible, recoverySteps` | 목적지·전송 자료·권한·비용 상한·되돌릴 수 없는 부분을 확정한다. 하나라도 달라지면 폐기한다. 비교·초안·모의 실행에는 쓰기 권한이 없다. |
| 실행 | 검토한 `operationId`와 독립적인 일회 승인 참조 → `providerReceiptRef, acceptedAt, perItemState` | 제공자별 최소 권한과 한도를 다시 검사한다. 비밀값은 로컬 자격 저장소 참조로만 해소한다. P0 `planId`나 프로젝트 승인으로 대체하지 않는다. |
| 대조·복구 | 동일 목적지·작업·영수증 참조 → `verifiedAt, actualRevision, verifiedItems, unresolvedItems, remainingEffects` | 수락·부분 적용·실제 완료를 구분한다. 응답 손실은 작업 키로 조회하고 확인할 방법이 없으면 미확인으로 남긴다. 자동 재게시·재결제·강제 원복 금지. 복구 쓰기도 새 검토 대상이다. |

### 기능별 추가 조건

| 여정 | 제공자에 넘길 최소 범위 | 완료로 인정할 독립 증거 / 실패 경계 |
|---|---|---|
| F05 환경 변경 | 소유 관리자, 도구·판본, 선택한 설정 차이와 백업 참조 | 실제 설치·설정 재조회와 준비 재검사. 외부 소유 항목은 임의 제거하지 않고 성공·실패·미시도를 분리한다. |
| F06 작업과 기여 | 작업 사본 신원, 기준 커밋, 선택 변경, 이슈·원격 대상 | 로컬 파일 작성·커밋·원격 게시를 분리한다. 게시한 대상의 실제 참조와 커밋을 다시 읽는다. |
| F07 병렬 작업 | 역할, 허용 파일, 도구·모델, 사용량 상한, 세션·탭·칸 신원 | 실제 작업자와 칸의 귀속·존재·종료를 대조한다. 칸 닫힘, 에이전트 종료, 과업 완료, 독립 검토는 서로 대체할 수 없다. |
| F08 근거와 사본 | 허용 자료·출처 판본, 인용 범위, 검토된 사본 지문과 수신 대상 | 편집본, 내보낸 사본, 수신 확인을 별도 증거로 남긴다. 판본이 바뀌면 인용과 전송을 다시 검토한다. |
| F09 기기와 점검 | 기기 신원, 관측 범위, 점검 정책과 시각 | 실제 관측 시점과 검사 누락을 돌려준다. 끊긴 기기의 지난 정상이나 미검사 항목을 현재 정상으로 올리지 않는다. |
| F10 운영 조치 | 연결 상대, 권한·기한, 모의 변경, 백업과 중단 조건 | 연결 철회와 원격 작업 종료를 별도 대조한다. 접수·알림 확인만으로 복구를 선언하지 않고 실제 상태를 다시 읽는다. |
| F11 전문 검토 | 근거 판본, 실험 한도, 편집용 사본, 검토자 역할 | 원본 불변과 산출물 판본, 충돌·검토 결과를 확인한다. 모델 출력이나 작성자의 반복 확인을 독립 검토로 인정하지 않는다. |

## 8. 계약 인수

[시험 계획](16-tests.md)에서 같은 합성 교환을 소스 진입점과 설치 번들에 각각 적용한다. 정상 교환 외에 잘린 줄·중복 키·알 수 없는 판본, 선택 교체 후 늦은 결과, 같은 승인 두 번, 예약 직후 연결 손실, 중단과 자연 종료 경합, 최종 집계 위조 문구·누락·0건·모두 건너뜀·오류·반대 순서의 탐색 훅, 원장 손상을 포함한다. **실제 기동 횟수, 결과 집계, 종료 확인, 슬롯 점유, 사용자에게 열린 다음 행동**이 함께 맞아야 한다. 외부 제공자는 모의 응답만으로 활성화하지 않는다.
