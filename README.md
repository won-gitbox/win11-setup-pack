# win11-setup-pack

새로 설치한 Windows 11에서 프로그램 설치, 드라이버, 성능 설정, 화면 정리를 순서대로 처리하는 배치 파일 3개입니다.

| 순서 | 파일 | 하는 일 | 권한 |
|---|---|---|---|
| 1 | `1_Win11_Setup.bat` | Chrome·반디집·Monitorian·Everything 설치(winget), NVIDIA 최신 드라이버 설치, 3DP Chip 받기 | 실행하면 관리자 권한을 자동으로 요청 |
| 2 | `2_Win11_Performance.bat` | 하드웨어 점검, 성능 설정(마우스 가속 끄기, 게임 모드, 전원 옵션 등), 브라우저 설정 | **우클릭 → 관리자 권한으로 실행** 권장 |
| 3 | `3_Win11_UI_Clean.bat` | 작업표시줄 왼쪽 정렬, 광고·추천 끄기, 파일 확장자 표시 등 | 더블클릭 |

## 받기

### 방법 A: PowerShell 한 줄 (권장)

시작 버튼 우클릭 → **터미널** 을 열고 아래를 붙여 넣으면 바탕화면 `Win11_Setup_Pack` 폴더에 압축이 풀립니다.

```powershell
$d=[Environment]::GetFolderPath('Desktop'); $z="$d\Win11_Setup_Pack.zip"; Invoke-WebRequest -UseBasicParsing 'https://github.com/won-gitbox/win11-setup-pack/raw/main/Win11_Setup_Pack.zip' -OutFile $z; Expand-Archive $z "$d\Win11_Setup_Pack" -Force; Remove-Item $z; explorer "$d\Win11_Setup_Pack"
```

### 방법 B: 브라우저

1. 이 페이지 파일 목록에서 `Win11_Setup_Pack.zip` 클릭 → 오른쪽 위 다운로드 버튼
2. 받은 zip을 우클릭 → **모두 압축 풀기** (zip 안에서 바로 실행하지 마세요)
3. 실행할 때 "Windows의 PC 보호" 창이 뜨면 **추가 정보 → 실행**

## 실행 순서

1. `1_Win11_Setup.bat` 실행 → 끝나면 결과의 **실패** 항목 확인 → NVIDIA 드라이버를 설치했다면 **재부팅**
2. `2_Win11_Performance.bat` 우클릭 → 관리자 권한으로 실행 → `1` 선택
3. `3_Win11_UI_Clean.bat` 실행 → `1` 선택
4. 로그아웃 후 다시 로그인 (투명 효과·애니메이션·아이콘 간격 반영)

## 되돌리기

- 2번, 3번 파일을 다시 실행해서 `2) 되돌리기` 선택 (적용 전 원래 값으로 복원)
- 1번으로 설치한 프로그램은 설정 → 앱에서 직접 제거

## 기록 위치

`%LOCALAPPDATA%\Win11Clean\` 에 실행 기록(`last-run-*.txt`), 백업(`*.json`), 하드웨어 점검 결과가 저장됩니다.

## 주의

- 3DP Chip 설치 창에서 함께 설치되는 다른 프로그램(백신 등)이 보이면 체크 해제하세요.
- 3DP Chip은 디지털 서명이 정상일 때만 실행합니다.
- Windows 11 전용입니다.
