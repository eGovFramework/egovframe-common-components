# MARU WorkBench 10.0 사용 안내

10.0에서 작업 실행과 로컬 AI는 에이전트, 문서와 파일 반입은 프로젝트, 공급망 검사는 보안, 조직 정책은 관리 메뉴에 있다. ⌘K로 작업을 찾을 수 있다.

## 실행과 승인

프로젝트 모음에서 워크스페이스를 선택하고 더보기 메뉴에서 실행, 공급망, 지식 화면으로 이동할 수 있다. 아래 CLI 예시는 10.0의 maru를 사용한다.

```sh
maru studio agents status --folder "$PWD"
maru studio agents plan start --folder "$PWD" --name '결제 모듈 단위 테스트 보강'
# 계획을 검토한 뒤 직전 token과 동일한 인수로만 실행
maru studio agents apply start "$token" --folder "$PWD" --name '결제 모듈 단위 테스트 보강'
```

각 화면의 status는 사용 가능한 작업 ID를 반환한다. plan은 변경을 실행하지 않는다. apply는 같은 상태와 인수에서 발급한 토큰이 일치해야 한다. 토큰은 권한 인증을 대체하지 않는다. 질문은 명령행 기록에 남지 않도록 GUI나 --stdin으로 전달한다.

## 5 · 기기 및 로컬 AI

### omp에 모델 추가

개인 프로필에서 **기기 및 로컬 AI → omp에 로컬 모델 추가**로 이동한다. 이 Mac의 서버는 127.0.0.1, 원격 서버는 현재 온라인인 Tailscale 기기의 IPv4를 입력한다. 예를 들어 `127.0.0.1:18765` 또는 `http://100.100.100.100:8080/v1` 형식을 사용한다. HTTP 기본 포트는 8080이다. 주소에 인증 정보를 넣지 않는다.

1. **연결 확인**을 누른다. MARU는 해당 주소의 `GET /v1/models`로 확인한다. 인증이 필요한 경우 **API 키**를 열고 해당 서버의 키를 키체인에 저장한 다음 다시 확인한다. 기본 루프백 중계기는 기존 local.maru.brain 항목을 사용한다.
2. 반환된 모델 중 하나를 선택해 **omp에 추가**를 누른다. 목록과 인증 방식을 다시 확인하며, 질문은 보내지 않는다. 모델 목록이 보여도 채팅과 도구 호출 지원은 별도 확인이 필요하다.
3. 새 터미널에서 `omp models`로 확인하고 화면에 표시된 `omp --model 공급자/모델` 명령으로 선택한다. omp는 서버 메타데이터를 추가로 조회할 수 있다. 기존 대화의 모델과 기본 모델 설정은 변경하지 않는다.
4. **연결 제거**는 해당 주소에서 MARU가 등록한 모델 전체를 제거한다. 키체인 항목은 유지한다.

기본 프로필의 `~/.omp/agent/models.yml`에 주소, 모델 ID 및 키체인 조회 명령을 저장한다. JSON 호환 설정만 병합한다. 기존 일반 YAML, 링크, 다른 파일 형식이 있으면 자동 변경을 중단한다. 별도 omp 프로필에는 등록하지 않는다. MARU 오프라인 모드와 프로필 제한은 이미 설정된 외부 omp의 통신을 차단하지 않는다. 공용 환경에서는 개인 프로필을 공유하지 않는다.

### SSH 기기 상태와 Brain 중계기

~/.config/maru/fleet.json에는 장치별 식별자와 역할을 기록한다. 아래 모델 ID는 예시다. 운영 중인 Splash의 인증된 모델 목록에서 실제 Qwen4-35B-A3B 배포 ID를 대조한다.

```json
{
  "devices": [
    {"id":"home","role":"home"},
    {"id":"mini","role":"brain"}
  ],
  "brain":"mini",
  "model":"Qwen4-35B-A3B",
  "offline":true,
  "projectModels":{"personal/demo":"example-model-id"}
}
```

예시는 오프라인 모드다. `offline`이 true이면 기기 화면의 SSH 갱신과 추론 요청이 중지된다. 실제 모델 ID와 연결 경로를 확인한 후 false로 전환한다. 이 옵션은 앱 전체 통신 차단 기능이 아니다. 프로젝트 모음의 개인 프로젝트 → AX → 프로젝트 로컬 AI에서 `projectModels`에 지정한 모델을 사용한다. 모델 ID가 서버에 없으면 요청이 실패하며 다른 모델로 전송하지 않는다. 사용 가능 모델 목록과 대기열 조회는 명시적으로 승인해야 한다.

상태 폴더를 선택하면 기존 maru_probe.py가 만든 파일을 home.json과 mini.json으로 읽는다. SSH 사용 시 장치마다 host에 승인된 SSH 별칭, path에 latest.json으로 끝나는 원격 절대 경로를 지정한다. 기존 호스트 키와 배치 인증을 사용한다. 읽기 작업으로 요약 건수와 시각만 보관한다. 최근 15분 이내의 정상 Brain 상태와 유효한 개인 네트워크 프로필이 필요하다.

이미 승인된 127.0.0.1:18765 중계 터널만 사용한다. 키체인 일반 암호 항목의 서비스는 local.maru.brain, 계정은 현재 Mac의 짧은 사용자 이름이다. 터널과 키체인 등록은 관리자가 준비한다. 모델 목록과 대기열을 확인한 후 직접 승인한 요청만 전송한다. 자동 웹 조회 옵션은 꺼져 있다. 중계 서버 자체의 외부 통신 정책과 신원은 별도로 검증해야 한다. 공개 포트를 열거나 모델을 내려받지 않는다.

## 6 · 에이전트 실행

작업마다 별도 Git 브랜치와 워크트리를 만든다. 기록 보기를 누르면 PROGRESS.md, task.json, 단계별 출력과 work 폴더가 보인다. 동시 작업은 저장소별 한 건이다. 승인 전 로그와 Git diff를 직접 검토한다. 단계 승인으로 역할을 바꾸며 OMP가 절대 자동 병합하지 않는다. 변경 커밋은 work에서 직접 작성한다.

- OMP는 개인 프로필에서만 실행하며 사용 중인 모델로 소스가 전달될 수 있다. --no-session, 제한된 도구 목록과 10분 실행 제한을 사용한다. Git 워크트리는 보안 샌드박스가 아니다. 신뢰할 수 있는 저장소에서만 승인한다.
- 테스트는 프로젝트에 맞는 실행 버튼을 사용한다. 테스트가 실패하면 다시 승인해야 한다. 연속 세 번 실패하면 중지한다. 중지와 재개는 실행 사이에 적용된다. 비용 자동 한도와 다른 업체 에이전트의 자동 실행은 지원하지 않는다.
- 병합 시 검증된 커밋, 기준 브랜치, 깨끗한 양쪽 작업 트리와 빠른 병합 가능 여부를 확인한다. 병합 후 기록 보관으로 다음 작업을 시작한다. 강제 초기화는 하지 않는다.

## 7 · 공공·SI 개발

[공식 예제 POM](https://github.com/eGovFramework/egovframe-template-simple-backend/blob/02ed00bae66790407e00ca7cf3db3728d3531fd3/pom.xml)을 참고한 최소 프로젝트를 생성한다. Java 17, eGovFrame Boot 5.1.0 또는 Spring Boot 3.5.7과 Maven을 사용한다. 공식 템플릿 전체를 복제하지 않는다. 루트에서 mvn test로 검증한다.

dotfiles/docs/maru-delivery-v1.json에서 버전과 offline을 관리한다. 기본값은 Maven 오프라인이며 캐시를 준비해야 한다. mirrors의 maven, npm, python에 승인된 HTTPS URL을 매핑한다. pip.conf는 PIP_CONFIG_FILE로 지정해야 한다. 인증 정보와 조직 인증서는 별도로 관리한다. 오프라인 설정 자체는 네트워크 격리 장치가 아니다.

별도 반입 폴더의 허용 확장자만 해시한다. 승인자가 별도 경로로 전달한 목록의 SHA-256으로 검증한다. 일치 여부는 안전성이나 공급자 인증을 보증하지 않는다.

## 8 · 공급망 및 보고서

Syft는 CycloneDX, Trivy는 사전 준비한 로컬 취약점 DB를 사용한다. Gitleaks는 선택한 디렉터리만 검사하고 개수만 보관한다. 의존성 분석에 경고가 있으면 누락 가능성이 있다. raw SBOM과 Trivy 결과에는 로컬 경로나 패키지 정보가 포함될 수 있어 공유 전 검토가 필요하다.

최근 1·7·30일 통계를 Markdown, JSON, CSV로 저장하고 cupsfilter를 사용할 수 있으면 PDF도 생성한다. 정기 백신 작업은 7일 집계를 생성한다. 개발 프로젝트 스캔은 수동이다. 연속 감시와 자동 격리는 하지 않는다.

## 9 · 지식 및 산출물

README.md, PROGRESS.md와 docs의 Markdown에서 경로와 행 번호를 포함해 검색한다. 로컬 AI 질의는 선택한 인용문과 질문만 보낸다. 키워드 필터가 모든 기밀을 제거하지 못하므로 승인 전에 내용을 검토한다. ADR 생성은 선택한 프로젝트에 문서를 추가한다. 산출물은 별도 handover 폴더에 저장한다. 자동 추출 범위는 프로젝트 파일 최대 2,500개, 문서 최대 300개, 개별 파일 최대 256 KiB다. 누락된 근거와 시험 판정은 수동 검토한다.

## 10 · 자체 호스팅과 선언형 확장

서버 하나가 한 조직을 관리한다. 서버 관리자 전용 macOS 계정에서 실행한다. 관리 DB 파일에 접근 가능한 OS 사용자는 등록 권한도 갖는다. 서버 디렉터리를 공유하지 않는다.

```sh
maru control enroll team-author author
maru control enroll team-review reviewer
maru control enroll mini device
maru control enroll team-audit auditor
maru control serve
```

enroll은 1인 또는 기기별 토큰 파일의 위치만 출력한다. 안전한 경로로 해당 당사자에게만 전달하고 클라이언트의 ~/.config/maru/control.token에 소유자 전용 0600으로 저장한다. 서버의 전달용 사본은 기관 절차에 따라 정리한다. 서버는 127.0.0.1:18769에서만 수신한다. 다른 장비는 사전 승인한 SSH 터널이 필요하다. 이 포트를 LAN이나 인터넷에 노출하지 않는다.

작성자는 개인·SI·공공기관 정책을 제안한다. 검토자는 번호와 내용을 대조해 승인하거나 반려한다. 이전 정책으로 복원하는 제안도 재승인한다. device는 정책 번호와 미충족 도구 목록만 보고한다. 감사자는 이력과 장치 상태를 조회한다. 관리자는 서버에서 maru control revoke NAME으로 토큰을 폐기한다.

확장 규격은 임의 코드를 실행하지 않는다. 다음 JSON을 저장한 뒤 작성자 권한으로 maru control propose FILE에 전달한다.

```json
{"organization":"MARU","profile":"si","required":["git","mise","java"],"checks":[{"label":"Java 개발","all":["mise","java"]}]}
```

프로필에 없는 항목은 미충족으로 남는다. 정책을 승인해도 도구를 자동 설치하지 않는다. 감사 기록은 서버의 SQLite에 있으며 별도의 변조 방지 보관소는 아니다.

## 설치·복원

- 새 Mac은 install.command --offline, 기존 정식판은 종료 후 install.command --upgrade를 사용한다. 정기 작업은 정식 앱 경로를 유지한다.
- 앱 설정과 작업 파일은 ~/Library/Application Support/MARU WorkBench 아래에 있다. 미리보기와 기존 앱이 이 폴더를 공유하므로 동일한 작업을 동시에 실행하지 않는다.
- maru ops versions로 기존 정식 앱의 백업 목록을 확인한다. maru ops rollback-plan ID로 복원 대상을 확인하고 CLI에서 maru ops rollback ID TOKEN으로 복원한다. 앱만 되돌리며 정책과 프로젝트는 유지한다. 미리보기는 정식 앱 복원 경로에 포함되지 않는다.
- 기본 빌드는 ad hoc 서명이다. 배포자가 Developer ID를 갖고 있을 때 MARU_SIGN_IDENTITY를 지정한다. MARU_NOTARY_PROFILE 설정 시 package.sh가 공증 제출과 스테이플 검증까지 수행한다. 조직 내 배포 전 별도 승인이 필요하다.

## 오프라인 승인 목록

프로젝트 → 파일 반입에서 전용 폴더를 지정하고 목록을 생성한다. 별도 검토된 목록의 SHA-256을 chezmoi-dotfiles의 `docs/maru-delivery-v1.json` 내 `approvedManifests.public` 또는 `approvedManifests.si`에 등록한다. 기본 목록은 비어 있다. 승인 항목이 있으면 정책 대조 버튼이 나타난다. 대조 성공 시 `~/Library/Application Support/MARU WorkBench/transfer`에 영역, 확인 시각, 목록 해시와 파일 수를 기록한다. 파일은 복사하거나 실행하지 않는다. 해시 비교만으로 기관 승인을 대신할 수 없다.
