# BAZE API Gateway — 앱에서 직접 연결하고 OMP와 공유하기

[리뉴얼 계획](workbench-renewal-plan.md) · [도구·스킬](workbench-renewal-capabilities.md) · [분야별 적용](workbench-renewal-domains.md)

**사용자가 할 일은 BAZE에서 발급받은 키를 앱에 한 번 입력하고 사용할 모델과 작업 범위를 고르는 것**이다. 터미널에 키를 붙여 넣거나 OMP 설정 파일을 직접 편집하지 않는다. 아래는 구현 계획이며 실제 키, 조직 권한, 호출 성공, 잔액은 확인하지 않았다.

## 1. 화면과 연결 상태

1. **LLM 환경 → 원격 LLM → 제공자 추가 → BAZE**. 연결 별칭(예: 개인/조직), 전송할 정확한 HTTPS 호스트, 과금 주체, [키 발급 방법](https://docs.mindlogic.ai/docs/general/api-gateway/getting-started/authentication)을 표시한다. 발급은 본인이 [BAZE](https://app.baze.co/auth)에서 한다. 조직 정책·유료 결제 요건에 따라 발급이 제한될 수 있다. 사이트 비밀번호나 세션 쿠키로 대신하지 않는다.
2. **API 키 직접 입력**: macOS 보안 입력란에서 사용자가 붙여 넣거나 입력한다. 자동 클립보드 읽기와 원문 재표시는 없다. ‘연결 확인’이 보낼 대상·요청을 먼저 보여 주고 메모리의 후보 키로 모델 목록을 확인한다. 생성 요청과 프로젝트 첨부는 없다. 오류·취소 시 후보를 버리고 기존 연결을 유지한다.
3. **저장**: 연결 ID를 새로 발급해 이 Mac의 Keychain에 분리 저장한다. 앱에는 연결 ID·별칭·선택된 호스트·모델 ID·권한·마지막 확인일만 남긴다. Keychain 접근이 거절되면 파일에 대신 저장하지 않는다. 앱 종료·잠금·연결 삭제 때 세션을 만료한다. 다른 기기에는 키와 실행 승인을 보내지 않는다.
4. **모델 선택**: 채팅, 코딩·도구 호출, 이미지, 영상, 음성, 검색·임베딩을 구분한다. ‘앱에서 사용’과 ‘OMP에서 사용’, ‘자동 전환 허용’, ‘MCP 묶음 연결’은 독립 선택이다. 목록만 읽은 모델은 `발견`, 실응답은 `대화 확인`, 도구 왕복과 취소까지 통과하면 `협업 확인`이다. 앱만 연결돼도 OMP 미연결 사유를 볼 수 있다.
5. **상태·비용**: 원격 LLM과 에이전트의 ‘구독 및 사용량’, ‘허용할 제공자와 예비량’에서 같은 연결을 연다. API 크레딧은 다른 서비스의 구독률과 분리한다. 연결 끊기, 이 Mac에서 키 삭제, 새 키로 교체, BAZE에서 키 영구 폐기는 별도 동작이다. 새 키로 조회·저장·OMP 재연결이 끝날 때까지 기존 항목을 덮지 않는다. 서버에서 이미 폐기된 키가 복구된다고 안내하지 않는다.

## 2. 공식 계약과 대상 주소

[BAZE Gateway 개요](https://docs.factchat.kr/docs/general/api-gateway/getting-started/overview)는 `https://api.baze.co/v1/gateway`, [Mindlogic 개요](https://docs.mindlogic.ai/docs/general/api-gateway/getting-started/overview)는 `https://factchat-cloud.mindlogic.ai/v1/gateway`를 예시한다. **신규 연결은 전자를 후보로 두되 발급 화면의 주소·계약과 일치하는지 먼저 확인한다.** 다른 주소는 별도로 검토한 프로필만 허용한다. 실패했다고 다른 도메인에 키를 보내지 않는다. HTTP·임의 URL·리디렉션·다른 포트·모델이 제안한 주소를 거부한다. 인증은 요청 시점에 한 종류의 헤더만 조립한다. 헤더·키·본문·전체 응답은 진단 로그나 오류 설명에 남기지 않는다.

| 용도 | 게이트웨이 기준 상대 경로 | 제품 동작 |
|---|---|---|
| 연결·검색 | `GET /models/`, `/models/{model}/` | 계정에 허용된 ID·타입을 사용한다. 200이지만 목록이 비었으면 ‘사용 가능 모델 없음’. 사라진 모델을 임의 대체하지 않는다. |
| OMP 기본 채팅 | `POST /chat/completions/` | `openai-completions`부터 검증한다. 스트리밍, 중단, tool call ID와 결과, 종료 이유, usage를 판본별로 확인한다. |
| 추가 형식 | `/responses/`, `/claude/v1/messages/`, `/gemini/v1beta/models/…` | 검증된 형식만 제공한다. Claude base는 `/claude`까지, 클라이언트가 붙이는 `/v1`의 중복을 방지한다. 이름만 보고 형식을 강제하지 않는다. |
| 비용 | `GET /credits/`, `GET /usage/`, `POST /estimate/` | 잔액·기간별 사용·예상 차감을 분리한다. 견적도 외부 요청이므로 입력 전송 정책을 적용한다. 누락 값은 0이 아니다. |
| 지식 검색 | `/embeddings/`, `/rerank/`, `/exa/search/` | 허용된 공개 자료부터 사용한다. 로컬 전용 문서·검색어와 벡터는 원격에 보내지 않는다. 모델·차원 변경 시 별도 인덱스에 재구축한다. |
| 도구 | `GET /mcp/`, `POST /mcp/{suite}/` | 이 키에 허용된 묶음만 표시하고 도구 단위로 추가 승인한다. 법령·공시·논문 등을 고정 제공한다고 가정하지 않는다. |
| 미디어 | `/audio/transcriptions/`, `/audio/speech/`, `/images/generate/`, `/video/generation/` | OMP 채팅 목록이 아니라 작업별 선택지다. 비동기 작업 ID로 상태를 이어 확인한다. 대기 중 앱 종료·취소와 서버 과금 취소는 별개다. |
| 폐기 | `POST /keys/revoke/` | 원격 폐기는 영향 범위 확인과 재인증 후에만 제공한다. 응답 유실 시 재호출하지 않고 발급 화면에서 상태를 확인한다. |

## 3. OMP 연결 방식

- 설치본 OMP 19.8.6에는 `--model`, `--profile`, `--config`, `omp models`가 있다. WorkBench `Sources/CLI/local_ai.py`는 `models.yml`에 사용자 정의 공급자를 기록하며 `Sources/App/ModelKey.swift`에는 제한된 로컬 주소용 키 저장 경로가 있다. [공식 Pi 안내](https://docs.mindlogic.ai/docs/general/api-gateway/integrations/pi)는 `~/.pi/agent/models.json` 대상이다. Pi 설정을 복사하거나 로컬 주소 검증을 느슨하게 만들지 않는다. OMP 내장 BAZE 로그인 지원을 전제하지 않는다.
- **우선 설계**: 서명된 앱의 연결 서비스가 BAZE 키를 소유한다. OMP용 사용자 정의 제공자는 이 Mac의 제한된 요청 중계만 사용한다. 앱이 승인한 OMP 실행별 짧은 세션, 허용 모델·호출 종류·호출 수·비용·기한을 검사하고 상류 인증을 앱에서 붙인다. 사용자 소유 로컬 IPC와 호출자 검증을 우선한다. OMP가 HTTP만 허용하면 루프백 한정, 예측 불가능한 단기 승인, Origin/Host·경로 검증, 외부 바인딩 금지, 고정 상류와 본문 크기 제한을 필수로 한다. 포트만으로 인증하지 않는다. 임의 프록시나 키 반환 API는 제공하지 않는다.
- `maru-baze-<연결ID>`처럼 충돌 없는 네임스페이스를 쓴다. 설치된 OMP의 제공자 등록 규격과 임시 인증 전달 방식을 먼저 실증한다. 기존 YAML·다른 제공자·주석을 보존할 수 없다면 격리 프로필을 사용한다. BAZE 키를 CLI 인수·프로세스 환경·설정 파일·셸 히스토리·OMP 대화·도구 출력에 넣지 않는다. 안전한 세션 전달을 보장하지 못한 버전은 앱만 지원하고 호환성 이유를 표시한다.
- 사용자는 앱의 OMP 실행과 Herdr 터미널에서 같은 연결을 선택한다. 외부에서 시작한 OMP는 사용자 확인 후 세션을 부여한다. 앱이 잠겼거나 승인하지 않은 프로세스라면 연결을 거절한다. 삭제 시 앱이 만든 제공자 중 내용이 바뀌지 않은 항목만 제거한다. 기존 Codex·Claude·Antigravity·Copilot·NIM·Meta 모델의 로그인과 기본 역할은 바꾸지 않는다.
- `BAZE 경유 모델`과 같은 이름의 직접 구독 모델은 별도 경로다. 역할별 읽기 범위, 실제 모델의 공개 전용 제한, 중계사·하위 제공자 정책 중 가장 엄격한 조건을 적용한다. 협업에서 공개 수집 → 로컬 검토 → 사용자 승인 순으로 진행한다. 다른 모델로 넘길 때 자료·도구·비용 승인을 다시 심사한다.

## 4. 크레딧과 검증 기준

**자동 전환 기본 끔.** 사용자가 허용한 연결에서만 `사용 가능 잔액 − 진행 중인 미반영 예약 − 예상 차감 ≥ 사용자 예비량`을 확인한다. 같은 계정의 여러 키를 별도 잔액으로 합산하지 않는다. 계정 공유 여부·잔액 최신성·견적이 불명확하면 자동 호출하지 않는다. 사용량·예약은 응답과 대조해 이중 차감 표시를 피한다. 단순 모델 조회와 비용이 드는 벤치마크는 분리하고 요청 전 최대 토큰·반복 횟수를 보여 준다.

| 단계 | 출시 전 직접 증명할 항목 |
|---|---|
| BZ-1 앱 | 시험 키로 연결·앱 재시작·Keychain 거부·교체 실패·로컬 삭제. 잘못된 호스트나 리디렉션으로 인증 헤더가 나가지 않고 로그·설정·백업에 시험 키가 없는지 확인 |
| BZ-2 OMP | 격리 프로필에서 `omp models` 발견 → 승인한 짧은 공개 질문 → 스트리밍 → 읽기 전용 도구 왕복 → 취소. 앱 실행·Herdr 실행·외부 시작을 따로 시험. 다른 세션 재사용 거부와 이전 설정 복원 |
| BZ-3 정책 | 401 키 만료·비활성, 403 조직/IP 제한, 429 대기, 잔액 부족, 타임아웃·연결 유실을 분리. 과금 호출 자동 재전송 금지, 두 작업이 마지막 예비량을 동시에 쓰지 못하도록 시험 |
| BZ-4 전문 작업 | 계정별 MCP 묶음과 실제 도구 목록 대조, 비허용 호출 차단, 원문 출처 확인, 비동기 미디어 재개, 권한 회수 후 캐시·협업 중단. 실제 시험이 불가능한 기능은 미검증으로 표시 |

참조: [모델 목록](https://docs.mindlogic.ai/docs/general/api-gateway/getting-started/models), [MCP 계약](https://docs.mindlogic.ai/docs/general/api-gateway/reference/mcp), [크레딧](https://docs.mindlogic.ai/docs/general/api-gateway/reference/credits), [사용량](https://docs.mindlogic.ai/docs/general/api-gateway/reference/usage), [견적](https://docs.mindlogic.ai/docs/general/api-gateway/reference/estimate). 실제 대상 계정의 권한과 비용은 연결 시 다시 확인한다.
