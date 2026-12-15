# PlusCodex PR 검증

## 실행 흐름

`main` 대상 PR 생성·변경과 `main` 푸시에서 `PlusCodex CI`를 실행합니다.
`workflow_dispatch`를 통한 수동 실행도 지원합니다.

1. `macOS Build`에서 Git이 추적하는 각 `*.sh` 파일을 `bash -n`으로 개별 검사하고 리소스와 테스트 그룹 구성을 확인합니다. 이어서 Apple Silicon 앱을 빌드하고 ad-hoc 서명을 검증합니다.
2. `Tests`에서 core / notifications / activity / settings 네 그룹으로 나눠 회귀 테스트를 실행합니다.
3. `CI Gate`는 빌드와 모든 테스트가 성공했을 때만 통과합니다.

macOS 작업은 `macos-15`에서 실행합니다. AppKit 테스트는 러너의 데스크톱 환경에
영향을 받을 수 있으며, 실제 계정·손쉬운 사용 권한·알림 배너 검증을 대체하지 않습니다.
앱 서명 검증은 개발용 ad-hoc 서명이며 Developer ID 서명·공증은 아닙니다.

워크플로는 저장소 읽기 권한만 사용하고 서명 키나 사용자 계정을 전달하지 않습니다.
PR 코드는 `pull_request`에서 실행하며 `pull_request_target`은 사용하지 않습니다.
DMG·업데이트 피드 생성, GitHub Release 게시와 자동 병합은 수행하지 않습니다.

## 로컬 실행

```sh
git ls-files -z -- '*.sh' | xargs -0 -n 1 bash -n --
bash build.sh
bash test.sh
bash test.sh CodexResetScheduleChecks MenuBarFormatChecks SettingsTextEditingChecks
```

`bash test.sh`는 인수가 없으면 기본 목록 전체를 실행하고, 이름을 지정하면 해당 테스트만 실행합니다.
미등록 이름과 실계정이 필요한 `QuotaStartupChecks`는 거부합니다.
`activity` 그룹에는 초기화 일정 검사와 IPC 재구독 검사도 포함됩니다.
`bash test.sh ActivityRecoveryChecks`는 임시 SQLite와 로컬 모의 소켓을 만들어 첫 응답 유실 후
약 30초 뒤 작업 중·완료·읽음 상태가 복구되는지 검사합니다. 실제 Codex 계정은 사용하지 않습니다.
기본 테스트를 추가할 때는 `test.sh`와 `.github/workflows/ci.yml`을 함께 갱신하세요.
CI는 기본 목록의 각 테스트가 네 그룹 전체에서 정확히 한 번씩 실행되는지 검사합니다.

### 로컬 앱 서명

`build.sh`는 로컬 Keychain에 유효한 Apple Development 인증서가 하나 있으면 이를
자동 선택합니다. 고정 인증서의 기본 서명 요건을 사용해 로컬 앱 교체 때마다 TCC의
권한 연결이 끊기는 문제를 방지합니다. 인증서·개인 키를 저장소에 복사하지 않습니다.

- `CI` 환경에서는 기본적으로 ad-hoc 서명을 유지합니다.
- 로컬 인증서가 없으면 경고 후 ad-hoc 서명하며, 교체 후 권한 재허용이 필요할 수 있습니다.
- 인증서가 여러 개면 자동 선택하지 않고 빌드 전에 오류로 종료합니다.
- `PLUSCODEX_SIGN_IDENTITY`로 인증서 이름·지문을 지정할 수 있습니다. `-`는 명시적 ad-hoc 선택입니다.
- 기존 ad-hoc 앱에서 인증서 서명으로 전환하는 첫 교체에는 권한 재등록이 필요할 수 있습니다.
- Apple Development 서명은 개발용이며 배포용 Developer ID 서명·공증을 대신하지 않습니다.

업데이트 배포용 `package-release.sh`는 선택한 인증서와 DMG 안의 앱 서명을 대조합니다.
배포 서명과 검증 절차는 [업데이트 배포 안내](../UPDATES.md)를 따릅니다.

## main 보호 정책

저장소의 브랜치 보호 설정에서 다음 정책을 적용합니다. 이 문서 자체가 원격 설정을
변경하는 것은 아닙니다.

- PR 경유 필수, 필수 승인자 수는 0명
- GitHub Actions의 `CI Gate` 성공 필수
- 병합 전 최신 `main` 반영 필수
- 리뷰 대화 해결 필수
- 관리자에게도 동일하게 적용
- 강제 푸시와 브랜치 삭제 금지

필수 검사 이름을 바꾸면 GitHub의 보호 설정도 함께 갱신해야 합니다. 실패한 검사를
우회하기 위해 보호를 해제하지 말고 실패 원인을 수정한 뒤 재실행합니다.
CI 설정의 롤백은 해당 커밋을 되돌리되, 필수 검사와 워크플로가 불일치하지 않도록
원격 보호 설정도 별도 검토해야 합니다.
