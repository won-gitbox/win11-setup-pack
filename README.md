# win11-setup-pack

새로 설치한 Windows 11에서 프로그램 설치, 드라이버, 성능 설정, 화면 정리를 순서대로 처리하는 배치 파일 3개입니다.

| 순서 | 파일 | 하는 일 | 권한 |
|---|---|---|---|
| 1 | `1_Win11_Setup.bat` | 재부팅 대기 확인, Chrome·반디집·Monitorian·Everything 설치(winget), NVIDIA 최신 드라이버 설치(더 새 버전이 있으면 건너뜀), 3DP Chip 받기 | 실행하면 관리자 권한을 자동으로 요청 |
| 2 | `2_Win11_Performance.bat` | 하드웨어·장치 오류·정품 인증·GPU 예약 상태 점검, 시스템 복원 지점, 성능 설정(게임 모드, 창 모드 게임 최적화, 마우스 가속 끄기 등), 브라우저 설정 | 관리자 계정이면 권한을 자동으로 요청 |
| 3 | `3_Win11_UI_Clean.bat` | 작업표시줄 왼쪽 정렬, 광고·추천 끄기, 파일 확장자 표시 등 | 더블클릭 |

세 파일 모두 끝나면 결과 화면이 그대로 남아 있고, 아무 키나 누르면 닫힙니다. 재부팅이 필요하면 **지금 재부팅할지(Y) 나중에 할지(N)** 묻습니다.

### 묻고 나서만 바꾸는 항목 (기본값 N)

- '최고의 성능' 전원 구성표 (데스크톱)
- 최대 절전 끄기 (데스크톱 + C: 여유 공간 20GB 미만일 때만 질문, 끄면 빠른 시작도 꺼짐)

### 자동으로 바꾸지 않는 항목

- GPU 예약(HAGS): 게임·녹화 프로그램에 따라 효과가 달라 상태만 보여 줍니다.
- Chrome 백그라운드 실행: Chrome 기본값이 이미 꺼짐이라 건드리지 않습니다.
- Edge 시작 부스트·백그라운드 실행은 '권장' 정책으로 끕니다. Edge 설정에서 다시 켤 수 있습니다.

## 받기

### 방법 A: PowerShell 한 줄 (권장)

시작 버튼 우클릭 → **터미널** 을 열고 아래를 붙여 넣으면 바탕화면 `Win11_Setup_Pack` 폴더에 최신 파일이 들어갑니다.

```powershell
$d=[Environment]::GetFolderPath('Desktop'); $z="$env:TEMP\w11pack.zip"; $t="$env:TEMP\w11pack"; Invoke-WebRequest -UseBasicParsing 'https://github.com/won-gitbox/win11-setup-pack/archive/refs/heads/main.zip' -OutFile $z; Expand-Archive $z $t -Force; New-Item -ItemType Directory -Force "$d\Win11_Setup_Pack" | Out-Null; Copy-Item "$t\win11-setup-pack-main\*" "$d\Win11_Setup_Pack" -Force; Remove-Item $z,$t -Recurse -Force; explorer "$d\Win11_Setup_Pack"
```

### 방법 B: 브라우저

1. 이 페이지 위쪽 초록색 **Code** 버튼 → **Download ZIP**
2. 받은 zip을 우클릭 → **모두 압축 풀기** (zip 안에서 바로 실행하지 마세요)
3. 실행할 때 "Windows의 PC 보호" 창이 뜨면 **추가 정보 → 실행**

## 실행 순서

0. 설정 → Windows 업데이트에서 업데이트를 먼저 끝내고 재부팅 (드라이버가 일부 자동 설치됨)
1. `1_Win11_Setup.bat` 실행 → 끝나면 결과의 **실패** 항목 확인 → NVIDIA 드라이버를 설치했다면 재부팅 질문에 Y
2. `2_Win11_Performance.bat` 실행 → `1` 선택
3. `3_Win11_UI_Clean.bat` 실행 → `1` 선택
4. 로그아웃 후 다시 로그인 (투명 효과·애니메이션·아이콘 간격 반영)

## 되돌리기

- 2번, 3번 파일을 다시 실행해서 `2) 되돌리기` 선택 (적용 전 원래 값으로 복원)
- 2번 파일이 적용 전에 만든 시스템 복원 지점("Win11_Performance 적용 전")으로도 되돌릴 수 있음 (시작 → "복원 지점 만들기" → 시스템 복원)
- 1번으로 설치한 프로그램은 설정 → 앱에서 직접 제거

## 기록 위치

`%LOCALAPPDATA%\Win11Clean\` 에 실행 기록(`last-run-*.txt`), 백업(`*.json`), 하드웨어 점검 결과가 저장됩니다.

## 주의

- 3DP Chip 설치 창에서 함께 설치되는 다른 프로그램(백신 등)이 보이면 체크 해제하세요.
- NVIDIA 드라이버·Chrome·3DP Chip 설치 파일은 디지털 서명이 정상이고 서명한 회사가 맞을 때만 실행합니다.
- NVIDIA 드라이버는 무인 설치라 NVIDIA App도 함께 설치될 수 있습니다.
- Windows 11 전용입니다.
