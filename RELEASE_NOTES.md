# PlusCodex v1.3.0

**첫 메뉴 준비 시간이 146ms에서 14ms로 줄었습니다.** 진행 중인 작업의 첫 상태 응답을 놓쳤을 때는 약 30초 걸리던 재요청을 2초 만에 시작합니다.

## 더 빠른 메뉴 막대

- 설정창은 처음 열 때 준비합니다. 메뉴를 연달아 열면 방금 확인한 사용량을 재사용하고, 계정이 바뀌면 바로 다시 조회합니다.
- 아이콘의 회전은 24프레임, 초당 16회로 유지됩니다. 회전 프레임은 숫자 부분을 공유해 저장 공간을 줄였고, 화면이 잠들면 표시 갱신을 멈춥니다.
- 작업 목록을 훑거나 스크롤해도 회색 강조는 포인터 아래 한 줄에만 남습니다.

## 작업과 알림을 더 정확하게

- 첫 작업 상태 응답이 누락되면 빠르게 다시 요청합니다. 기록에서 작업이 끝난 것을 먼저 확인할 수 있는 경우에는 완료 상태도 더 일찍 복구합니다.
- 이전 작업의 승인 요청이 다음 작업의 완료 알림을 막던 문제를 수정했습니다. 같은 초에 이어진 작업도 실행 순서가 확인되면 읽음으로 올바르게 처리합니다.

## 오래 켜 두는 앱을 위해

- 작업 기록을 주기적으로 확인할 때 생기는 임시 객체를 조회가 끝날 때마다 정리합니다. 가상 작업 5개를 10만 번 조회한 테스트에서 누적 추가 할당량이 **259.5 MiB에서 10.7 KiB**로 줄었습니다.
- Gemini 대화 300개를 처리하는 CPU 시간이 **192ms에서 73ms**로 줄었습니다. 꺼 둔 서비스의 설치·로그인 상태도 백그라운드에서 반복 확인하는 횟수를 줄였습니다.

> 성능 수치는 v1.2.9와 v1.3.0 출시 전 빌드를 같은 입력으로 비교한 결과입니다. 첫 메뉴 준비는 각 8회, Gemini 대화 처리는 각 12회의 중앙값입니다.

## 설치 및 업데이트

메뉴 막대의 PlusCodex 아이콘을 우클릭하고 **업데이트 확인…**을 선택하세요. Apple Silicon Mac과 macOS 14 이상을 지원합니다. [PlusCodex-1.3.0.dmg 다운로드](https://github.com/hyxx-su/PlusCodex/releases/download/v1.3.0/PlusCodex-1.3.0.dmg)

PlusCodex v1.x는 베타입니다. 이 배포본은 Apple Development 인증서로 서명했으며 Apple 공증은 적용되지 않았습니다.

## English

- **The first menu is ready in 14 ms, down from 146 ms.** Settings loads on demand, and rapid menu reopens can reuse a fresh usage reading from the same account.
- When the first task status goes missing, PlusCodex requests it again in **2 seconds instead of 30**. Approvals from a previous turn no longer block completion alerts for the next one. Read status follows verified turn order even when two turns start in the same second.
- Temporary objects are released after each history check. In a test that checked five tasks 100,000 times, the additional allocations left in memory fell from **259.5 MiB to 10.7 KiB**.
- Processing 300 Gemini conversations took **73 ms of CPU time, down from 192 ms**. The menu bar spinner keeps its 24 frames at 16 fps, and hovering highlights one task row at a time.
- These are targeted comparisons between v1.2.9 and the pre-release build. Choose **Check for Updates…** from the menu bar icon. Requires Apple Silicon and macOS 14 or later. Signed with Apple Development. This build has no Apple notarization.

---

# PlusCodex v1.2.9

Codex 자동 깨우기가 Plus와 Pro 요금제에 맞춰 동작하고, 예정보다 일찍 초기화된 한도도 확인합니다.

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 기존 앱에서 업데이트할 수 있도록 GitHub Latest로 제공합니다.

## 주요 변경사항

- 자동 깨우기를 켜면 Plus는 5시간 한도, Pro는 주간 한도가 초기화될 때 Codex를 깨웁니다. 예정보다 일찍 초기화된 경우에도 사용량을 두 번 확인합니다.
- 이전 사용량이 잠시 다시 표시되거나 깨우기 준비 중 직접 작업을 시작한 경우, 불필요한 깨우기 메시지를 줄였습니다.
- 여러 작업의 상태를 확인하고 메뉴에 표시할 때 반복 계산을 줄였습니다.
- 메뉴 하단의 설정과 종료 버튼을 간결하게 바꿨습니다. 마우스를 올려도 배경색이 바뀌지 않으며 기존 단축키는 그대로 사용할 수 있습니다.

## 설치 및 업데이트

- 기존 사용자는 메뉴 막대 아이콘을 우클릭한 뒤 ‘업데이트 확인…’을 선택하세요. 자동 확인 안내에서도 ‘업데이트 설치’를 선택할 수 있습니다.
- 수동 설치는 [PlusCodex-1.2.9.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.9/PlusCodex-1.2.9.dmg)를 이용하세요.
- Apple Silicon Mac과 macOS 14 이상을 지원합니다.

## 알려진 제한 사항

- 자동 깨우기는 설정에서 켜야 하며 Codex 사용량을 소모합니다. API 키 모드에서는 동작하지 않습니다.
- 네트워크 상태나 사용량 정보에 따라 초기화 확인이 늦어질 수 있습니다.
- 이 배포본은 Apple Development 서명을 사용합니다. Developer ID 서명과 Apple 공증은 적용되지 않았습니다.

## English

- With automatic wake-up enabled, PlusCodex uses the five-hour limit for Plus and the weekly limit for Pro. It checks usage twice to confirm an early reset.
- PlusCodex avoids unnecessary wake-up messages when an older reading reappears or you start working while a wake-up is being prepared.
- Tracking and displaying multiple tasks now requires fewer repeated calculations.
- Settings and Quit have a more compact layout. Hovering keeps the background unchanged, and both keyboard shortcuts still work.
- Automatic wake-up uses Codex quota and is unavailable in API key mode. Delayed usage reports can delay confirmation.
- Choose Check for Updates… from the menu bar icon’s context menu. Requires Apple Silicon and macOS 14 or later. Apple Development signed, without Developer ID signing or Apple notarization.

---

# PlusCodex v1.2.8

OpenAI API 키로 로그인한 Codex에서도 작업 상태와 완료·승인 알림을 확인할 수 있습니다.

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 기존 앱에서 업데이트할 수 있도록 GitHub Latest로 제공합니다.

## 주요 변경사항

- OpenAI API 키로 Codex에 로그인하면 메뉴 막대에 ‘API’가 표시됩니다. 진행 중인 작업을 확인하고 완료·승인 알림을 받을 수 있습니다.
- ‘API 사용량 보기’를 누르면 OpenAI 사용량 페이지가 열립니다. API 키 모드에서는 구독 한도 알림과 자동 깨우기를 잠시 끄고, ChatGPT로 돌아오면 기존 설정을 복원합니다.
- 계정을 바꿀 때 이전 작업과 알림이 섞이는 문제를 줄이고, 오래 걸리는 작업도 진행 중인 동안 강조 표시를 유지합니다.
- 사용량 조회가 늦어지면 최근 조회 결과와 재시도 상태를 구분해 표시합니다. Claude와 Gemini의 조회 제한 처리도 개선했습니다.
- 첫 실행 시 macOS에서 알림 권한을 바로 요청합니다. 전체 화면에서 설정 창이 뒤로 가는 문제도 수정했습니다.

## 설치 및 업데이트

- 기존 사용자는 메뉴 막대 아이콘을 우클릭한 뒤 ‘업데이트 확인…’을 선택하세요. 자동 확인 안내에서도 ‘업데이트 설치’를 선택할 수 있습니다.
- 수동 설치는 [PlusCodex-1.2.8.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.8/PlusCodex-1.2.8.dmg)를 이용하세요.
- Apple Silicon Mac과 macOS 14 이상을 지원합니다.

## 알려진 제한 사항

- API 키 모드에서는 현재 로그인 이후 시작한 것으로 확인되는 Codex 데스크톱 작업을 표시합니다. 채팅 생성 시점을 확인할 수 없으면 제목을 ‘Codex 채팅’으로 표시합니다.
- 이 배포본은 Apple Development 서명을 사용합니다. Developer ID 서명과 Apple 공증은 적용되지 않았습니다.

## English

- Sign in to Codex with an OpenAI API key to see ‘API’ in the menu bar, track running tasks and receive completion and approval notifications.
- Choose View API usage to open the OpenAI dashboard. Subscription alerts and automatic wake are paused in API key mode. Your preferences return when you switch back to ChatGPT.
- Task and notification handling is more reliable when switching accounts. Long-running tasks stay highlighted while in progress.
- Recent usage is labeled when a refresh is delayed. Rate limit handling has improved for Claude and Gemini.
- PlusCodex now uses the macOS notification prompt directly on first launch. Settings also stays in front in full-screen spaces.
- API key mode tracks verified Codex desktop tasks from the current session. Unverified chat titles are hidden.
- Choose Check for Updates… from the menu bar icon’s context menu. Requires Apple Silicon and macOS 14 or later. Apple Development signed, without Developer ID signing or Apple notarization.

---

# PlusCodex v1.2.7

메뉴 막대에서 업데이트를 직접 확인하고, 건너뛴 버전도 다시 설치할 수 있습니다.

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 기존 앱에서 업데이트할 수 있도록 GitHub Latest로 제공합니다.

## 주요 변경사항

- 메뉴 막대 아이콘을 우클릭하면 ‘설정…’ 바로 아래에서 ‘업데이트 확인…’을 선택할 수 있습니다.
- 이전에 건너뛴 버전도 수동으로 다시 확인할 수 있습니다. 자동 확인이 진행 중이면 끝난 뒤 수동 확인을 이어갑니다.

## 설치 및 업데이트

- 기존 앱은 자동으로 새 버전을 확인합니다. 안내가 뜨면 ‘업데이트 설치’를 선택하세요.
- 수동 설치는 [PlusCodex-1.2.7.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.7/PlusCodex-1.2.7.dmg)를 이용하세요.
- Apple Silicon Mac과 macOS 14 이상을 지원합니다.

## 알려진 제한 사항

- 이 배포본은 Apple Development 서명을 사용합니다. Developer ID 서명과 Apple 공증은 적용되지 않았습니다.

## English

- Choose Check for Updates… below Settings… in the menu bar icon’s context menu.
- Manual checks can find previously skipped versions. A manual check requested during a background check runs when the updater is ready.
- Existing installations check for the update automatically and install it after you select Install Update.
- Requires Apple Silicon and macOS 14 or later. Apple Development signed, without Developer ID signing or Apple notarization.

---

# PlusCodex v1.2.6

Codex의 진행 중인 작업과 완료·승인 알림을 더 정확하게 표시하고, 작업 상태를 확인할 때 쓰는 CPU와 메모리를 줄였습니다.

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 기존 앱에서 업데이트할 수 있도록 GitHub Latest로 제공합니다.

## 주요 변경사항

- 이전 계정에서 만든 채팅을 현재 계정으로 재개했을 때 진행 중인 작업이 빠지는 문제를 수정했습니다. 긴 작업 기록을 확인하는 중에도 새로운 완료 상태를 먼저 반영합니다.
- 같은 채팅에서 연이어 끝난 작업의 완료 알림 누락과 이미 끝난 작업의 중복 알림을 수정했습니다. 읽음 상태도 해당 작업에만 적용합니다.
- 일반 질문과 승인 요청이 겹쳐도 승인을 표시합니다. 같은 계정에서 재실행하면 미읽음 알림을 보존하고, 계정을 바꾸면 이전 계정의 알림을 정리합니다.
- 긴 채팅의 작업 상태를 확인하는 테스트에서 CPU 시간은 약 94%, 최대 메모리는 약 60% 줄었습니다. 주기적으로 작업 상태를 확인하는 CPU 시간도 약 62% 줄었습니다.

성능 수치는 작업 기록 판독기를 개선하기 전과 후에 같은 데이터로 7회 측정한 중앙값입니다.

## 설치 및 업데이트

- 기존 앱은 PlusCodex의 업데이트 안내를 이용하세요.
- 수동 설치는 [PlusCodex-1.2.6.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.6/PlusCodex-1.2.6.dmg)를 이용하세요.
- Apple Silicon Mac과 macOS 14 이상을 지원합니다.

## 알려진 제한 사항

- 작업 상태 복구는 로컬에 기록된 Codex 데스크톱 작업을 대상으로 합니다. 승인·입력 대기의 세부 상태는 실시간 연결이 필요합니다.
- 이전 버전이 이메일만으로 저장한 읽음 표시는 워크스페이스를 식별할 수 없어 이관하지 않습니다.
- 이 배포본은 Apple Development 서명을 사용하며, Developer ID 서명과 Apple 공증은 적용되지 않았습니다.

## English

- Detect active work when the current account resumes a chat created under an older account. New completions take priority while long task histories are being read.
- Handle consecutive completions in the same chat and apply read receipts to the corresponding turn. Stale completions no longer trigger a second notification.
- Show approval requests alongside ordinary questions. Preserve unread notifications when reopening the same workspace and clear old notifications after switching accounts.
- In task-reader benchmarks, checking a long chat used about 94% less CPU time and 60% less peak memory. Periodic history checks used about 62% less CPU time.
- Performance figures are medians from seven runs of the same task-reader benchmark before and after optimization.
- Recovery covers locally recorded Codex desktop tasks. Detailed approval requests require the live connection. Older email-only read receipts cannot be assigned to a workspace.
- Requires Apple Silicon and macOS 14 or later. Apple Development signed, without Developer ID signing or Apple notarization.

---

# PlusCodex v1.2.5

Codex 작업 상태가 멈춰 보이는 경우를 줄이고, 완료와 읽음 상태의 반영을 앞당겼습니다. 전체 화면에서 연 설정 창과 선택 목록이 같은 데스크탑에서 동작하도록 수정했습니다.

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 기존 앱의 업데이트 경로를 유지하기 위해 GitHub Latest로 제공합니다.

## 주요 변경사항

- Codex의 로컬 작업 기록이 갱신되지 않으면 세션 로그에서 작업 상태를 복구하고, 확인한 완료가 다시 진행 중으로 표시되지 않도록 했습니다.
- 이전 계정에서 만든 채팅도 현재 Codex 데스크톱 세션에서 재개한 것이 확인되면 작업 상태를 표시합니다.
- 로컬 DB 변경을 감지해 완료와 읽음 상태를 바로 다시 확인합니다. 주기 조회도 보조 수단으로 사용합니다.
- 기존 Codex 연결에서 승인 요청 목록의 변경을 처리하고, 전체 상태를 다시 요청하는 횟수를 줄입니다.
- 다른 앱이 전체 화면인 데스크탑에서도 메뉴 막대로 연 설정 창의 언어·깨우기 모델·알림 소리 목록을 선택할 수 있습니다.

## 설치 및 업데이트

- 기존 앱은 앱 내 업데이트 확인을 이용하세요.
- 수동 설치는 [PlusCodex-1.2.5.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.5/PlusCodex-1.2.5.dmg)를 이용하세요.
- Apple Silicon Mac과 macOS 14 이상을 지원합니다.

## 알려진 제한 사항

- 작업 감지 복구는 로컬에 기록되는 Codex 데스크톱 작업을 대상으로 합니다. 승인·입력 대기의 실시간 세부 상태는 기존 연결에서 확인할 수 있습니다.
- 이 배포본은 Apple Development 서명을 사용합니다. Developer ID 서명과 Apple 공증은 적용되지 않습니다.

## English

- Recover task state from local session logs when the Codex history database stops updating, and preserve confirmed completion across subsequent checks.
- Show tasks from older-account chats once the current Codex desktop session is verified to have resumed them.
- Refresh completion and read state on local database changes, with periodic polling as a fallback.
- Apply incremental approval-request updates on the legacy Codex connection to reduce full state requests.
- Open language, wake model, and notification sound pickers alongside Settings in another app’s full-screen Space.
- Recovery covers locally recorded desktop tasks. Detailed approval and input-wait states require the legacy connection.
- Requires Apple Silicon and macOS 14 or later. Apple Development signed, without Developer ID signing or Apple notarization.

---

# PlusCodex v1.2.4

최근 Codex 업데이트 이후 진행 중인 작업이 표시되지 않거나 작업 완료 알림이 오지 않는 문제를 개선했습니다.

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 기존 앱의 업데이트 경로를 유지하기 위해 GitHub Latest로 제공합니다.

## 주요 변경사항

### Codex 작업 감지

- 기존 작업 감지 연결을 사용할 수 없으면 Codex의 로컬 작업 상태·읽음 기록을 읽기 전용으로 확인
- 실행 중인 작업과 정상 완료·실패·중단을 구분하고 기존 연결을 사용하는 Codex도 계속 지원
- 조회 사이 다음 작업이 시작돼도 직전에 관측한 작업의 종료 확인
- 현재 작업과 일치하는 읽음 기록이 확인될 때만 해당 알림 정리

### 계정 전환 및 안정성

- 알려진 다른 계정의 작업을 제외하고 계정 전환 전 관측 상태와 지연된 콜백의 혼입 방지
- 소유자 정보가 없는 기존 로컬 채팅은 현재 앱 실행·계정 관측 범위로 제한
- 오래된 실행 기록이나 DB 조회 실패를 작업 완료로 처리하지 않음
- 대화 본문이나 인증 토큰을 읽지 않고 제목·작업 식별자·상태·시각·계정 식별자만 사용

## 설치 및 업데이트

- 기존 앱: 앱의 업데이트 확인 기능 이용
- 수동 설치: [PlusCodex-1.2.4.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.4/PlusCodex-1.2.4.dmg)
- 지원 환경: Apple Silicon Mac, macOS 14 이상
- 기존 설정과 저장된 깨우기 채팅 유지

## 알려진 제한 사항

- 새 복구 경로는 Codex가 실행 중이고 계정 메타데이터를 확인할 수 있을 때 약 2초 간격으로 동작
- 로컬에 기록되는 데스크톱 작업이 대상이며 모든 원격·클라우드 작업 감지를 보장하지 않음
- 복구 경로에서는 승인·입력 대기의 실시간 세부 상태를 제공하지 않음
- 기록이 120초 넘게 갱신되지 않은 실행 작업은 상태 미확인으로 표시하며, 이를 완료로 판단하지 않음
- 내부 DB 형식에 의존하므로 향후 Codex 업데이트에 추가 대응이 필요할 수 있음
- 자동 깨우기 연결은 이번 수정 범위에 포함되지 않음
- 다른 Mac의 실제 설치·업데이트와 실제 알림음 청취는 별도 확인 필요
- 이 배포본은 Apple Development 서명이며 **Developer ID 서명·Apple 공증은 적용되지 않음**
- Sparkle 업데이트 서명은 업데이트 파일과 피드의 무결성을 검증하며 Apple 공증을 대체하지 않음

## English

- Restore task detection using read-only local lifecycle and read-state metadata when Codex's legacy activity connection is unavailable.
- Preserve the legacy connection path and distinguish completion, failure and interruption.
- Resolve previously observed turns even when another turn starts between polls; clear notifications only for matching read receipts.
- Exclude known other-account records and invalidate previous-account observations and delayed callbacks. Limit shared legacy records to the current desktop/account observation window.
- Do not read conversation bodies or authentication tokens. Use only titles, identifiers, status, timestamps and account metadata.
- The fallback checks approximately every two seconds while Codex is running and account metadata is available. It covers locally recorded desktop tasks, not all remote/cloud sessions.
- Detailed approval/input-waiting state is unavailable. Running records unchanged for over 120 seconds become unconfirmed, not completed.
- Future Codex database changes may require further compatibility updates. Automatic wake is outside this change.
- Installation on other Macs and actual notification audio require separate verification.
- Versions v1.0.0 through v1.9.9 are beta releases. This release remains Latest to preserve the update path.
- Apple Silicon and macOS 14 or later. Apple Development signed; no Developer ID signing or Apple notarization.

---

# PlusCodex v1.2.3

최신 Codex에서 진행 중인 작업을 감지하지 못하는 문제와 알림음 테스트가 소리 없이 표시될 수 있는 문제를 개선했습니다.

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 기존 앱의 업데이트 경로를 유지하기 위해 GitHub Latest로 제공합니다.

## 주요 변경사항

### Codex 작업 감지

- 최신 Codex의 작업 상태 전달 형식에 대응해 진행 중인 작업 감지 복구
- 기존 형식과의 호환성 및 작업 완료·읽음 상태 처리 유지
- 확인되지 않은 프로토콜 버전은 계속 거부해 잘못된 상태 판단 방지

### 알림음 테스트

- 다른 알림음이 재생 중이면 테스트를 즉시 무음으로 표시하지 않고 최대 20초 동안 재시도
- 대기 중 테스트 취소 가능, 제한 시간 안에 재생할 수 없으면 안내 표시
- macOS 알림 소리 권한이 꺼져 있으면 시스템 설정 안내
- 일반 작업 알림의 소리 중복 방지 정책 유지

## 설치 및 업데이트

- 기존 앱: 앱의 업데이트 확인 기능 이용
- 수동 설치: [PlusCodex-1.2.3.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.3/PlusCodex-1.2.3.dmg)
- 지원 환경: Apple Silicon Mac, macOS 14 이상
- 기존 설정과 저장된 깨우기 채팅 유지

## 알려진 제한 사항

- 알림 소리는 macOS 알림 권한·집중 모드·출력 장치 설정에 영향을 받음
- 이번 Codex 호환성 수정은 작업 상태 감지에 해당하며, 최신 Codex의 자동 깨우기 데스크톱 연결은 별도 검증 필요
- 다른 Mac의 실제 설치·업데이트와 알림음 청취는 별도 확인 필요
- 이 배포본은 Apple Development 서명이며 **Developer ID 서명·Apple 공증은 적용되지 않음**
- Sparkle 업데이트 서명은 업데이트 파일과 피드의 무결성을 검증하며 Apple 공증을 대체하지 않음

## English

- Restore running-task detection with the latest Codex state protocol, while preserving older supported versions and read-state handling.
- Reject unverified protocol versions rather than interpreting them as supported activity data.
- Retry explicit sound tests for up to 20 seconds when another notification sound overlaps; cancellation remains available.
- Explain when a test cannot play and guide users to System Settings when notification sounds are disabled.
- Preserve normal task-notification overlap suppression, existing settings and saved wake chats.
- Notification audio depends on macOS permissions, Focus and output-device settings. Actual playback and installation on other Macs require separate verification.
- The Codex compatibility fix covers activity detection; the automatic-wake desktop bridge still requires separate verification against the latest Codex.
- Versions v1.0.0 through v1.9.9 are beta releases. This release remains Latest to preserve the existing update path.
- Apple Silicon and macOS 14 or later. Apple Development signed; no Developer ID signing or Apple notarization.

---

# PlusCodex v1.2.2

메뉴바 처리 비용과 읽은 작업의 알림 정리 지연을 줄이고, 설정 선택 버튼과 우클릭 메뉴를 개선했습니다.

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 기존 앱의 업데이트 경로를 유지하기 위해 GitHub Latest로 제공합니다.

## 주요 변경사항

### 성능

- 메뉴바 애니메이션 프레임을 재사용해 반복적인 화면 처리 비용 감소
- 기존 애니메이션 속도 유지, 표시 내용·화면 배율·외관이 바뀌면 프레임 갱신
- 변경되지 않은 완료 작업 기록의 반복 저장 감소

### 읽음 및 알림

- 읽음이 확인된 완료 작업의 알림을 운영체제 알림 목록 조회 완료 전부터 정리
- Antigravity로 전환했을 때 현재 채팅을 바로 확인하고, 읽음 확정을 위한 추가 확인 대기 단축
- 읽음 확인 시간과 작업 구분을 유지해 다른 채팅이나 새 작업의 알림이 함께 삭제되지 않도록 처리

### 메뉴바 및 설정

- 설정 선택 버튼의 글자·화살표를 눌렀을 때 메뉴가 열리지 않을 수 있는 문제 수정
- AI 메뉴바 아이콘 우클릭 메뉴에 아이콘 없는 **설정…** 추가, **PlusCodex 종료** 바로 위에 배치
- 모든 AI가 꺼진 상태의 PlusCodex 아이콘에도 우클릭 **설정… / PlusCodex 종료** 메뉴 추가
- 기본 PlusCodex 아이콘을 왼쪽 클릭하면 기존처럼 설정 열기

## 설치 및 업데이트

- 기존 앱: 앱의 업데이트 확인 기능 이용
- 수동 설치: [PlusCodex-1.2.2.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.2/PlusCodex-1.2.2.dmg)
- 지원 환경: Apple Silicon Mac, macOS 14 이상
- 기존 설정과 저장된 깨우기 채팅 유지

## 알려진 제한 사항

- 읽음 감지는 외부 앱의 상태 전달과 권한에 영향을 받으며 알림 정리 시점은 환경마다 다를 수 있음
- CPU 개선 폭은 실행 중인 작업·표시 내용·화면 환경에 따라 달라지며 일정한 감소율을 보장하지 않음
- 다른 Mac의 설치·업데이트와 모든 외부 앱 버전의 실사용 동작은 별도 확인 필요
- 이 배포본은 Apple Development 서명이며 **Developer ID 서명·Apple 공증은 적용되지 않음**
- Sparkle 업데이트 서명은 업데이트 파일과 피드의 무결성을 검증하며 Apple 공증을 대체하지 않음

## English

- Reuse menu-bar animation frames to reduce repeated rendering work.
- Avoid repeatedly saving unchanged completed-task records.
- Clear notifications sooner after a completed task is confirmed as read.
- Check the visible chat sooner when switching to Antigravity and shorten the follow-up confirmation wait.
- Fix settings pickers that may not open when their text or arrow is clicked.
- Add Settings above Quit in provider menu-bar context menus.
- Add Settings and Quit to the fallback PlusCodex icon’s context menu when all providers are disabled.
- Existing animation timing, settings and saved wake chats are preserved.
- Read detection depends on external app state and permissions. Notification cleanup timing and CPU improvements vary by environment.
- Versions v1.0.0 through v1.9.9 are beta releases. This release remains Latest to preserve the existing update path.
- Apple Silicon and macOS 14 or later. Apple Development signed; no Developer ID signing or Apple notarization.

---

# PlusCodex v1.2.1

초기화·만료 알림의 정확도를 높이고 사용량 화면의 반복 갱신 비용을 줄였습니다.

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 이번 버전도 베타이며, 기존 앱의 업데이트 경로를 유지하기 위해 GitHub Latest로 제공합니다.

## 주요 변경사항

### 초기화 및 만료 알림

- 최신 사용량 응답에서 초기화 주기와 사용량 변화를 함께 확인한 뒤 초기화 알림 발송
- 오래되거나 순서가 뒤바뀐 응답, 계정·플랜 변경 및 초기화 시각 보정으로 인한 잘못된 알림 방지
- 이전 버전에서 예약한 검증되지 않은 미래 알림 정리
- 최신 응답에서 남아 있는 초기화권을 확인한 뒤 만료 알림 발송
- 조회 실패·계정 변경·불완전한 정보에 따른 기존 알림 근거 정리

### 사용량 화면 및 갱신 성능

- 일반 사용량 패널을 재사용해 화면 갱신 시 반복 생성 감소
- 사용량 막대 애니메이션의 다시 그리기 범위를 줄여 날짜·문자 처리 비용 감소
- 변경되지 않은 메뉴바 제목·설정 미리보기·상태 문구의 불필요한 갱신 감소

## 설치 및 업데이트

- 기존 앱: 앱의 업데이트 확인 기능 이용
- 수동 설치: [PlusCodex-1.2.1.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.1/PlusCodex-1.2.1.dmg)
- 지원 환경: Apple Silicon Mac, macOS 14 이상
- 기존 설정과 저장된 깨우기 채팅 유지

## 알려진 제한 사항

- 초기화·만료 알림의 검증에는 앱 실행과 정상적인 사용량 조회가 필요함
- 서버의 초기화 반영이 늦거나 현재 상태를 확인할 수 없으면 잘못된 알림을 피하기 위해 알림을 생략할 수 있음
- 화면 처리 비용 감소를 확인했지만 실제 전체 앱의 백그라운드 CPU 사용량 감소는 확인하지 못함
- 알림 전달은 macOS 알림 권한·집중 모드·알림 스타일의 영향을 받음
- 다른 Mac의 실제 설치·업데이트와 서버 응답 지연을 포함한 실사용 동작은 별도 확인 필요
- 이 배포본은 Apple Development 서명이며 **Developer ID 서명·Apple 공증은 적용되지 않음**
- Sparkle 업데이트 서명은 업데이트 파일과 피드의 무결성을 검증하며 Apple 공증을 대체하지 않음
- PlusCodex는 OpenAI 또는 Google의 공식 앱이 아님

## English

- Validate reset cycles and usage changes against fresh usage responses before sending reset alerts.
- Reject stale or out-of-order responses and account, plan or deadline inconsistencies. Clear unverified future alerts from earlier versions.
- Confirm remaining reset credits in the latest response before sending expiry reminders.
- Reuse usage panels, redraw only animated progress-bar areas, and avoid updating unchanged menu-bar, preview and status text.
- Reset and expiry validation requires the app to be running and usage reads to succeed. Alerts may be skipped when the current state cannot be confirmed.
- Lower screen-update overhead was measured; lower overall background CPU usage has not been established.
- Versions v1.0.0 through v1.9.9 are beta releases. This release remains Latest to preserve the existing update path.
- Apple Silicon and macOS 14 or later. Apple Development signed; no Developer ID signing or Apple notarization.

---

# PlusCodex v1.2.0

Gemini 연동과 AI별 메뉴바 표시 커스텀을 추가했습니다.

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 이번 버전도 베타이며, 기존 앱의 업데이트 경로를 유지하기 위해 GitHub Latest로 제공합니다.

## 주요 변경사항

### Gemini 및 Antigravity

- Gemini 5시간·주간·Argon 사용량과 초기화 시간 표시
- Antigravity 작업 상태 및 완료·실패·확인 대기 알림 연동
- 현재 채팅 읽음 감지 및 읽은 작업의 알림 정리
- Antigravity 또는 Gemini CLI 로그인 상태 확인
- Gemini 활성화 시 손쉬운 사용 권한 안내, 허용 확인 후 자동 활성화
- 권한 요청 재시도와 설정 복귀 후 상태 갱신 개선

### 메뉴바 및 설정

- AI별 메뉴바 표시 형식과 실시간 미리보기 추가
- `{auto}%`, `{5h}% | {1w}%`, `{auto}% | {auto_time}` 등 자유로운 조합 지원
- Gemini의 `{argon}%`, `{argon_time}` 토큰 지원
- 기본값은 5시간 한도 우선, 없으면 주간 한도 선택
- 사용량의 사용한 양·남은 양 구분은 기존 설정에 적용
- 켜진 AI만 표시하고 아이콘·이름·도움말 정렬 개선
- 작은 호버 도움말에서 지원 토큰 확인·복사 및 빠른 선택 지원
- 입력창 복사·붙여넣기·실행 취소·다시 실행 개선

### 알림 및 안정성

- AI 알림 로고에 흰 배경 적용, Codex 로고는 검정으로 표시
- 설치·업데이트 후 필요한 권한 안내 개선
- 로컬 개발 빌드의 인증서 서명 선택을 일관되게 유지하도록 개선
- PR 빌드, 36개 회귀 테스트 및 필수 CI 검사 추가
- 메뉴바 클릭 관련 비동기 회귀 테스트의 대기 조건 개선

## 설치 및 업데이트

- 기존 앱: 앱의 업데이트 확인 기능 이용
- 수동 설치: [PlusCodex-1.2.0.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.0/PlusCodex-1.2.0.dmg)
- 지원 환경: Apple Silicon Mac, macOS 14 이상
- 기존 설정과 저장된 깨우기 채팅 유지
- Gemini를 켜려면 macOS 손쉬운 사용 권한 필요. 권한은 사용자가 직접 허용
- 현재 채팅 감지 보조 기능은 채팅 주소와 UI 메타데이터를 확인하며 대화 본문을 읽거나 저장하지 않음

## 알려진 제한 사항

- AI 앱의 설치·로그인 상태, 제공되는 한도 및 외부 앱 버전에 따라 사용 가능한 값이 달라짐
- 알림 전달은 macOS 알림 권한·집중 모드·알림 스타일의 영향을 받음
- 알림 로고 표시 방식은 macOS 버전에 따라 달라질 수 있음
- 모든 플랜의 실제 계정, 다른 Mac의 설치·업데이트, 장시간 잠자기 복귀 동작은 별도 실사용 확인 필요
- 이 배포본은 Apple Development 서명이며 **Developer ID 서명·Apple 공증은 적용되지 않음**
- Sparkle 업데이트 서명은 업데이트 파일과 피드의 무결성을 검증하며 Apple 공증을 대체하지 않음
- PlusCodex는 OpenAI 또는 Google의 공식 앱이 아님

---

# PlusCodex v1.2.0-beta.1

이번 베타에서는 **작업 상태와 알림 동작을 개선하고, 사용량 표시와 패치노트 화면을 정리했습니다.**

PlusCodex의 **v1.0.0~v1.9.9는 베타 버전**입니다. 이번 버전도 기능·안정성·사용성을 확인하고 개선하는 베타 업데이트입니다.

### 개선된 점

- **작업 상태·알림 개선**
  - 처음 연결할 때 작업 정보를 받지 못한 경우 다시 확인해, 진행 중인 작업이 목록에서 누락되는 문제를 보완했습니다.
  - 완료된 작업을 읽으면 해당 작업의 알림도 알림센터에서 정리됩니다.
  - 다른 작업이나 읽음 확인 이후 도착한 알림이 함께 삭제되지 않도록 처리했습니다.
  - 진행 중인 작업의 화살표 아이콘에도 표시 애니메이션을 적용하고, 알림 버튼은 효과에서 제외했습니다.

- **사용량 표시 개선**
  - 메뉴 너비를 줄여 화면을 간결하게 정리했습니다.
  - 사용량 카드 오른쪽 아래에 초기화까지 남은 시간을 표시하며, 초기화 시각보다 연한 색상으로 구분합니다.
  - Codex의 Pro 등급을 **Pro 100 · Pro 200 · Pro 500**으로 표시합니다.

- **패치노트 화면 개선**
  - 정사각형 이미지 옆에 제목·핵심 요약·릴리즈 날짜를 배치했습니다.
  - 이미지 하단에 반투명 검정 배경과 흰색 버전을 표시합니다.
  - 요약과 상세 내용을 짧은 개조식으로 정리하고, 선택한 앱 언어에 따라 한국어 또는 영어만 표시합니다.
  - 하나의 항목을 열면 이전 항목이 자동으로 닫힙니다.
  - 펼치기·접기에 약 0.3초의 높이·투명도 전환 애니메이션을 적용했습니다.
  - 본문을 클릭하거나 선택할 때 글자 크기와 줄 간격이 바뀌는 문제를 수정했습니다.
  - 상세 내용 아래의 불필요한 여백을 줄였습니다.

## 설치 및 업데이트

기존 버전은 **앱의 업데이트 확인 기능**을 통해 v1.2.0-beta.1로 업데이트할 수 있습니다. 베타 버전이지만 기존 업데이트 경로를 유지하기 위해 GitHub의 Latest 릴리즈로 제공합니다.

수동 설치는 [PlusCodex-1.2.0-beta.1.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.2.0-beta.1/PlusCodex-1.2.0-beta.1.dmg)를 다운로드한 뒤 PlusCodex를 Applications 폴더로 옮겨 주세요.

업데이트해도 **기존 설정과 저장된 깨우기 채팅은 유지됩니다.**

macOS의 **‘동작 줄이기’** 설정이 켜져 있으면 패치노트 전환 애니메이션을 생략합니다.

### 지원 환경

- Apple Silicon Mac
- macOS 14 이상

PlusCodex는 OpenAI의 공식 앱이 아닙니다.
이 배포본은 ad-hoc 서명 빌드이며 **Apple Developer ID 서명·공증은 적용되지 않았습니다.** Sparkle 업데이트 서명은 업데이트 파일의 출처와 무결성을 검증하지만, Apple 공증을 대체하지 않습니다.

## 검증 및 알려진 제한 사항

전체 자동 테스트 **33개를 모두 통과**했습니다. 작업 상태 복구·읽음 알림 정리·사용량 표시·패치노트의 언어별 표시와 선택 서식·단일 펼치기·연속 클릭·애니메이션 검증을 포함합니다. 최종 DMG 무결성·재마운트 후 설치 화면, 앱 코드 서명과 Sparkle 업데이트 피드·ZIP의 공개키 서명 및 파일 길이도 확인했습니다.

다만 **세 Pro 등급의 실제 계정별 동작, 장시간 예약 알림 전달, 실제 알림센터에서의 읽음 연동 삭제, 다른 Mac에서의 설치·업데이트**는 추가 확인이 필요합니다.

---

# PlusCodex v1.1.9

이번 업데이트에서는 **작업 상태와 알림 표시를 개선하고, 메뉴바 및 설정 화면의 사용성을 다듬었습니다.**

### 개선된 점

- **작업 상태 및 알림 개선**
  - 표시할 작업이 없을 때 연결 복구 안내만 남던 현상을 수정했습니다.
  - 승인이나 입력을 기다리는 작업을 완료로 잘못 판단하지 않도록 보완해, 승인 알림과 작업 완료 알림이 함께 표시되는 경우를 줄였습니다.

- **메뉴바 동작 개선**
  - 메뉴바 아이콘을 한 번 눌렀을 때 마우스를 움직이고 놓아도 메뉴가 중복으로 열리거나 닫히지 않도록 수정했습니다.
  - 아이콘을 우클릭하면 제공자 끄기와 함께 **PlusCodex 종료**도 선택할 수 있습니다.

- **설정 및 패치노트 개선**
  - 설정에 버전별 패치노트 페이지를 추가했습니다. 배너와 업데이트 요약을 표시하고, 항목을 누르면 상세 내용을 펼쳐볼 수 있습니다.
  - 패치노트 페이지의 위쪽 여백과 스크롤 동작을 알림 페이지에 맞췄습니다.
  - 디스코드 메뉴 항목을 제공자 메뉴에서 제거하고 설정 하단에 **디스코드 커뮤니티** 버튼을 추가했습니다.
  - 설정 창의 앱 표시 정책을 정리했습니다. 창을 닫으면 메뉴바 앱 상태로 돌아가며, Dock의 고정·최근 항목은 macOS 설정에 따라 남을 수 있습니다.

- **표시 및 접근성 개선**
  - 영어 사용량 화면에서 `Remaining` 문구가 두 줄로 나뉘던 문제를 수정했습니다.
  - 마우스를 올렸을 때 나타나던 불필요한 설명을 줄이고 필요한 안내는 접근성 설명으로 유지했습니다.

## English

This update improves task-state and notification handling, menu-bar interaction, and the settings experience.

### Improvements

- **Task state and notifications**
  - Removed the recovery-only status shown when there are no tasks.
  - Approval/input waits and unconfirmed task states are no longer treated as completion, reducing overlapping approval and completion alerts.
- **Menu-bar behavior**
  - Fixed press/drag/release handling so a single click does not reopen or dismiss the menu twice.
  - Provider context menus now include **Quit PlusCodex**.
- **Settings and patch notes**
  - Added versioned patch notes with a banner, summaries, expandable details, and scrolling aligned with Notifications.
  - Moved Discord access from provider menus to a **Discord Community** button in the settings footer.
  - Refined app visibility when settings open and close. Pinned or recent Dock entries remain controlled by macOS.
- **Display and accessibility**
  - Prevented English usage labels such as `Remaining` from wrapping onto two lines.
  - Removed unnecessary hover tooltips while retaining useful accessibility descriptions.

## 설치 및 업데이트

기존 버전은 앱의 업데이트 확인 기능으로 v1.1.9를 설치할 수 있습니다. 수동 설치는 [PlusCodex-1.1.9.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.1.9/PlusCodex-1.1.9.dmg)를 열고 PlusCodex를 Applications 폴더로 옮겨 주세요. 업데이트 후에도 기존 설정과 저장된 깨우기 채팅은 유지됩니다.

Apple Silicon Mac과 macOS 14 이상을 지원합니다. 이 배포본은 ad-hoc 서명되며 Apple Developer ID 서명·공증은 적용되지 않았습니다. PlusCodex는 OpenAI의 공식 앱이 아닙니다.

## 검증

전체 자동 테스트 33개를 통과했습니다. 작업 상태, 승인·완료 알림, 메뉴바 클릭 동작, Dock 표시 정책, 패치노트의 한국어·영어 표시와 스크롤 회귀 검사를 포함합니다. 최종 DMG 무결성, 앱 코드 서명, Sparkle 업데이트 피드·ZIP의 공개키 서명과 파일 길이도 확인했습니다.

다른 Mac에서의 실제 설치·업데이트, macOS 알림 전달, 장시간 메모리 안정성 및 잠자기 복귀 후 예약 실행은 별도 실사용 확인이 필요합니다. Dock의 고정 앱이나 최근 사용 항목 표시는 macOS 설정의 영향을 받을 수 있습니다.

---

# PlusCodex v1.1.8

- 로그인 상태에서 Plus에서 Pro로 변경했을 때 사용량 응답에 포함된 최신 플랜 정보를 우선 반영합니다. Pro 계열의 5시간 한도는 표시·초기화 알림 예약에서 제외하고, 정상 조회로 5시간 한도가 없어진 것이 확인되면 깨우기 대기 예약을 정리합니다. 주간 한도와 저장된 깨우기 채팅은 유지합니다.
- Pro의 첫 번째 한도를 무조건 ‘주간’으로 표시하던 처리를 제거했습니다. 실제 제공되는 한도 주기를 표시하며, Plus로 돌아왔을 때 과거 5시간 초기화 시각이 다시 사용되지 않도록 정리합니다.
- 메뉴를 열어 둔 상태에서도 5시간 카드가 추가·제거되면 메뉴 높이가 함께 갱신됩니다. 기존 메뉴와 뷰를 유지하며, 서로 다른 주기의 막대가 이어지는 잘못된 애니메이션을 방지합니다.

## English

- Prefer fresh plan metadata returned with usage limits when upgrading from Plus to Pro without signing out. Exclude five-hour windows from Pro usage display and reset reminders, and clear pending wake reservations when a successful read confirms the window is absent. Weekly limits and the saved wake chat are preserved.
- Removed the unconditional weekly label for the first Pro window. Display the actual reported period and discard obsolete five-hour anchors before returning to Plus.
- Resize the open menu when usage cards are added or removed without rebuilding the menu or dashboard view. Prevent percentage animations from blending unrelated quota periods.

## 설치 및 업데이트

기존 정식 버전은 게시 후 앱의 업데이트 기능으로 `v1.1.8`을 설치할 수 있습니다. 수동 설치는 [PlusCodex-1.1.8.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.1.8/PlusCodex-1.1.8.dmg)를 열고 PlusCodex를 Applications로 옮기세요. 기존 설정과 저장된 깨우기 채팅은 유지됩니다.

Apple Silicon Mac과 macOS 14 이상을 지원합니다. 이 배포본은 ad-hoc 서명되며 Apple Developer ID 서명·공증은 없습니다. PlusCodex는 OpenAI의 공식 앱이 아닙니다.

## 검증 범위 / Validation

최신 플랜 우선 적용, Pro 변형값 인식, Plus→Pro→Plus 전환 시 한도·초기화 기준·깨우기 예약 정리의 회귀 검사를 통과했습니다. 메뉴 카드 추가·제거와 높이 변경에 대한 회귀 테스트를 추가했습니다.

현재 검증 환경에서는 macOS GUI 테스트가 앱 등록 단계에서 중단되어 전체 테스트와 실제 열린 메뉴의 시각 검증은 완료하지 못했습니다. Pro $100·$200·$500의 실제 계정별 검증 및 실제 알림 전달은 별도 확인이 필요합니다. 메뉴 진입 시 업데이트 확인 동작은 유지했습니다.

Targeted decoding and scheduling regressions passed, including fresh-plan precedence, Pro variants, and Plus→Pro→Plus transitions. Added live-menu card and height regression checks. GUI tests stop during macOS application registration in the current environment, so the full suite and visual verification remain incomplete. Individual live Pro-tier accounts and actual notification delivery still require validation.

---

# PlusCodex v1.1.7

- 초기화권 만료 알림을 추가했습니다. 확인된 초기화권의 만료 전날 오전 9시(기기 현지 시간)에 알림을 예약하고, 계정 변경·초기화권 사용·만료·설정 변경에 맞춰 예약을 정리합니다. 같은 초기화권의 중복 알림을 방지하며, 초기화권 정보가 없거나 일부만 제공되어도 정상 사용량 조회는 유지합니다.
- 설정의 `작업 알림`을 새 작업의 완료 알림 기본값으로 적용합니다. 기본값을 꺼도 메뉴바에서 특정 작업의 알림을 켜면 해당 작업의 완료 알림을 받을 수 있습니다. 개별 선택은 해당 작업에 적용되고 다음 작업에는 기본값을 다시 사용합니다.
- 알림 권한 아래에 `알림 자동 정리` 토글을 추가했습니다. 기본값은 꺼짐이며, 켜면 이후 도착한 알림을 해당 알림의 재생 시간과 짧은 여유 시간이 지난 뒤 정리합니다. 알림센터 기록도 함께 삭제되며, 켜기 전에 있던 기록은 유지합니다. 앱 실행 중 동작하고, 끄면 진행 중인 조회 결과도 삭제에 사용하지 않습니다.
- 소리 중복 방지 처리에서 만료된 예약의 보조 정보가 계속 쌓일 수 있는 부분을 수정했습니다. 자동 정리는 타이머와 조회를 각각 하나로 제한하고, 오래된 알림은 작업 큐로 넘기기 전에 제외합니다. 설정 검색·스크롤·라이트/다크 모드도 함께 점검했습니다.

## English

- Added reset-credit expiry reminders for 9 AM on the day before expiry in the device's local time. Reservations follow account changes, redemption, expiry, and settings. Duplicate reminders are prevented, and missing or partial credit metadata does not break normal usage reads.
- The Task notifications setting now controls the default for new tasks. Enabling an individual task in the menu bar permits its completion notification even when the default is off. Per-task choices do not carry over to the next task.
- Added an optional Auto-clear notifications switch below notification permissions. It defaults to off and removes subsequently delivered notifications after their recorded playback duration plus a short grace period. Notification Center history is also removed; older history is preserved. Cleanup runs while the app is running, and disabling it invalidates outstanding cleanup results.
- Fixed retention of expired sound-reservation metadata. Automatic cleanup uses one timer and one outstanding query, filtering historical notifications before handing them to the main queue. Settings search, scrolling, and light/dark appearance were also checked.

## 설치 및 업데이트

기존 정식 버전은 앱의 업데이트 기능으로 `v1.1.7`을 설치할 수 있습니다. 수동 설치는 [PlusCodex-1.1.7.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.1.7/PlusCodex-1.1.7.dmg)를 열고 PlusCodex를 Applications로 옮기세요. 기존 설정과 저장된 깨우기 채팅은 유지됩니다.

Apple Silicon Mac과 macOS 14 이상을 지원합니다. 이 배포본은 ad-hoc 서명되어 있으며 Apple Developer ID 서명·공증은 없습니다. PlusCodex는 OpenAI의 공식 앱이 아닙니다.

## 검증 범위 / Validation

검증 대상은 전체 자동 테스트(`bash test.sh`), 10,000회 연속 소리 예약의 메타데이터 정리, 알림 자동 정리의 ON/OFF 전환·실제 도착 시각 기준·중복 조회 방지, 초기화권 만료 일정·계정 변경·예약 취소, 작업별 알림 기본값과 개별 설정, DMG 무결성, Sparkle 업데이트 피드·ZIP의 서명 및 길이입니다.

자동 정리 테스트는 제어된 알림 조회 응답을 사용합니다. 실제 macOS 배너와 소리 재생은 알림 권한·집중 모드·알림 스타일에 영향을 받으며, 장시간 실사용에서의 메모리 안정성과 잠자기 복귀 후 알림 전달은 별도 확인이 필요합니다. 메뉴 진입 시 업데이트 확인 동작은 유지했습니다.

Validation covers the full automated suite, 10,000 consecutive sound reservations, cleanup toggle races and delivery-time handling, reset-credit scheduling and cancellation, per-task notification preferences, DMG integrity, and Sparkle feed/ZIP signatures and byte lengths.

Cleanup tests use controlled notification-query responses. Actual macOS banners and sound playback depend on permissions, Focus, and alert style. These checks do not establish prolonged memory stability or real notification delivery after sleep/wake. Update checks on menu open remain unchanged.

---

# PlusCodex v1.1.6

- 작업 상태 수신 시 채팅 본문과 도구 출력 전체를 객체로 변환하던 처리를 줄였습니다. 제목·진행 상태·읽음·최신 작업·승인 대기 등 메뉴바에 필요한 정보만 해석하고, 장기 실행 수신 루프의 임시 객체와 수신 버퍼를 정리해 메모리 부담을 낮췄습니다.
- 작업 상태의 변경 순서가 어긋나거나 승인 요청 목록을 복구할 때, 응답을 받기 전에 전체 채팅을 반복 요청하지 않도록 보완했습니다. 완료 작업의 기존 읽음 확인 주기와 메뉴바를 연 상태의 실시간 갱신은 유지합니다.
- Codex 깨우기의 예약·시도·성공·실패·사용량 비교 기록을 계정별로 분리했습니다. 한 계정의 깨우기 성공이나 재시도 대기가 다른 계정의 실행을 막지 않으며, 전송 중 계정이 바뀌어도 결과는 전송을 시작한 계정에 기록합니다. 깨우기 채팅과 사용자 설정은 계속 공유합니다.
- 깨우기 기록이 없는 계정에서 5시간 사용량 0%가 두 정상 조회로 확인되면 최초 깨우기를 판단하도록 보완했습니다. 이미 사용 중인 계정과 한도가 소진된 계정은 이 초기 실행 대상에서 제외하며, 재실행·설정 전환 후에도 중복 전송 방지 기록을 유지합니다.
- 알림음 설정을 연속으로 변경할 때 대기 중인 오래된 음원 변환을 건너뜁니다. 상태 아이콘은 크기·테마별로 재사용하고, 읽기 전용 작업 데이터베이스 연결과 초기화 시각 저장도 불필요한 반복 작업을 줄였습니다. 메뉴 진입 시 업데이트 확인 동작은 유지했습니다.

## English

- Reduced temporary memory use in task monitoring by decoding only menu-bar metadata rather than materializing complete message bodies and tool outputs. Temporary objects and receive buffers are released during the long-running receive loop.
- Coalesced full-history recovery requests while a response is outstanding, including revision gaps and approval-list recovery. Existing read-state refresh timing and live updates while the menu is open are preserved.
- Isolated wake reservations, attempts, results, and usage observations by account. One account's wake history no longer blocks another account, and an in-flight result is recorded for the account that started the send. The wake chat and user preferences remain shared.
- Added an initial wake decision for accounts without wake history after two successful reads confirm zero five-hour usage. Active or exhausted accounts are excluded, and duplicate-send protection survives relaunches and setting changes.
- Skip superseded queued sound conversions, reuse status icons by size and appearance, retain the read-only task database connection, and avoid unnecessary reset-schedule writes. Update checks on menu open remain unchanged.

## 설치 및 업데이트

기존 정식 버전은 앱의 업데이트 기능으로 `v1.1.6`을 설치할 수 있습니다. 수동 설치는 [PlusCodex-1.1.6.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.1.6/PlusCodex-1.1.6.dmg)를 열고 PlusCodex를 Applications로 옮기세요. 기존 설정과 저장된 깨우기 채팅은 유지됩니다.

Apple Silicon Mac과 macOS 14 이상을 지원합니다. 이 배포본은 ad-hoc 서명되어 있으며 Apple Developer ID 서명·공증은 없습니다. PlusCodex는 OpenAI의 공식 앱이 아닙니다.

## 검증 범위 / Validation

계정별 깨우기 기록·주기 판단·중복 방지, 음원 변환·테마별 아이콘, 선택적 IPC 해석, 작업 시작·완료·읽음·알림 상태의 관련 회귀 테스트와 실제 진행 중인 작업의 수신을 확인했습니다. 배포 파일은 DMG 무결성과 Sparkle 업데이트 피드·ZIP의 서명 및 길이를 검증합니다.

메모리 개선은 짧은 실제 실행과 가상 대용량 데이터 반복 해석으로 확인한 범위이며, 장시간 사용과 모든 대형 채팅에서 메모리 누수가 완전히 해결됐다고 보장하지 않습니다. 실제 5시간 예약 실행·장시간 잠자기 후 복귀·계정 전환을 조합한 검증은 완료되지 않았습니다. Mac이 꺼지거나 잠든 동안에는 실행되지 않으며, 복귀 후 앱 실행·로그인·정상 사용량 조회가 필요합니다.

Validation covers targeted regressions for account-scoped wake history, scheduling and duplicate guards, audio conversion, appearance-aware icons, projected IPC decoding, task lifecycle/read state, notifications, and receipt of a real running task. Release artifacts are checked for DMG integrity and Sparkle feed/ZIP signatures and lengths.

Memory observations cover short real runs and synthetic large-document decoding; they do not establish a complete fix across prolonged use and every large chat. Combined real five-hour scheduling, long sleep/wake, and account-switch scenarios have not been fully validated. Execution requires an awake Mac, a running app, authentication, and successful usage reads.

---

# PlusCodex v1.1.5

- Codex 깨우기는 기존 사용량 조회의 원본 응답과 이전 관측값을 비교합니다. 예약 이후 최소 30초 간격의 두 정상 조회에서 사용량 0%와 미래 초기화 시각이 확인될 때 전송하며, 잔량이 있다는 이유만으로 실행하지 않습니다. 시간이 계속 밀리는 빈 주기는 기존 예약을 유지합니다.
- 새 초기화 시각이 안정적으로 확인되고 사용량이 발생한 경우 이미 시작된 주기로 간주해 불필요한 깨우기를 생략합니다. 전송 성공 후 활성 주기가 조회되면 로컬 계산보다 서버의 초기화 시각을 우선합니다.
- 저장된 채팅의 재사용이 전송 전에 명확하게 거절되면 새 채팅을 만들고 다음 실행을 위해 저장합니다. 기존 채팅은 삭제하지 않습니다. 전송 후 응답이 불명확한 경우에는 새 채팅으로 즉시 재전송하지 않아 중복을 방지합니다.
- 오래되거나 순서가 뒤바뀐 응답은 전송 판단에서 제외합니다. 계정 변경 시 비교 기록을 초기화하고, 주간 한도 등 조회된 한도가 소진된 경우 깨우기를 보내지 않습니다. 설정에는 마지막 깨우기 실패 사유와 다음 시도 안내를 표시합니다.
- 작업 목록 위쪽 여백을 줄여 아래쪽 간격과 균형을 맞췄습니다. 메뉴 진입 시 업데이트 확인 동작은 유지했습니다.

## English

- Automatic wake compares raw responses from existing usage refreshes with persisted observations. Sending requires two successful post-deadline reads at least 30 seconds apart showing zero usage and a future reset. Available balance alone no longer authorizes a wake; moving empty-window estimates do not continually postpone the reservation.
- A stable future reset with positive usage is treated as an already active cycle, avoiding an unnecessary wake. After a successful send, an observed active server window takes precedence over a locally calculated deadline.
- When reusing the saved chat is explicitly rejected before submission, a replacement chat is created and remembered without deleting the previous chat. Ambiguous post-submission errors do not trigger an immediate replacement send.
- Stale and out-of-order responses are rejected, account changes clear comparison history, and exhausted reported limits including the weekly window block sending. Settings show the latest wake failure and next-attempt information.
- Reduced the spacing above task rows to balance the lower gap. Update checks on menu open remain unchanged.

## 설치 및 업데이트

기존 정식 버전은 앱의 업데이트 기능으로 `v1.1.5`를 설치할 수 있습니다. 수동 설치는 [PlusCodex-1.1.5.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.1.5/PlusCodex-1.1.5.dmg)를 열고 PlusCodex를 Applications로 옮기세요. 기존 설정은 유지됩니다.

Apple Silicon Mac과 macOS 14 이상을 지원합니다. 이 배포본은 ad-hoc 서명되어 있으며 Apple Developer ID 서명·공증은 없습니다. PlusCodex는 OpenAI의 공식 앱이 아닙니다.

## 검증 범위 / Validation

배포 검증 대상은 전체 자동 테스트(`bash test.sh`), DMG 무결성, Sparkle 업데이트 피드·ZIP 서명과 길이입니다. 새 채팅 대체 전송은 실제 응답 완료를 확인했습니다. 실제 Mac의 짧은 잠자기·복귀 후 예약 유지를 확인했으나, 5시간 실예약 및 예약 시각을 넘긴 장시간 잠자기 후 자동 전송은 아직 검증 중입니다. 주기 전환 판단은 조회 응답에 기반한 보수적 추정이며 서버의 명시적인 초기화 완료 이벤트가 아닙니다. Mac이 꺼지거나 잠든 동안에는 실행되지 않으며, 복귀 후 앱 실행·로그인·정상 사용량 조회가 필요합니다.

Release validation covers the full automated suite, DMG integrity, and Sparkle feed/ZIP signatures and lengths. A real replacement-chat send completed successfully. A brief physical sleep/wake test preserved the reservation; a full five-hour scheduled run and catch-up after sleeping across the deadline remain under validation. Cycle detection is a conservative inference from usage responses, not an explicit server reset event. Execution requires an awake Mac, a running app, authentication, and successful usage reads.

---

# PlusCodex v1.1.4

- Codex 자동 깨우기는 요청 접수만으로 성공 처리하지 않고 실제 작업 완료를 확인한 뒤 해당 주기를 기록합니다. 명확하게 실패한 작업은 기존 15분 재시도를 사용하며, 전송 후 응답이 불명확한 경우에는 중복 전송 방지를 위한 보수적인 대기를 유지합니다.
- 사용량 조회에서 초기화 예상 시각이 뒤로 이동하더라도 이미 예약된 깨우기 시각은 계속 미뤄지지 않도록 수정했습니다. 기능을 켤 때 알려진 일정을 저장하고, 전송 직전에는 초기화 예정 시각 이후의 최신 사용량과 사용 가능 여부를 다시 확인합니다.
- 앱 재실행과 장시간 중단 후 깨우기 일정을 복구합니다. 성공 직후 앱이 종료되어 다음 조회를 받지 못한 경우에도 마지막 실행 기록을 기준으로 다음 일정을 복원하며, 놓친 주기는 한 번만 보충 시도합니다.
- 메뉴를 열어 둔 상태에서 작업 정보가 갱신될 때 기존 행을 재사용합니다. 갱신 시각만 바뀌는 조회는 아이콘과 애니메이션을 다시 그리지 않아 주기적인 깜빡임을 줄였습니다.
- 완료된 작업을 읽어 행이 사라지면 열린 메뉴의 높이도 함께 줄어듭니다. 작업 화살표와 제목의 세로 위치를 알림 버튼에 맞췄습니다.
- 작업 알림 끄기는 대화방 전체가 아닌 현재 작업에만 적용됩니다. 같은 대화방의 다음 작업은 기본적으로 알림이 켜지며, 현재 작업의 설정은 완료와 앱 재실행 후에도 유지됩니다. 이전 버전의 대화방 단위 음소거는 새 작업에 상속하지 않습니다.

## English

- Automatic Codex wake records a successful cycle only after the turn completes, rather than when the request is accepted. Explicit failures retain the 15-minute retry; ambiguous responses after submission retain conservative waiting to prevent duplicate sends.
- A later reset estimate from usage refreshes no longer postpones an already scheduled wake. Enabling the feature persists the known schedule, while sending still requires fresh post-deadline usage and available quota.
- Wake schedules recover after relaunch and extended downtime, including shutdown immediately after a successful turn before the next usage refresh. Missed cycles trigger only one catch-up attempt.
- Open menus reuse existing task rows. Timestamp-only updates no longer redraw icons or restart animations, reducing periodic flicker.
- The open menu shrinks when acknowledged tasks disappear. Task arrows and titles are vertically aligned with notification controls.
- Muting applies to the current turn instead of the whole conversation. The next turn defaults to notifications on; the current turn's choice survives completion and relaunch. Legacy conversation-wide mute settings are not inherited by new turns.

## 설치 및 업데이트

기존 정식 버전은 앱의 업데이트 기능으로 `v1.1.4`를 설치할 수 있습니다. 수동 설치는 [PlusCodex-1.1.4.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.1.4/PlusCodex-1.1.4.dmg)를 열고 PlusCodex를 Applications로 옮기세요. 기존 설정은 유지되지만, 작업 알림 음소거는 위의 작업별 정책으로 변경됩니다.

Apple Silicon Mac과 macOS 14 이상을 지원합니다. 이 배포본은 ad-hoc 서명되어 있으며 Apple Developer ID 서명·공증은 없습니다. PlusCodex는 OpenAI의 공식 앱이 아닙니다.

## 검증 범위 / Validation

전체 자동 검증(`bash test.sh`)과 DMG 무결성, Sparkle 업데이트 피드·ZIP 공개키 서명 및 길이를 검증합니다. 자동 깨우기는 Mac이 종료되거나 잠든 동안 실행할 수 없으며, 복귀 후 PlusCodex 실행·Codex 로그인·최신 사용량 확인이 필요합니다. 실제 다른 기기의 절전 복귀와 알림 전달은 별도 실기 확인이 필요합니다. 메뉴 진입 시 업데이트 확인 동작은 유지했습니다.

Validation covers the full automated suite (`bash test.sh`), DMG integrity, and public-key signatures and lengths of the Sparkle feed and ZIP. Automatic wake cannot run while the Mac is shut down or asleep; recovery requires PlusCodex running, Codex authentication, and fresh usage. Sleep recovery and notification delivery on other devices still require device testing. Update checks on menu open remain unchanged.

---

# PlusCodex v1.1.3

- 사용량과 작업 완료·읽음 기록을 계정별로 분리했습니다. 계정 전환 중 이전 계정의 늦은 조회 결과가 새 계정 화면에 반영되지 않으며, 읽은 완료 항목이 앱 재실행 뒤 다시 나타나는 현상을 줄였습니다.
- Codex 작업 상태 연결이 끊기거나 응답이 늦는 경우 복구 구독을 다시 시도합니다. 확인되지 않은 작업은 실행 또는 읽음 완료로 단정하지 않고, 장시간 응답이 없는 행은 메뉴에서 정리한 뒤 새 상태를 받으면 다시 표시합니다. 완료 항목의 읽음 상태는 이벤트와 짧은 재확인 주기로 동기화합니다.
- 사용량 초기화 알림에 계정·주기별 예약 장부를 추가했습니다. 조회 때마다 바뀌는 초기화 시각에 같은 주기의 알림을 반복 예약하지 않으며, 확인된 주기 변경은 알림과 자동 깨우기 일정에 함께 반영합니다.
- 자동 깨우기는 계정 전환과 오래된 전송 결과를 확인하고, 저장된 Codex 대화방을 재사용합니다. 새 사용량 주기와 예약 상태는 재실행 후에도 복구합니다.
- Claude와 Grok 사용량 조회는 계정 변경이나 설정 토글 전에 시작한 오래된 결과를 폐기합니다. 일시적인 네트워크 제한은 로그아웃으로 오인하지 않고 재시도 대기와 최근 사용량 표시를 유지합니다. Claude 플랜 미보유와 구독 확인 실패 안내를 구분합니다.
- 알림음 예약을 취소하거나 테스트를 다시 보내면 해당 예약도 함께 정리합니다. 사용자 지정 음원의 길이·음량 변환은 백그라운드에서 처리하고 마지막 설정만 적용해 설정 화면이 멈추는 일을 줄였습니다.
- 상태 복구·중복 알림·계정 경계를 검사 목록에 추가하고 Sparkle 준비 중 빌드 경합을 막았습니다. 메뉴 진입 시 업데이트 확인 동작은 유지했습니다.

## English

- Usage and task completion/read receipts are now scoped by account. Late results from a previous sign-in are discarded, and acknowledged tasks are less likely to reappear after relaunch.
- Codex activity subscriptions recover after disconnects and delayed responses. Unknown tasks are not treated as running or read; rows without a response are eventually hidden and return when a fresh state arrives. Read state for completed tasks is synchronized from events and a short retry interval.
- Reset notifications use a persistent ledger keyed by account and usage cycle. Repeated usage refreshes no longer schedule duplicate alerts for the same cycle, and confirmed reset changes update both notification and automatic-wake schedules.
- Automatic wake validates account changes and stale send results, reuses the saved Codex conversation, and restores its schedule after relaunch.
- Claude and Grok discard usage results started before an account or setting change. Temporary network throttling preserves retry timing and recent usage instead of appearing as sign-out. Claude plan requirements are distinguished from subscription lookup failures.
- Cancelling or retrying a sound test also releases its reservation. Custom sound conversion runs in the background and applies only the latest duration and volume settings.
- Added checks for recovery, duplicate notifications, and account boundaries, and prevented build races while preparing Sparkle. The existing update check on menu open is retained.

## 설치 및 업데이트

기존 정식 버전은 앱의 업데이트 기능으로 `v1.1.3`을 설치할 수 있습니다. 수동 설치는 [PlusCodex-1.1.3.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.1.3/PlusCodex-1.1.3.dmg)를 열고 PlusCodex를 Applications로 옮기세요. 기존 설정은 유지됩니다.

Apple Silicon Mac과 macOS 14 이상을 지원합니다. 이 배포본은 ad-hoc 서명되어 있으며 Apple Developer ID 서명·공증은 없습니다. PlusCodex는 OpenAI의 공식 앱이 아닙니다.

## 검증 범위 / Validation

전체 자동 검증(`bash test.sh`)이 통과했습니다. DMG 무결성 검사와 Sparkle 업데이트 피드·ZIP의 공개키 서명 및 길이 검증도 통과했습니다. 실제 절전 복귀와 macOS 알림 전달·재생은 OS 권한, 집중 모드 및 기기 상태에 따라 달라져 별도 실기 확인이 필요합니다. Claude Desktop 캐시와 현재 로그인 조직의 일치 여부는 이번 릴리즈에서 보장하지 않습니다. 메뉴 진입 시 업데이트 확인 동작은 기존대로 유지했습니다.

The full automated suite (`bash test.sh`) passed. DMG integrity and public-key verification of the Sparkle feed and ZIP archive also passed. Actual sleep/wake recovery and macOS notification delivery/playback require device testing because they depend on OS permissions, Focus, and device state. This release does not guarantee that a Claude Desktop cache belongs to the currently signed-in organization. The existing update check on menu open remains unchanged.

---

# PlusCodex v1.1.2

## English

- Stabilized Codex reset scheduling so notifications and automatic wake do not chase a reset timestamp that slides on each usage refresh. Confirmed schedule corrections and account changes are synchronized, while pending-cycle and retry state survive app relaunch.
- Automatic wake now requires a fresh post-reset usage check and available quota. A cycle is recorded only after the Codex server accepts the turn; duplicate sends for a completed cycle and retries after ambiguous connection failures are prevented.
- Usage and chat activity continue updating while the menu bar is open. Percentages and bars transition smoothly, account changes do not inherit the previous account's animation, and the activity section stays hidden when there is no work.
- Each chat has a circular notification control for muting or enabling its completion, failure, and attention notifications. Active work uses a synchronized shimmer across the title and notification icon.
- Usage is refreshed shortly after task completion, with simultaneous completions batched to avoid unnecessary requests. Recent usage is retained for up to 10 minutes during transient lookup failures; older data switches to the error screen.
- Improved handling of large Codex thread snapshots and restored activity subscriptions after IPC connection resets to reduce missing menu-bar activity.

## 설치 및 업데이트

기존 정식 버전은 앱의 업데이트 기능으로 `v1.1.2`를 설치할 수 있습니다. 수동 설치는 [PlusCodex-1.1.2.dmg](https://github.com/hyxx-su/PlusCodex/releases/download/v1.1.2/PlusCodex-1.1.2.dmg)를 열고 PlusCodex를 Applications로 옮기세요. 기존 설정은 유지됩니다.

Apple Silicon Mac과 macOS 14 이상을 지원합니다. 이 배포본은 ad-hoc 서명되어 있으며 Apple Developer ID 서명·공증은 없습니다. PlusCodex는 OpenAI의 공식 앱이 아닙니다.

## 검증 범위 / Validation

전체 자동 검증(`bash test.sh`)이 통과했습니다. DMG 무결성 검사와 Sparkle 업데이트 피드·아카이브의 공개키 서명 및 길이 검증도 통과했습니다. macOS 알림 배너는 알림 권한과 집중 모드 설정의 영향을 받으며, 자동 깨우기는 Codex 로그인·앱 실행·사용량 갱신 상태에 따라 동작합니다.

The full automated suite (`bash test.sh`) passed. DMG integrity and public-key verification of the Sparkle feed/archive signatures and byte lengths also passed. macOS notification banners depend on notification permissions and Focus settings; automatic wake requires Codex sign-in, a running app, and refreshed usage.

# PlusCodex v1.1.1

- Codex에서 완료 작업을 읽음 처리하면 메뉴바의 완료 작업 항목도 함께 사라지도록 읽음 상태 동기화를 보완했습니다. 새 작업이 생기면 다시 표시됩니다.
- 완료 이벤트와 읽음 이벤트가 동시에 도착하는 경우에도 메뉴바 작업 목록이 잘못 되살아나지 않도록 처리 순서를 안정화했습니다.

## English

- Improved read-state synchronization so a completed task disappears from the menu bar after it is read in Codex, and appears again when the thread receives new work.
- Stabilized event ordering so a menu-bar task is not incorrectly restored when completion and read events arrive together.

# PlusCodex v1.1.0

- Codex 앱 업데이트로 내장 CLI 실행 파일의 경로가 변경되어 PlusCodex가 Codex를 찾지 못하고 사용량 조회와 자동 깨우기에 연결하지 못하던 문제를 수정했습니다. 현재·이전 앱 내부 경로와 별도로 설치된 CLI를 순서대로 확인합니다.
- Claude는 Desktop 또는 CLI에서 확인 가능한 구독 사용량을 조회합니다. Grok은 CLI 설치·로그인과 사용량 조회 성공을 확인한 뒤에만 메뉴바 표시를 켭니다.
- Claude/Grok이 미설치이거나 구독 사용량을 확인할 수 없는 상태에서는 설정 스위치를 끕니다. 확인된 무료 계정이나 사용량을 제공하지 않는 계정도 표시하지 않습니다. 모든 서비스 항목이 숨겨지면 작은 PlusCodex 설정 아이콘을 남깁니다.
- Codex 로그아웃·재로그인으로 로그인 정보가 바뀌면 이전 조회 결과를 버리고 새 계정의 사용량을 다시 조회합니다.
- Claude 설정 안내 문구를 `클로드 코드 구독을 활성화하세요.`로 명확히 했습니다.
- 메뉴바 팝업이 사용량 갱신 중 즉시 닫히거나 활동 행의 호버 상태가 남는 문제를 수정했습니다.
- 사용자 지정 알림음 재생 시간을 음원 길이 내에서 1~15초로 선택하고, 음량을 최대 200%까지 설정할 수 있습니다. 슬라이더를 움직이는 동안 퍼센트가 즉시 표시됩니다. 음량 기본값은 100%이며, 높은 음량에서는 소리가 클리핑될 수 있습니다.

## English

- Fixed a connection failure after a Codex app update changed the bundled CLI executable path. PlusCodex now checks current and legacy app paths, then separately installed CLIs, for usage checks and automatic wake.
- Claude can read available subscription usage from Desktop or the CLI. Grok appears in the menu bar only after its CLI, sign-in, and displayable usage have been verified.
- Settings keep Claude and Grok off when they are not installed or subscription usage is unavailable, including confirmed free or non-reporting accounts. A small PlusCodex settings icon remains when all provider items are hidden.
- When Codex sign-in changes, PlusCodex discards an in-flight result from the previous account and refreshes usage for the new sign-in.
- Clarified the Claude settings guidance to “Activate a Claude Code subscription.”
- Fixed the menu bar popup closing immediately during a usage refresh and the activity row remaining hovered.
- Custom notification sounds can play for 1–15 seconds, up to the source's length, and volume can be set up to 200%. The percentage updates as you drag the slider. Volume defaults to 100%; higher volume may cause clipping.

# PlusCodex v1.0.9

- Codex 5시간 사용량 초기화 시 자동으로 메시지를 보내 깨우는 기능을 추가했습니다. 기본값은 꺼짐이며, 모델·메시지를 설정할 수 있습니다. 기본 메시지는 `Wake up`이고 같은 채팅을 재사용합니다.
- 사용량 초기화 예정 시각이 변경되면 알림 예약과 자동 깨우기 일정을 최신 시각에 맞춰 갱신합니다. 앱 재실행·잠자기 복귀 후에도 예약을 다시 확인합니다.
- 업데이트 알림을 클릭하면 GitHub 릴리즈 대신 앱의 업데이트 창을 엽니다.
- 알림 설정에서 일부 스위치와 선택 버튼이 클릭되지 않던 문제를 수정했습니다.

## English

- Added an optional Codex wake message at the five-hour usage reset. Choose a model and message; the default message is `Wake up`, and subsequent messages reuse the same chat.
- Resynchronize reset notifications and wake timing when the reported reset time changes, including after app relaunch or waking from sleep.
- Clicking an update notification now opens the in-app update window instead of the GitHub release page.
- Fixed notification settings switches and pickers that sometimes did not respond to clicks.

## 설치 및 업데이트

기존 정식 버전 사용자는 앱의 업데이트 기능으로 설치할 수 있습니다. 다운로드·서명 검증·설치는 기존 Sparkle 방식으로 진행하며 필요하면 재실행을 안내합니다.
처음 설치한다면 DMG에서 PlusCodex를 Applications로 옮겨 실행하세요.
Apple Silicon Mac, macOS 14 이상을 지원합니다. 베타 빌드의 자동 업데이트는 비활성화되어 있으므로 베타 사용자는 정식 DMG를 수동 설치하세요.
Claude 사용량은 Desktop 또는 CLI의 유효한 정보로 조회합니다. Grok 사용량 표시는 Grok CLI 설치와 로그인 및 사용량 확인이 필요합니다. 기존 로그인·알림·자동 실행 설정은 유지됩니다.

이 빌드는 ad-hoc 서명이며 Apple Developer ID 서명·공증은 없습니다.
OpenAI의 공식 앱이 아닌 비공식 보조 앱입니다.

## 검증 범위 / Validation

알림 배너와 사용자 지정 소리의 실제 재생 시간은 macOS 알림 권한·집중 모드·알림 스타일의 영향을 받습니다. 자동 깨우기는 Codex 로그인과 사용량 조회, 앱 실행 상태에 따라 동작하며 Codex 사용량을 소모합니다.
Notification banners and custom-sound playback depend on macOS permissions, Focus, and alert style. Auto wake requires a Codex login, a fresh usage check, and a running PlusCodex app; it consumes Codex usage.
