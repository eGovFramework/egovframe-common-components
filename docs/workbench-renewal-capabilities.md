# 에이전트가 쓸 수 있는 MCP 도구와 스킬

[리뉴얼 계획](workbench-renewal-plan.md) · 11.14.4 기준 현황과 설계안. 아래는 **특정 세션, 특정 Mac, 저장소 선언**을 구분한 목록이다. 숫자를 서로 더해 설치 수로 쓰지 않는다. 도구 호출이나 새 서버 기동 없이 확인했다.

## 1. 실제 목록에서 출발하기

### 현재 OMP 세션에서 노출된 도구 15개

`o2ctl mcp list`와 서버별 `o2ctl mcp status`에 연결된 stdio 서버 3개다. 표의 접두사와 도구명을 이어 붙이면 OMP에서 보인 전체 이름이다. 서버가 연결됐다는 사실은 각 도구의 실행 성공이나 자료 접근 권한을 뜻하지 않는다.

| 서버 · 접두사 | 확인한 도구명 | 상세 화면에서 강조할 점 |
|---|---|---|
| codegraph · `mcp__` | `codegraph_explore` | 대상 프로젝트와 색인 유무. 색인을 자동 생성하지 않는다. |
| context-mode · `mcp__context_mode_` | `ctx_batch`, `ctx_doctor`, `ctx_execute`, `ctx_index`, `ctx_purge`, `ctx_resume`, `ctx_search`, `ctx_stats`, `ctx_upgrade` | 실행·색인·삭제·업데이트는 조회와 분리한다. `ctx_execute`는 임의 코드 실행 능력으로 분류한다. |
| qmd · `mcp__qmd_` | `get`, `metadata`, `multi_get`, `query`, `status` | 검색 가능한 컬렉션과 공개 범위를 표시한다. 로컬 색인이어도 모델에 보내면 전송이다. |

같은 Mac에서 **WorkBench 루트**의 `codex mcp list --json` 중 이름과 활성 플래그만 확인했다. 설정상 활성은 `codegraph`, `context-mode`, `cua_repl`, `node_repl`, `qmd`, 비활성은 `codex_app`이었다. 이 목록은 핸드셰이크 결과가 아니다. 일반 OMP, Herdr의 관리형 OMP, 스프린트 협업 세션도 별개다. 특히 `Sources/CLI/herdr_spaces.py`의 관리형 OMP는 자동 스킬 탐색과 일반 MCP 로딩을 제한한다. 에이전트에 보인 이름을 근거로 다른 세션에 권한을 복사하지 않는다.

### 공통 구성: chezmoi-dotfiles `04e0477`

`.chezmoidata/mcp.yaml`의 11개 선언. `.chezmoitemplates/mcp-servers.json`과 `.chezmoiscripts/run_onchange_after_70-mcp.sh.tmpl`의 대상별 조건을 함께 읽는다. 템플릿 실행 없이 확인할 수 없는 값은 ‘조건 미확인’이다.

| 서버 | 역할 | 구분할 조건 |
|---|---|---|
| `codegraph` | 코드 그래프 | 프로젝트별 색인 |
| `github` | Issue·PR·Actions | `gh` 계정 및 저장소별 권한. 읽기와 쓰기 구분 |
| `context7` | 라이브러리 문서 | Claude는 플러그인과 중복 제외 |
| `playwright` | 브라우저 테스트 | 격리 프로필 기본, 외부 URL 별도 승인 |
| `chrome-devtools` | 콘솔·네트워크·성능 | 실제 브라우저에 접근할 수 있음 |
| `memory` | 공유 지식 그래프 | 에이전트 간 자료 공유 위험. Vault와 별개 |
| `fetch` | 웹 읽기 | Claude·Codex·VS Code는 내장 기능 때문에 제외 |
| `kordoc` | HWP·HWPX·PDF 읽기 | 로컬 문서 범위와 출력 전송 확인 |
| `korean-law` | 법령·판례·행정규칙 | 기본 비활성, 자격 요건 확인 후 선택 |
| `naver-search` | 검색·트렌드 | 기본 비활성, 외부 질의 주의 |
| `korea-stock` | 공시·재무·시세 | 기본 비활성, 기준일과 원자료 확인 |

### 작업용 구성: agent-workbench `7081a43`

`mcp/servers.json`의 8개 프로필. `scripts/mcp_tools.py`의 버전·체크섬·모드·요구사항 처리와 `README.md`의 노출 범위를 대조했다. 아래 도구 수는 **해당 문서의 버전 기준**이며 이 Mac에서 실행해 센 수가 아니다. `headless`는 GUI 없이 실행한다는 뜻이지 읽기 전용이 아니다.

| 서버 | 기본 / 선택 | 도구 수 · 용도 |
|---|---|---|
| `hwp` | readonly | 3 · `read_hwp`, `read_hwp_text`, `read_hwp_tables`. 로컬 게이트웨이에서 허용한 것만 |
| `kicad` | readonly / write, manufacturing | 24 · 회로·PCB 검토, 제조 출력은 별도 승인 |
| `blender` | safe / full | 9 · 실행 중인 Blender에 연결. 실제 작업물과 격리 |
| `figcraft` | headless / app | 18 · UI·프로토타입 |
| `vectorcraft` | headless / app | 32 · 벡터·도형 |
| `photocraft` | headless / app | 25 · 이미지·레이어 |
| `cadcraft` | headless / app | 12 · 도면. 쓰기 제한만으로 읽기까지 격리됐다고 표시하지 않음 |
| `effectcraft` | headless / app | 27 · 모션·합성 |

별도 연결로 `tasks/_templates/brief/mcp_server.py`에 `search_places`, `get_weather`, `get_daily_briefing`, `list_news_feeds`가 선언돼 있다. `rea`는 해당 저장소 README의 프로젝트 한정 선택 서버다. 둘 다 공통 목록에 자동 등록하지 않는다. 활성 작업의 `.mcp.json`은 생성 결과이고 원본 레지스트리가 아니다. 다른 작업의 설정을 덮어쓰지 않는다.

### 스킬: 이름과 출처별로 찾기

| 확인 위치 | 실제 `SKILL.md` 이름 또는 선언 | 노출 방식 |
|---|---|---|
| WorkBench `.agents/skills/` | `speckit-constitution`, `speckit-specify`, `speckit-clarify`, `speckit-plan`, `speckit-tasks`, `speckit-analyze`, `speckit-checklist`, `speckit-implement`, `speckit-converge` | 프로젝트 9개. 요구사항·계획·검증·구현 단계에서 관련 스킬 제안 |
| agent-workbench `.agents/skills/` | `reverse-engineer-anything` | `.claude/skills/` 링크와 실제 파일이 같으면 1건, 사용 경로 2곳 |
| Codex 사용자 스킬의 `.system/` | `create-statusline`, `imagegen`, `match-settings-to-the-task`, `openai-docs`, `review-agent`, `skill-creator`, `skill-installer` | 시스템 제공 7개. 앱에서 삭제하지 않음 |
| chezmoi `.chezmoiscripts/run_onchange_after_20-install-orca-skills.sh.tmpl` | `orca-cli`, `orchestration`, `computer-use` | 설치 스크립트의 선택 대상. 설치·활성 확인 전에는 후보 |

이는 확인한 루트의 스냅샷이다. 플러그인 내장, 다른 워크트리, 원격 호스트, 개인 작업 폴더의 전체 목록을 추정하지 않는다.

## 2. 제품 화면

**LLM 환경 → 로컬 LLM 또는 원격 LLM → 에이전트 → 도구와 스킬**. 양쪽이 같은 목록과 선택 상태를 공유하되 실효 권한은 대상마다 재계산한다. 주 필터는 `현재 프로젝트 / 워크트리 / 세션 / 에이전트 / 모델 / 실제 실행 기기`. 원격 모델이 이 Mac의 도구를 호출하는 경우 ‘모델: 원격 · 실행: 이 Mac’을 둘 다 표시한다. 개발도구에서 검색한 MCP는 이 화면으로 연결한다.

- **서버**: 출처, 설정 소유자, 적용 범위, 전송 방식, 버전, 기본 모드, 마지막 확인 시간, 도구 수, 비활성 이유. `설정에만 있음`, `실행 파일 없음`, `승인 필요`, `연결됨`, `목록 일부`, `지원 안 함`, `제한됨`, `오프라인`을 구분한다. 연결 안 된 서버의 도구 수는 0이 아니라 미확인이다.
- **도구**: 이름·설명·입력 항목·출력 형태·파일 범위·외부 전송·변경 가능성·허용 에이전트·마지막 확인 버전. `문서 읽기`, `워크트리 쓰기`, `네트워크`, `임의 실행`, `삭제`, `미분류` 태그와 차단 이유를 검색한다. 최근 변경된 도구와 새 권한을 상단에 분리한다.
- **스킬**: 설명, 지원 클라이언트, 출처와 판본, 필수 패키지 및 MCP, 의존성 누락, 포함 스크립트, 충돌과 실제 선택 경로. 상세 보기 전에는 본문을 불러오지 않는다. 스킬에 적힌 `allowed-tools`는 호출 승인으로 취급하지 않는다.
- **비교**: 예를 들어 ‘일반 OMP에는 qmd가 있는데 이 Herdr 세션에는 왜 없나?’에 대해 발견 경로 → 시작 옵션 → 연결 상태 → 모델·자료 정책 순으로 최초 차단 지점과 해결 경로를 표시한다. 알 수 없는 경우 추측하지 않는다.

## 3. 수집·권한·복구 계약

1. **수동 탐색이 기본**. 앱 열기만으로 `npx`, `uvx`, 템플릿, MCP 서버, 웹 요청, 스킬 스크립트를 실행하지 않는다. 연결된 저장소의 허용 파일과 선택한 프로젝트 루트만 읽는다. YAML은 안전 파서로 크기·깊이·별칭 수를 제한한다. 외부 경로 링크, 순환, 잘린 파일은 이유와 함께 제외한다. 실제 경로와 파일 ID로 별칭을 접고, 이름이 같아도 출처와 내용이 다르면 비교한다.
2. **관찰과 실행 분리**. 클라이언트가 이미 제공하는 메타데이터를 우선한다. 별도 확인은 실행 파일·버전·대상·네트워크·자료 범위를 사전 표시하고 승인 후에만 한다. MCP는 지원 버전 협상 → `initialize` → `notifications/initialized` → 도구 기능이 있을 때만 `tools/list`의 `nextCursor`를 끝까지 읽는다. 반복 커서, 제한 초과, 거부, 취소 시 부분 결과로 남긴다. `notifications/tools/list_changed`가 오면 승인 대상 판본을 무효화한다. 확인을 위해 `tools/call`을 호출하지 않는다. 앱이 연 프로세스만 종료한다.
3. **식별자와 차이**. 서버 키는 기기·클라이언트·범위 ID·구성 원본 ID·서버명, 도구 키는 서버 키와 원래 이름, 스킬 키는 범위 ID와 정규화한 상대 위치다. 별도로 안전한 메타데이터와 입력 스키마의 판본을 관리한다. 인증과 범위가 바뀌면 이전 목록을 다른 사용자에게 재사용하지 않는다. 서버 응답과 설명은 신뢰하지 않으며 표시용 텍스트만 남긴다. 인자 원문·환경값·토큰·실제 호출 내용·사용자 경로를 진단 내보내기에 넣지 않는다.
4. **실효 권한**은 프로젝트·세션·제공자·모델·도구·문서 정책의 교집합이다. `readOnlyHint` 하나만으로 안전하다고 판단하지 않는다. 모델 전환, 스키마 변경, 작업 폴더 이동 시 다시 검사한다. 공개 전용 모델은 사설 문서 검색·스크린샷·공유 메모리에 접근할 수 없다. 제어 불가능한 클라이언트는 ‘표시만 가능’으로 명시한다.
5. **연결 변경은 후순위**. 최초 버전은 읽기·비교·원본 열기만 제공한다. 이후 관리 주체가 명확할 때만 변경 전후 차이 → 승인 → 해당 주체의 명령 → 재조회 → 실패 시 소유 항목만 복원한다. 공통 설정은 chezmoi, 작업 설정은 agent-workbench, 세션 한정은 해당 클라이언트가 책임진다. 원본과 생성본을 동시에 수정하지 않는다.

## 4. 인수 조건

- `CAP-01` 오프라인·인증 누락·미설치에서도 목록을 열 수 있고 외부 호출은 0건이다. 실제 목록과 캐시, 선언 수를 각각 표시한다.
- `CAP-02` 예제 서버 3페이지, 빈 페이지와 다음 커서, 같은 커서 반복, 변경 알림, 권한 회수, 중복 이름을 재현한다. 이전 전체 결과를 부분 결과로 조용히 덮지 않는다.
- `CAP-03` 링크로 중복된 스킬과 이름이 같은 서로 다른 스킬을 구분한다. 미승인 스크립트 실행, 상위 경로 열람, 비밀값 내보내기는 0건이다.
- `CAP-04` 일반 OMP와 관리형 Herdr 및 스프린트의 실제 노출 차이를 검증한다. 공개 전용 모델로 전환한 뒤 이전 Vault 검색 권한이 남지 않아야 한다.

규격 기준: [MCP 연결 수명주기](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle), [MCP 도구 탐색과 사용자 승인](https://modelcontextprotocol.io/specification/2025-11-25/server/tools), [Agent Skills 형식](https://agentskills.io/specification). 특정 버전 지원을 추정하지 않고 연결 시 협상한다.
