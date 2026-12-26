# Mac 설정 리뉴얼 부록 — `defaults`로 어디까지 바꿀 수 있나

[리뉴얼 계획](workbench-renewal-plan.md) · 기준: MARU WorkBench 11.14.4 / chezmoi-dotfiles `04e0477` · 2026-12-26

**첫 출시에서는 기존 두 쓰기 항목의 충돌부터 해결한다.** 예를 들어 chezmoi는 확장자 표시를 전역과 Finder에 모두 쓰지만, WorkBench는 Finder 전용 키가 있으면 전역 변경을 거부한다. 같은 스위치를 두 곳에 더 만드는 대신, 어느 설정이 우선인지와 다음 동기화 때 덮이는지를 먼저 보여 준다.

| 구분 | 확인한 범위 | 리뉴얼에서의 의미 |
|---|---|---|
| 현재 앱 | 19개 카드: 사용자 환경설정 변경 2, 임시 전원 요청 1, 조회 5, 안내·다른 화면 연결 11 | 19개 모두가 `defaults` 스위치는 아니다. |
| 데스크탑 스크립트 75 | 최상위 키 74개, 하위 변경 경로로 펼치면 최대 82개 | 조건부·비공개 형식 포함. 설치·실행·효과를 증명하지 않는다. |
| 서버 스크립트 76 | 10개 중 6개가 75와 겹침 | 서버 전원 정책은 별도이며 데스크탑에 합치지 않는다. |
| 인접 스크립트 | 50 Terminal 2개, 80 Dock 2개, 77 외부 앱의 별도 설정 | 레이아웃·앱 정책 소유자를 구분한다. |
| 신규 조사 | 8개 묶음 × 8개 = 64개 후보 | 모두 미승인. 저위험 항목도 OS별 기능·복원 시험을 마치기 전에는 쓰지 않는다. |

집계 단위는 **도메인 × 호스트 범위 × 최상위 키**다. 같은 이름의 전역·앱별 키와 두 종류 트랙패드를 따로 센다. 75의 메뉴 위치 1→3, Finder 보기 5→10, 단축키 1→2만 하위 경로 수에 추가했다. 동적 앱 목록은 하나의 데이터 덩어리다. 이 수는 가능한 모든 macOS 설정의 수가 아니다. `defaults`는 등록 가능한 키나 지원 버전을 열거하는 명령이 아니며, 임의 키의 저장 성공도 OS가 이를 사용한다는 증거가 아니다.

## 1. 현재 앱의 경계

근거: [카탈로그](../Sources/App/MacPreferencesCatalog.swift) · [실제 조회·변경](../Sources/App/MacPreferencesSystem.swift) · [변경 단위](../Sources/App/MacPreferencesChanges.swift) · [저널·재시작](../Sources/App/MacPreferencesStore.swift) · [지원 하한](../Package.swift).

| 그룹 | 카드 ID | 현재 처리와 안전 경계 |
|---|---|---|
| 개발 편의 | `extensions` | `NSGlobalDomain` / `AppleShowAllExtensions` / Bool, 낮음. Finder 전용·현재 호스트 재정의 시 쓰기 거부. Finder 재실행은 별도 단계. |
| 개발 편의 | `dock` | `com.apple.dock` / `autohide` / Bool, 낮음. Dock 반영과 키 재조회는 구분. |
| 개발 편의 | `hidden` | `com.apple.finder` / `AppleShowAllFiles` / Bool, 중간. 조회만, Finder ⇧⌘. 안내. 숨김 파일 노출에 유의. |
| 개발 편의 | `screenshot` | `com.apple.screencapture` / `location` / String, 높음. 조회만, ⇧⌘5 → 옵션. 경로는 보고서에서 제외. 일회성 대상과 구분. |
| 작업 중 전원 | `power`, `awake` | IOKit 전원·잔량 조회 / 종료 시각이 있는 `PreventUserIdleSystemSleep` 요청. 화면 잠금·덮개·영구 전원 정책을 바꾸지 않는다. |
| 권한과 알림 | `notifications`, `accessibility` | 앱 알림 승인 상태와 `AXIsProcessTrusted()`만 조회. 권한을 요청하거나 부여하지 않는다. |
| 권한과 알림 | `disk`, `automation` | 전체 디스크 접근·대상별 Apple Events는 시스템 설정 안내. 보호 파일 열기로 시험하지 않는다. |
| 보호 및 연결 | `fileVault`, `firewall`, `gatekeeper`, `sip` | 보호 보고서로 연결. 이 카드에서 보안 기능을 끄거나 쓰지 않는다. |
| 보호 및 연결 | `accounts`, `services`, `sessions` | 업무 계정·개발 서비스·에이전트 세션 권한 화면으로 연결. 프리셋에서 제외. |
| 보호 및 연결 | `login`, `policy` | 로그인 항목·백그라운드 접근, MDM·프로파일은 직접 확인 안내. |

현재 영구 변경은 셸 실행이 아니라 **CFPreferences의 현재 사용자·모든 호스트** 범위다. 강제 정책, 현재 호스트 재정의, 전역 키를 덮는 Finder 설정, 저장값과 유효값 불일치, Bool 이외 형식, 동기화 실패를 구분해 진행을 제한한다. 키 없음은 `false`와 다르다. 변경 전 묶음을 점검하고 `MacChanges`에 기록한 뒤 항목별로 다시 읽고 결과를 저장한다. `verified`는 저장값 재확인이지 Finder·Dock의 실제 동작 확인이 아니다. 일부 실패가 자동으로 묶음 전체를 되돌린다는 뜻도 아니다.

## 2. 근거와 읽기 전용 표본

- **구현** = 위 앱 코드, **선언** = 아래 스크립트의 정적 의도, **관측** = 이 기기의 `read-type` 성공, **후보** = 검증할 가설, **제외** = 제품의 일반 쓰기 경로에서 지원하지 않음. 어느 것도 Apple이 비공개 키를 계속 지원한다는 보증이 아니다.
- 로컬 `man defaults`의 `read-type`, `-currentHost`, `NSGlobalDomain`, 자료형 및 실행 중 앱의 덮어쓰기 경고를 기준으로 삼았다. `-g`는 전역 도메인이지 모든 사용자나 관리자 범위가 아니다. 도메인·키 없는 조회, `find`, 전체 내보내기, 앱 목록·경로·계정·권한 DB 조회 없이 외관·입력 등 28개 대상의 **자료형만** 표본 조사했다. 변경, 앱 재시작, 로그아웃, 권한 요청은 하지 않았다.

```sh
# 진단 예시: 출력은 형식뿐이다. 실패하면 상태 미확인으로 남긴다.
/usr/bin/defaults read-type com.apple.dock autohide
/usr/bin/defaults read-type NSGlobalDomain KeyRepeat
/usr/bin/defaults -currentHost read-type NSGlobalDomain com.apple.mouse.tapBehavior
```

| macOS 27.3 (26C62), arm64 | 관측한 형식 또는 한계 |
|---|---|
| `com.apple.dock` / `autohide` | boolean |
| `com.apple.finder` / `FXPreferredViewStyle` | string |
| `NSGlobalDomain` / `KeyRepeat`, `InitialKeyRepeat` | **둘 다 float**. 75의 선언은 int다. 자동 변환·정수 덮어쓰기 금지. |
| 나머지 24개 | 형식 미확인. 아래 표의 `?` 표시. 키 부재·다른 범위·접근 실패를 구분하지 않았으므로 미지원으로 단정하지 않는다. |

자료형 표기: **B** Bool, **I** 정수, **R** 실수, **S** 문자열, **A** 배열, **D** 사전, **Data** 바이너리. `?`는 위 표본에서 형식을 얻지 못한 키, 표시가 없으면 표본에 없거나 위 성공 4개 중 하나다. 한 행에 열거한 키는 각각 같은 도메인·형식·위험을 적용한다. **하**는 표시 중심, **중**은 입력·작업 흐름·지속성 영향, **상**은 노출·접근성·데이터 손실·공유 구조 위험으로 안내 우선이다. 위험은 제품 제안이며 지원 여부와 독립적이다.

| 약칭 | 실제 도메인 |
|---|---|
| G / F / Dk | `NSGlobalDomain` / `com.apple.finder` / `com.apple.dock` |
| Sc / Ds / Sa | `com.apple.screencapture` / `com.apple.desktopservices` / `com.apple.Safari` |
| Ta / Tb | `com.apple.AppleMultitouchTrackpad` / `com.apple.driver.AppleBluetoothMultitouch.trackpad` |
| Cc / Cl / Ua | `com.apple.controlcenter` / `com.apple.menuextra.clock` / `com.apple.universalaccess` |
| WM / Sp | `com.apple.WindowManager` / `com.apple.spaces` |
| `@H` | 해당 도메인의 `-currentHost` 범위. 생략 시 일반 사용자 도메인. 그룹 컨테이너 파일은 별도 명시. |

## 3. chezmoi가 이미 선언하는 설정

기준 파일은 연결된 chezmoi 저장소의 `.chezmoiscripts/run_onchange_after_75-macos-defaults.sh.tmpl`이다. Darwin이며 `server`가 아닐 때 적용하는 변경 감지 스크립트다. 아래 값은 **템플릿에 적힌 목표**로, 사용자 현재값·Apple 출고값·추천값이 아니다. `w`는 실패해도 경고 후 계속할 수 있다. Raycast의 `dot_config/raycast/scripts/executable_reapply-macos-defaults.sh`도 개별 키가 아니라 75 전체를 다시 실행한다. 이를 앱의 ‘적용’ 버튼으로 연결하지 않는다.

### 3.1 외관·패널 11개 / 입력 6개

| 도메인 | 키 | 선언 | 위험·확인할 동작 |
|---|---|---|---|
| G | `AppleAccentColor`? | I −1 | 하 · 강조색, 시스템 팔레트 의존 |
| G | `NSGlassDiffusionSetting`? | I 1 | 중 · 유리 효과, OS별 열거값 미확정 |
| G | `AppleReduceDesktopTinting`? | I 0 | 중 · 배경색 반영, Bool로 추정하지 않음 |
| G | `AppleIconAppearanceTheme`? | S ClearDark | 중 · 아이콘 테마, 버전 한정 가능 |
| G | `NSNavPanelExpandedStateForSaveMode`, `NSNavPanelExpandedStateForSaveMode2` | B true | 하 · 저장 대화상자 펼침, 앱별 차이 |
| G | `PMPrintingExpandedStateForPrint`, `PMPrintingExpandedStateForPrint2` | B true | 하 · 인쇄 대화상자 펼침, 구·신 키 분리 시험 |
| G | `NSRecentDocumentsLimit` | I 0 | 상 · 최근 문서 정책, 기존 기록 삭제 보장 아님 |
| G | `AppleICUForce24HourTime` | B true | 중 · 시간 형식과 지역 설정 상호작용 |
| Ua | `reduceTransparency` | B false | 상 · 손쉬운 사용 선호 우선, 자동 변경 제외 |
| G | `NSAutomaticSpellingCorrectionEnabled`, `WebAutomaticSpellingCorrectionEnabled` | B false | 중 · 일반·웹 편집기 자동 수정, 언어별 차이 |
| G | `KeyRepeat`, `InitialKeyRepeat` | I 2 / 15 | 중 · 반복 속도·초기 지연, 관측 형식 충돌로 보류 |
| `com.apple.HIToolbox` | `AppleFnUsageType` | I 2 | 중 · Fn/지구본 동작, 키보드 모델 의존 |
| `com.apple.assistant.support` | `Dictation Enabled` | B true | 상 · 받아쓰기 UI로 안내, 마이크 승인과 별개 |

### 3.2 트랙패드 13개 / 메뉴 막대 11개

| 도메인 | 키 | 선언 | 위험·확인할 동작 |
|---|---|---|---|
| Ta, Tb 각각 | `Clicking` | B true | 중 · 탭 클릭, 내장과 Bluetooth를 독립 시험 |
| Ta, Tb 각각 | `TrackpadThreeFingerDrag` | B true | 중 · 세 손가락 드래그와 탐색 제스처 충돌 |
| Ta, Tb 각각 | `TrackpadThreeFingerHorizSwipeGesture`, `TrackpadThreeFingerVertSwipeGesture` | I 0 | 중 · 세 손가락 가로·세로 동작 |
| Ta, Tb 각각 | `TrackpadFourFingerHorizSwipeGesture`, `TrackpadFourFingerVertSwipeGesture` | I 2 | 중 · 네 손가락 가로·세로 동작, 숫자 의미 재확인 |
| G@H | `com.apple.mouse.tapBehavior`? | I 1 | 중 · 기기별 탭 동작, Ta/Tb와 별도 범위 |
| Cl | `FlashDateSeparators`, `ShowSeconds`? | B true | 하 · 시계 구분자·초 표시 |
| Cc | `NSStatusItem Visible Sound` | B false | 하 · 음량 아이콘 |
| Cc | `NSStatusItem Visible Battery`, `BatteryShowPercentage` | B true | 하 · 배터리 아이콘·백분율, 내장 배터리 확인 |
| Cc | `NowPlaying` | I 2 | 중 · 재생 중 모듈 열거값 불확실 |
| `com.apple.Spotlight`@H | `MenuItemHidden` | B true | 중 · 검색 아이콘, 검색 기능 자체와 별개 |
| Cc@H | `Spotlight` | I 8 | 중 · 모듈 표시, OS별 의미 불확실 |
| `com.apple.campo` | `NSStatusItem VisibleCC Item-0` | B false | 상 · 내부 항목 ID 의존, 제외 |
| `com.apple.MenuBar` 그룹 컨테이너 파일 | `TrailingItemPreferredPositions` | D → R: `module:WiFi` 239, `module:Battery` 213, `status:com.apple.TextInputMenuAgent::Item-0` 169 | 상 · 모듈 위치 직접 편집 제외 |
| `group.com.apple.controlcenter` 그룹 컨테이너 파일 | `trackedApplications` | Data → 바이너리 plist 쌍 배열 → `isAllowed` B | 상 · 등록 앱별 표시 허용을 Vorssaint 중심으로 재작성. 목록 수집·재인코딩 모두 제외 |

### 3.3 캡처 2개 / Finder·저장소 7개 / Dock 9개

| 도메인 | 키 | 선언 | 위험·확인할 동작 |
|---|---|---|---|
| Sc | `location` | S `~/Desktop/Screenshots`에 해당하는 경로 | 상 · 디렉터리 생성까지 수행, 동기화·노출·쓰기 권한 주의 |
| Sc | `disable-shadow`? | B true | 하 · 창 캡처 그림자 제외 |
| G, F 각각 | `AppleShowAllExtensions`? | B true | 하 · 앱 전역 쓰기와 충돌. 두 범위에서 모두 표본 미확인 |
| F | `ShowPathbar`?, `ShowStatusBar`? | B true | 하 · 경로·상태 막대. 화면 공유 시 경로 노출 주의 |
| F | `FXPreferredViewStyle` | S Nlsv | 하 · 기본 목록 보기, 폴더별 저장 상태와 구분 |
| Ds | `DSDontWriteNetworkStores`, `DSDontWriteUSBStores` | B true | 중 · 네트워크·USB `.DS_Store` 생성 억제 의도, 기존 파일 삭제 아님 |
| Dk | `autohide` | B true | 하 · 앱과 중복 소유 |
| Dk | `autohide-delay`?, `autohide-time-modifier`? | R 0 / 0.5 | 중 · 표시 지연·애니메이션, 자동 숨김과 함께 시험 |
| Dk | `show-recents`? | B false | 하 · 최근 앱 영역 표시 |
| Dk | `tilesize`?, `largesize` | I 26 / 48 | 하 · 기본·확대 아이콘 크기, 디스플레이별 확인 |
| Dk | `magnification` | B true | 하 · 포인터 확대 |
| Dk | `mineffect`? | S scale | 하 · 최소화 효과 |
| Dk | `minimize-to-application` | B true | 중 · 최소화한 창을 앱 아이콘으로 모음 |

### 3.4 Finder 중첩 6개 / Safari 8개 / 단축키 1개

| 도메인 | 키·하위 경로 | 선언 | 위험·확인할 동작 |
|---|---|---|---|
| F | `FK_StandardViewSettings`, `StandardViewSettings`, `ICloudViewSettings`, `SearchRecentsViewSettings`, `TrashViewSettings` 각각 → `ListViewSettings` 및 `ExtendedListViewSettingsV2` → `iconSize` | D → D → R 32 | 상 · 존재하는 보기만 최대 10곳. Finder 종료·도메인 전체 export/import 방식은 제외 |
| F | `DesktopViewSettings` → `GroupBy` | D → S Kind | 상 · 데스크탑 종류별 묶기, 기존 배치 보존 필요 |
| Sa | `AutoOpenSafeDownloads` | B false | 상 · 다운로드 자동 열기, 브라우저 보안 UI 우선 |
| Sa | `DownloadsClearingPolicy` | I 1 | 상 · 다운로드 목록 보존 정책, 파일 삭제와 구분 |
| Sa | `HomePage` | S 지정 URL | 상 · 탐색 시작점, 앱에서 수집·일괄 변경 금지 |
| Sa | `NewWindowBehavior`, `NewTabBehavior` | I 0 | 중 · 새 창·탭 열거값은 Safari 버전별 검증 |
| Sa | `IncludeDevelopMenu`, `WebKitDeveloperExtrasEnabledPreferenceKey`, `com.apple.Safari.ContentPageGroupIdentifier.WebKit2DeveloperExtrasEnabled` | B true | 중 · 개발자 메뉴·WebKit 기능, 브라우저 설정 안내 우선 |
| `com.apple.symbolichotkeys` | `AppleSymbolicHotKeys` → `64`, `65` → `enabled` | D → D → B false | 상 · ⌘Space, ⌥⌘Space 해제 의도. 없으면 `value` 사전까지 추가. Raycast 실패 시 검색 단축키 상실 |

75는 Safari 실행 중이면 해당 블록을 건너뛴다. Finder 종료·재열기, 비공개 `activateSettings`, Dock·SystemUIServer·ControlCenter·MenuBarAgent 일괄 종료도 포함한다. **앱은 이 부작용을 복제하지 않는다.** 키 단위로 반영 시점과 사용자가 직접 실행할 단계를 제시한다.

### 3.5 서버와 인접 스크립트

같은 `.chezmoiscripts/`의 `run_onchange_after_76-macos-server.sh.tmpl`은 Darwin `server` 전용이다.

| 도메인 | 키 | 선언 | 위험·차이 |
|---|---|---|---|
| `com.apple.screensaver`@H | `idleTime` | I 0 | 상 · 화면 보호기와 인증 잠금은 다름. 일반 프리셋 제외 |
| `com.apple.CrashReporter` | `DialogType` | S none | 상 · 장애 대화상자 억제 의도, 진단 누락 위험 |
| G | `NSDocumentSaveNewDocumentsToCloud` | B false | 상 · 새 문서 저장 대상 선호, 기존 파일 이동 아님 |
| G | `NSQuitAlwaysKeepsWindows` | B false | 중 · 앱 종료 후 창 복원 선호 |
| Ds | `DSDontWriteNetworkStores`, `DSDontWriteUSBStores` | B true | 중 · 75와 중복 |
| Dk | `autohide`, `show-recents` | B true / false | 하 · 75와 중복 |
| Dk | `tilesize` | I 36 | 하 · 75의 26과 다름 |
| Dk | `minimize-to-application` | B true | 중 · 75와 중복 |

서버의 `pmset` 항목 `sleep`, `disksleep`, `womp`, `autorestart`는 관리자 전원 정책이다. 사용자 defaults·앱의 임시 깨어 있기와 합치지 않는다. 원격 로그인, 자동 로그인, 업데이트 정책도 자동화 대상이 아니다.

| 인접 파일(접두사 `run_onchange_after_`, 접미사 `.sh.tmpl`) | 도메인·형식 | 소유권과 위험 |
|---|---|---|
| `50-dracula-theme` | `com.apple.Terminal` / `Default Window Settings`, `Startup Window Settings` S | 중 · 비서버 Terminal 프로필 선택. `Window Settings`는 존재 확인용이며 테마 본문 수집 제외 |
| `80-dock` | Dk / `persistent-apps`, `persistent-others` A | 상 · 프로필별 전체 배열 교체. 고정 앱·폴더 순서와 개인 경로를 앱이 복제하지 않음 |
| `77-vorssaint` | `com.vorssaint.utils` 전용, 아래 분류 | 설치 시 앱 종료·재열기 가능. macOS 키가 아니라 외부 앱 정책으로 분리 |

77의 키별 형식은 다음과 같다. 같은 행의 위험은 해당 묶음 전체에 적용한다. 설정 이름만 인벤토리에 보관하고 클립보드·스크린샷·앱 사용 내용은 읽지 않는다.

| 기능·위험 | 키별 선언 형식 |
|---|---|
| 정리 예약 · 상 | S `cleanerScheduleFrequency`; I `cleanerScheduleWeekday`, `cleanerScheduleHour`, `cleanerScheduleMinute`, `cleanerScreenshotAgeDays`; B `cleanerScheduleNotify` |
| 클립보드 · 상 | B `clipboardHistoryEnabled`, `clipboardHistoryFilterSensitiveText`, `clipboardAutoClearOnScreenLock`; I `clipboardHistoryRetentionDays` |
| 상태 막대 · 하 | B `menuBarCPU`, `menuBarMemory`, `menuBarHideIconWithMetrics`; S `menuBarPreset`, `menuBarMetricSpacing`, `menuBarLabelStyle`, `menuBarMemoryStyle`, `menuBarIconSymbol`, `menuBarMetricAppearance`, `monitorMemoryMetric`; I `monitorIntervalSeconds` |
| 하드웨어 알림 · 중 | B `monitorAlertCPU`, `monitorAlertMemory`, `monitorAlertCPUTemperature`, `monitorAlertBatteryTemperature`, `monitorAlertDisk`, `monitorAlertBattery`; I `monitorAlertCPUTemperatureThreshold`, `monitorAlertBatteryTemperatureThreshold`, `monitorAlertDiskFreePercent`, `monitorAlertCooldownMinutes` |
| 창과 입력 · 중 | I `windowLayoutWindowGap`, `windowLayoutScreenGap`, `dockPreviewOpenDelay`; B `windowLayoutShortcutsEnabled`, `windowLayoutSideRepeatCyclesThirds`, `switcherTakeOverSystemShortcuts`, `switcherShowFullscreenWindows`, `dockPreviewEnabled`, `dockPreviewQuitAppOnClose`, `dockPreviewKeepDockVisible`, `dockClickMinimize`, `dockClickHide`, `dockClickCycleWindows`, `focusFollowsMouseEnabled`, `autoQuitEnabled` |
| 작업·에이전트 알림 · 중 | B `keepAwakeRightClickToggle`, `notchAgentsEnabled`, `notchAgentsFinishAlert`, `notchAgentsLimitAlert`; R `notchAgentsFinishMinimum`, `notchAgentsLimitThreshold`; S `notchAgentsLimitDisplay`, `notchAgentsPeriod` |
| 공유·시작 · 상 | B `screenshotSharingEnabled`, `recorderSharingEnabled`, `launchAtLoginWanted` — 앱 선호와 실제 로그인 등록·권한은 구분 |

## 4. 신규 조사 후보 64개

다음은 **현재 앱의 지원 목록이 아니다.** 75·76 및 앱의 기존 네 환경설정 키와 겹치지 않게 선정했다. 형식은 시험할 가설이며, 아래 참고 자료의 관행도 OS별 보증이 아니다. `?`만 이 기기에서 형식 조회를 시도했으며 모두 미확인이다. 시스템 설정에서 대응 동작을 찾지 못하거나 변경 전후 관계가 입증되지 않으면 후보로만 남긴다.

### A. Finder·파일 관리

| 도메인 | 키 | 형식·위험 | 확인할 기능 |
|---|---|---|---|
| F | `_FXSortFoldersFirst`? | B 하 | 이름순 정렬에서 폴더 우선 |
| F | `_FXSortFoldersFirstOnDesktop` | B 하 | 데스크탑 폴더 우선 |
| F | `FXDefaultSearchScope` | S 중 | 검색 시작 범위, 현재 폴더와 전체 Mac 구분 |
| F | `FXEnableExtensionChangeWarning` | B 상 | 확장자 변경 경고, 끄기 자동화 제외 |
| F | `WarnOnEmptyTrash` | B 상 | 휴지통 비우기 경고, UI 안내만 |
| F | `QuitMenuItem` | B 중 | Finder 종료 메뉴와 데스크탑 영향 |
| F | `_FXShowPosixPathInTitle` | B 중 | 제목에 전체 경로 노출 |
| F | `ShowTabView` | B 하 | 탭 막대 상시 표시 |

### B. Dock·Mission Control·Spaces

| 도메인 | 키 | 형식·위험 | 확인할 기능 |
|---|---|---|---|
| Dk | `orientation`? | S 하 | 좌·하·우 배치, 다중 화면 |
| Dk | `show-process-indicators` | B 하 | 실행 앱 표시등 |
| Dk | `showhidden` | B 하 | 숨긴 앱 표시 차이 |
| Dk | `scroll-to-open` | B 중 | 스크롤로 앱 창 보기 |
| Dk | `mru-spaces`? | B 중 | 최근 사용 순으로 Spaces 재정렬 |
| Dk | `expose-group-apps`? | B 중 | Mission Control의 앱별 창 묶기 |
| Dk | `workspaces-auto-swoosh` | B 중 | 앱 전환 시 해당 Space 이동 |
| Sp | `spans-displays` | B 상 | 모니터별 Space 분리와 반대 의미 가능, 로그아웃 시험 필요 |

### C. 문자 입력·편집

| 도메인 | 키 | 형식·위험 | 확인할 기능 |
|---|---|---|---|
| G | `NSAutomaticQuoteSubstitutionEnabled`? | B 중 | 스마트 따옴표, 코드 편집기 예외 |
| G | `NSAutomaticDashSubstitutionEnabled` | B 중 | 연속 하이픈 치환 |
| G | `NSAutomaticPeriodSubstitutionEnabled` | B 중 | 공백 두 번으로 마침표 입력 |
| G | `NSAutomaticCapitalizationEnabled` | B 중 | 문장 첫 글자 대문자 |
| G | `NSAutomaticTextReplacementEnabled` | B 중 | 텍스트 대치 사용 여부만, 사전 내용 제외 |
| G | `NSAutomaticInlinePredictionEnabled` | B 중 | 인라인 예측, 언어·기기 지원 확인 |
| G | `ApplePressAndHoldEnabled` | B 중 | 길게 눌러 악센트 선택과 키 반복 충돌 |
| G | `AppleKeyboardUIMode` | I 상 | 키보드 포커스 이동, 접근성 설정 우선 |

### D. 포인터·스크롤·키보드 하드웨어

| 도메인 | 키 | 형식·위험 | 확인할 기능 |
|---|---|---|---|
| G | `com.apple.swipescrolldirection` | B 중 | 자연스러운 스크롤, 마우스·트랙패드 공유 여부 |
| G | `com.apple.mouse.scaling` | R 중 | 마우스 이동 속도와 가속 |
| G | `com.apple.trackpad.scaling` | R 중 | 트랙패드 이동 속도 |
| G | `com.apple.mouse.doubleClickThreshold` | R 중 | 이중 클릭 간격 |
| G | `com.apple.keyboard.fnState` | B 중 | 표준 기능 키 우선 |
| Ta | `TrackpadRightClick` | B 중 | 보조 클릭, 기기별 동작 |
| Ta | `FirstClickThreshold` | I 중 | 클릭 압력 단계, Force Touch 필요 |
| Ta | `TrackpadPinch` | B 중 | 두 손가락 확대·축소 |

### E. 외관·창·애니메이션

| 도메인 | 키 | 형식·위험 | 확인할 기능 |
|---|---|---|---|
| G | `AppleShowScrollBars`? | S 하 | 자동·스크롤 중·항상 표시 |
| G | `AppleScrollerPagingBehavior` | B 중 | 스크롤 막대 클릭 시 페이지 이동 방식 |
| G | `AppleInterfaceStyle` | S 중 | 다크 모드, 밝은 모드가 키 부재인지 확인 |
| G | `AppleInterfaceStyleSwitchesAutomatically` | B 중 | 시간대별 자동 외관, 단일 테마 키와 충돌 |
| G | `AppleActionOnDoubleClick` | S 중 | 제목 막대 이중 클릭 동작 |
| G | `NSWindowResizeTime` | R 중 | 창 크기 변경 애니메이션, 무시될 수 있음 |
| Ua | `reduceMotion` | B 상 | 동작 줄이기, 손쉬운 사용 UI로 안내 |
| Ua | `increaseContrast` | B 상 | 대비 증가와 투명도 연동, UI로 안내 |

### F. 캡처·시계·화면 공유

| 도메인 | 키 | 형식·위험 | 확인할 기능 |
|---|---|---|---|
| Sc | `type`? | S 중 | PNG·JPEG 등 실제 파일 형식과 투명도 |
| Sc | `show-thumbnail` | B 하 | 캡처 뒤 플로팅 축소판 |
| Sc | `include-date` | B 중 | 파일명 날짜 포함과 중복 이름 처리 |
| Sc | `name` | S 중 | 캡처 파일명 접두어, 개인 문자열 기록 제외 |
| Sc | `target` | S 상 | 파일·클립보드 등 대상, 캡처 유실 방지 위해 안내만 |
| Cl | `ShowDayOfWeek` | B 하 | 요일 표시, 지역별 형식 |
| Cl | `ShowDate` | I 하 | 날짜 표시 조건, 구버전 형식 차이 확인 |
| `com.apple.notificationcenterui` | `bannerTime` | R 중 | 과거 배너 지속 시간 키, 현재 미지원 가능성 높아 보류 |

### G. 데스크탑·Stage Manager·창 배치

| 도메인 | 키 | 형식·위험 | 확인할 기능 |
|---|---|---|---|
| F | `ShowHardDrivesOnDesktop` | B 하 | 내장 디스크 아이콘 |
| F | `ShowExternalHardDrivesOnDesktop` | B 중 | 외장 디스크 아이콘, 볼륨명 노출 주의 |
| F | `ShowMountedServersOnDesktop` | B 상 | 연결 서버 표시, 이름 수집 금지 |
| F | `ShowRemovableMediaOnDesktop` | B 중 | 이동식 미디어 아이콘 |
| WM | `GloballyEnabled` | B 중 | Stage Manager 전환 |
| WM | `EnableStandardClickToShowDesktop` | B 중 | 배경화면 클릭 시 데스크탑 보기 |
| WM | `EnableTilingByEdgeDrag` | B 중 | 창을 가장자리로 끌어 타일 배치, 15 이상부터 조사 |
| WM | `EnableTiledWindowMargins` | B 하 | 타일 사이 여백, 15 이상부터 조사 |

### H. 기본 앱·문서·개발 도구

| 도메인 | 키 | 형식·위험 | 확인할 기능 |
|---|---|---|---|
| `com.apple.TextEdit` | `RichText` | I 중 | 새 문서의 일반·서식 텍스트, Bool 여부도 검증 |
| `com.apple.TextEdit` | `PlainTextEncoding` | I 상 | 열기 인코딩, 한글 손상 가능성으로 안내만 |
| `com.apple.TextEdit` | `PlainTextEncodingForWrite` | I 상 | 저장 인코딩, 원본 파일로 시험 금지 |
| `com.apple.ActivityMonitor` | `ShowCategory` | I 중 | 표시 프로세스 범위, 목록 자체 수집 금지 |
| `com.apple.ActivityMonitor` | `IconType` | I 하 | Dock 아이콘에 자원 지표 표시 |
| `com.apple.dt.Xcode` | `ShowBuildOperationDuration` | B 하 | 빌드 시간 표시, Xcode 버전별 확인 |
| `com.apple.Terminal` | `SecureKeyboardEntry` | B 상 | 보안 키보드 입력, 앱 메뉴 안내만 |
| `com.apple.DiskUtility` | `DUDebugMenuEnabled` | B 상 | 과거 디버그 메뉴 키, 최신 OS 미지원 가능. 쓰기 제외 |

## 5. 선택·검증·복원의 제품 규칙

**제안 화면**: 검색 결과마다 `현재 앱 / chezmoi 75·76 / 외부 앱 / 조사 후보`, 도메인과 호스트, 저장 형식과 유효 형식, 관리 여부, 영향받는 앱, 반영 시점, 마지막 검증 빌드를 함께 표시한다. 첫 필터는 ‘지금 안전하게 변경 가능’이다. 조회 불가·키 없음·형식 충돌·관리됨·미지원·동작 미검증을 서로 다른 상태로 둔다. 미확인을 꺼진 스위치로 그리지 않는다.

1. **소유자 결정**: 프로필과 정적 선언을 먼저 대조한다. 전역·Finder 중복은 현재 범위와 우선순위를 보여 주고 편집을 막는다. 사용자 선택 없이 로컬 재정의를 삭제하거나 dotfiles를 수정하지 않는다. 75·76에 남은 키는 다음 적용 시 원복될 수 있다고 표시한다. 실행 중인 앱, 관리 정책, 다른 호스트 범위, 겹치는 도구가 있으면 쓰기 대신 해당 소유 화면으로 연결한다.
2. **시험 전 백업**: 실사용 계정이 아닌 복구 가능한 별도 계정·VM에서 한 번에 키 하나만 시험한다. 공식 UI에서 기능의 초기 상태를 확인한다. 현재 사용자·대상 호스트의 정확한 저장 도메인에서 **부재 여부, 원래 plist 형식과 원본, 적용 예정값, 빌드, 시각, 반영 대상**을 허용 목록에 한해 로컬 전용 저널에 원자적으로 저장한다. 백업 실패·비지원 형식이면 중단한다. 값이 민감하거나 구조 전체가 필요한 키는 애초에 제외한다. 도메인 전체 export/import, 원본 plist 직접 편집, 동기화 폴더·원격 로그 전송은 사용하지 않는다.
3. **의미 확인**: 시스템 설정 또는 대상 앱의 UI에서 A→B→A를 수행해 해당 키와 기능의 대응을 먼저 확인한다. 대상 앱의 정상 종료가 필요하면 작업 저장과 종료를 사용자에게 맡긴다. 격리 환경에서만 형식이 일치하는 단일 키 변경을 별도 승인받아 시험한다. 변경 직전 다시 읽어 미리보기와 다르면 취소한다. `defaults`의 무형식 인수는 문자열로 해석될 수 있어 형식 추론·셸 문자열 조립을 금지한다.
4. **세 단계 판정**: 저장 위치·자료형 일치 → 대상 앱의 유효값 일치 → 실제 UI 동작 및 재실행 후 지속 여부를 따로 기록한다. Dock은 자동 숨김 동작, Finder는 새 창·기존 폴더 차이, 입력은 한·영 및 외장 키보드, 캡처는 민감하지 않은 합성 화면으로 시험한다. 확인 전에는 ‘저장됨, 반영 미확인’이다. 반영을 위해 프로세스를 일괄 종료하거나 자동 로그아웃하지 않는다.
5. **복원**: 현재 저장 상태가 마지막으로 쓴 상태와 같을 때만 역순으로 복원한다. 원래 키가 없으면 **새로 만든 동일 범위의 그 키만 제거**하고, 있었다면 원래 형식과 값을 되돌린다. 도메인 단위 삭제와 추정 기본값 대입은 금지한다. 관리 전환·외부 변경·불명확한 중단은 자동 복원하지 않고 충돌을 표시한다. 중단된 저널을 다시 열어 적용 전·후·제3 상태를 구분하고, 저장·유효값·UI까지 재확인한 뒤 종료한다. 시간제 전원 요청은 자신의 요청 ID만 해제한다.
6. **승격 기준**: 첫 조사 순서는 `ShowPathbar`, `ShowStatusBar`, `show-recents`, `show-thumbnail`이다. 앞 세 개는 75 소유권 충돌이 해소되어야 한다. 각 OS에서 키 부재·명시값·잘못된 형식·정책 강제·외부 수정·재시작·중간 실패·복원 시험을 통과한 조합만 허용한다. 고위험 항목은 기능 검증에 성공해도 별도 설계 검토 없이는 안내 전용이다.

### OS·기기 검증 행렬

아래는 **실험 계획**이다. 현재 앱의 두 Bool 어댑터가 메이저 버전을 허용한다는 사실과 기능 검증 완료를 구분한다. `minimumOS = 14`만 보고 이후 모든 버전을 허용하지 않는다.

| macOS | 기존 두 키의 코드상 허용 | 이번 근거 | 출시 전 대상 |
|---|---|---|---|
| 13 이하 | 아니요, 앱 배포 하한 미만 | 없음 | 지원 범위 밖 |
| 14 Sonoma | 예 | 소스만 | 기본 Finder·Dock, 키 부재·복원, Intel/Apple Silicon 지원 기기, 타일링 후보 제외 |
| 15 Sequoia | 예 | 소스만 | 14 공통 항목 + 창 타일링, 다중 디스플레이, 기존 사용자 업그레이드 |
| 26 Tahoe | 예 | 소스만 | 외관·메뉴 막대 구조 변화, 접근성 조합, 검색 단축키와 외부 런처 공존 |
| 27 | 예 | 27.3/26C62 arm64에서 형식 4개만 관측 | 정수·실수 충돌, 전역 대 Finder 우선순위, 구조 변경 및 이전 버전에서 이관 |
| 그 외 메이저·검증되지 않은 조합 | 두 키의 명시 목록 외 메이저는 거부 | 없음 | 신규 쓰기 기본 차단, 안내·재검증만 제공 |

공통 시험 축: 깨끗한 계정과 업그레이드 계정, 비관리와 정책 강제, 내장·외장 입력 장치, 배터리 유무, 모니터 1·2대, 한국어·영어, 데스크탑·서버 프로필. 결과에는 `OS 빌드 × 대상 앱 버전 × 도메인·범위 × 키 × 형식 × 동작 × 복원 × 검증일`만 남기고 개인값·경로·앱 목록은 제외한다. VM으로 확인할 수 없는 트랙패드·전원 항목은 실기기 검증 전까지 보류한다.

## 6. 검증 자료와 제외선

- 로컬 `man defaults` 및 [Apple: 환경설정 도메인과 검색 순서](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/UserDefaults/AboutPreferenceDomains/AboutPreferenceDomains.html), [CFPreferencesCopyValue](https://developer.apple.com/documentation/corefoundation/cfpreferencescopyvalue(_:_:_:_:)), [CFPreferencesAppValueIsForced](https://developer.apple.com/documentation/corefoundation/cfpreferencesappvalueisforced(_:_:)): 저장 범위·강제 정책 판정의 기준. API 문서는 개별 비공개 키의 지원 목록이 아니다.
- [Apple Mac 사용 설명서](https://support.apple.com/ko-kr/guide/mac-help/welcome/mac), [Apple Safari 사용 설명서](https://support.apple.com/ko-kr/guide/safari/welcome/mac), [Apple 플랫폼 배포](https://support.apple.com/ko-kr/guide/deployment/welcome/web): 해당 OS의 공개 UI·관리 정책을 먼저 확인한다. 제품에서는 임의의 비공개 설정 URL보다 사용자가 찾을 수 있는 메뉴 경로를 함께 제공한다.
- [nix-darwin의 defaults 모듈](https://github.com/nix-darwin/nix-darwin/tree/master/modules/system/defaults), [macOS defaults 카탈로그](https://macos-defaults.com/), [mathiasbynens/dotfiles의 과거 macOS 예시](https://github.com/mathiasbynens/dotfiles/blob/main/.macos): 후보 이름·형식·역사적 차이 교차 조사용. 외부 스크립트 실행이나 최신 OS 지원의 근거로 사용하지 않는다.

**제품에서 제외**: 임의 명령 입력, 관리자 전역 덮어쓰기, TCC·MDM 우회, SIP·Gatekeeper·FileVault·방화벽 비활성화, 인증·잠금 완화, 계정·최근 기록·클립보드·등록 앱 목록 수집, 비공개 프레임워크 호출, 전체 plist 치환. 설정을 바꿀 수 없을 때는 이유와 공식 UI 경로를 제공하는 것이 완료 조건이다.
