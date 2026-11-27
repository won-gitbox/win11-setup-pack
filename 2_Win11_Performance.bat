@echo off
setlocal
set "SELF=%~f0"
set "WIN11_MODE="
if /i "%~1"=="restore" set "WIN11_MODE=restore"
if /i "%~1"=="report" set "WIN11_MODE=report"
set "WIN11_ARG2=%~2"
powershell.exe -NoProfile -Command "$s=Get-Content -LiteralPath $env:SELF -Raw -Encoding UTF8; & ([scriptblock]::Create(($s -split '(?m)^# POWERSHELL\r?$',2)[1]))"
set "RESULT=%errorlevel%"
if "%RESULT%"=="99" exit /b 0
pause
exit /b %RESULT%
# POWERSHELL
# 사용법: 실행하면 메뉴가 뜸 (1 적용 / 2 되돌리기 / 3 점검만 / 0 종료)
#         명령 프롬프트에서 'report' 또는 'restore'를 붙여 실행하면 메뉴 없이 바로 실행
$ErrorActionPreference='Stop'
if ([int](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber -lt 22000) { throw 'Windows 11에서만 실행할 수 있습니다.' }
$mode=$env:WIN11_MODE
# 관리자 그룹 계정이면 관리자 권한으로 자동 재실행 (최대 절전·복원 지점에 필요)
# 일반 사용자 계정은 다른 관리자 계정 암호로 실행되면 그 계정의 설정이 바뀌므로 재실행하지 않고 일반 권한으로 진행
$elev=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if(-not $elev -and $env:WIN11_ARG2 -ne 'elevated' -and (whoami /groups /fo csv | Select-String -SimpleMatch 'S-1-5-32-544')){
 try{ Start-Process -FilePath $env:SELF -ArgumentList @($(if($mode){$mode}else{'menu'}),'elevated') -Verb RunAs -ErrorAction Stop; exit 99 }
 catch{ Write-Host '관리자 권한 요청이 취소되어 일반 권한으로 진행합니다.' -ForegroundColor Yellow }
}
$dir=Join-Path $env:LOCALAPPDATA 'Win11Clean'; New-Item -ItemType Directory -Force $dir | Out-Null
# 성능 설정 전용 백업 (화면 정리용 original-v3.json과 분리)
$backup=Join-Path $dir 'perf-original.json'
# v6를 실행한 적이 있으면 그때 original-v3.json에 저장된 원래 값을 가져와 씀
$oldBackup=Join-Path $dir 'original-v3.json'
$powerFile=Join-Path $dir 'power-original.json'
$hibFile=Join-Path $dir 'hibernate-state.json'
$reportFile=Join-Path $dir 'hardware-report.txt'
Start-Transcript -Path (Join-Path $dir 'last-run-perf.txt') -Force | Out-Null
try {
$script:items=New-Object System.Collections.ArrayList
$script:success=0
$script:skipped=0
$script:requested=0
$script:failed=0
$script:needReboot=$false
$isAdmin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$guidRx='([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})'
function Report($name,$ok){if($ok){$script:success++; Write-Host "[적용 완료] $name" -ForegroundColor Green}else{$script:failed++; Write-Host "[실패] $name" -ForegroundColor Red}}
function Skip($name,$why){$script:skipped++; Write-Host "[건너뜀] $name - $why" -ForegroundColor Yellow}
function IsDenied($err){$e=$err.Exception.GetBaseException(); return ($e -is [System.UnauthorizedAccessException] -or $e -is [System.Security.SecurityException])}
function Base($p){ if($p.StartsWith('HKLM:')){[Microsoft.Win32.Registry]::LocalMachine}else{[Microsoft.Win32.Registry]::CurrentUser} }
function Add($path,$name,$value,$hive='HKCU'){ [void]$script:items.Add([pscustomobject]@{Path="${hive}:\$path";Name=$name;Value=$value}) }
function Snapshot($i){$k=Get-Item -LiteralPath $i.Path -ErrorAction SilentlyContinue; $exists=$null -ne $k -and $k.GetValueNames() -contains $i.Name; [pscustomobject]@{Path=$i.Path;Name=$i.Name;Exists=$exists;Value=$(if($exists){$k.GetValue($i.Name,$null,'DoNotExpandEnvironmentNames')});Kind=$(if($exists){$k.GetValueKind($i.Name).ToString()})}}
function GB($b){ [math]::Round([double]$b/1GB,1) }
# 탐색기를 끄면 Windows가 일반 권한으로 자동 재시작함 -> 최대 10초 기다린 뒤에도 없을 때만 직접 실행 (관리자 권한 탐색기 방지)
function RestartExplorer{ Write-Host '[처리 중] 탐색기 재시작 (작업표시줄 변경 반영, 열려 있던 파일 탐색기 창이 닫힙니다)' -ForegroundColor Cyan; try{ Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force; for($w=0; $w -lt 10 -and -not (Get-Process explorer -ErrorAction SilentlyContinue); $w++){Start-Sleep -Seconds 1}; if(-not (Get-Process explorer -ErrorAction SilentlyContinue)){Start-Process explorer.exe} }catch{ Write-Host "  탐색기 재시작 실패: 로그아웃 후 다시 로그인하세요. ($($_.Exception.Message))" -ForegroundColor Yellow } }
# 마우스 설정 즉시 반영 (SPI_SETMOUSE: 임계값1, 임계값2, 가속)
function MouseApply($t1,$t2,$acc){ try{ if(-not ('W11.Mouse' -as [type])){Add-Type -Namespace W11 -Name Mouse -MemberDefinition '[DllImport("user32.dll")] public static extern bool SystemParametersInfo(int a,int b,int[] c,int d);'}; return [W11.Mouse]::SystemParametersInfo(4,0,[int[]]@([int]$t1,[int]$t2,[int]$acc),3) }catch{ return $false } }

# =====================================================================
# 하드웨어 점검 (읽기만 함)
# =====================================================================
function Get-HW{
 $L=New-Object System.Collections.Generic.List[string]   # 점검 결과
 $R=New-Object System.Collections.Generic.List[string]   # 직접 해야 하는 권장 사항
 $cpu=@(Get-CimInstance Win32_Processor)
 $cs=Get-CimInstance Win32_ComputerSystem
 $os=Get-CimInstance Win32_OperatingSystem
 $cores=($cpu | Measure-Object NumberOfCores -Sum).Sum
 $threads=($cpu | Measure-Object NumberOfLogicalProcessors -Sum).Sum
 $ramGB=GB $cs.TotalPhysicalMemory
 $bat=@(Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
 $chassis=@(Get-CimInstance Win32_SystemEnclosure | ForEach-Object {$_.ChassisTypes})
 # 케이스 종류로 먼저 판단 (UPS를 연결한 데스크톱은 배터리가 잡혀서 노트북으로 오판할 수 있음)
 $lapT=@($chassis | Where-Object {@(8,9,10,11,12,14,18,21,30,31,32) -contains $_}).Count -gt 0
 $deskT=@($chassis | Where-Object {@(3,4,5,6,7,13,15,16,24,35,36) -contains $_}).Count -gt 0
 $isLaptop=if($lapT){$true}elseif($deskT){$false}else{$bat.Count -gt 0}

 $L.Add("[PC] $($cs.Manufacturer) $($cs.Model) / $(if($isLaptop){'노트북'}else{'데스크톱'}) / $($os.Caption) (빌드 $($os.BuildNumber))")
 $L.Add("[CPU] $($cpu[0].Name.Trim()) / $($cores)코어 $($threads)스레드")

 # 메모리
 $mem=@(Get-CimInstance Win32_PhysicalMemory)
 $speeds=@($mem | ForEach-Object { if($_.ConfiguredClockSpeed){$_.ConfiguredClockSpeed}else{$_.Speed} } | Sort-Object -Unique)
 $L.Add("[메모리] $($ramGB) GB / 모듈 $($mem.Count)개 / 동작 속도 $($speeds -join ', ') MT/s")
 if($ramGB -lt 7.5){$R.Add("메모리 $($ramGB) GB: Windows 11에는 부족합니다. 16 GB 이상 권장.")}
 if($mem.Count -eq 1 -and -not $isLaptop){$R.Add('메모리 1개(싱글 채널): 같은 규격 1개를 더 꽂으면 듀얼 채널이 되어 성능이 오릅니다(특히 내장 그래픽).')}
 if(-not $isLaptop){$R.Add("메모리 동작 속도 $($speeds -join ', ') MT/s가 램 제품 표기 속도보다 낮으면 BIOS에서 XMP/EXPO를 켜세요.")}

 # 그래픽
 $vram=@{}
 Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue | ForEach-Object {
  try{ $p=Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction Stop; $q=$p.'HardwareInformation.qwMemorySize'; if($p.DriverDesc -and $q){$vram[$p.DriverDesc]=[int64]$q} }catch{}
 }
 $gpus=@(Get-CimInstance Win32_VideoController | Where-Object {$_.Name -notmatch 'Basic Display|Remote|Virtual|Parsec|Mirage|DisplayLink'})
 foreach($g in $gpus){
  $vr=if($vram.ContainsKey($g.Name)){$vram[$g.Name]}else{[int64]$g.AdapterRAM}
  $age=if($g.DriverDate){[int]((Get-Date)-$g.DriverDate).TotalDays}else{$null}
  $L.Add("[그래픽] $($g.Name) / VRAM $(GB $vr) GB / 드라이버 $($g.DriverVersion) ($(if($g.DriverDate){$g.DriverDate.ToString('yyyy-MM-dd')}else{'날짜 모름'}))")
  if($age -gt 365){$R.Add("$($g.Name) 드라이버가 $($age)일 지났습니다. 제조사 사이트에서 최신 드라이버를 설치하세요.")}
 }
 $hasDGPU=@($gpus | Where-Object {$_.Name -match 'NVIDIA|Radeon RX|Radeon Pro|Arc\(TM\) [AB]|Arc [AB]'}).Count -gt 0

 # 저장장치
 $sysDiskType='알 수 없음'
 try{
  $sysNum=(Get-Partition -DriveLetter ($env:SystemDrive.TrimEnd(':')) | Select-Object -First 1).DiskNumber
  foreach($d in @(Get-PhysicalDisk)){
   $isSys=($d.DeviceId -eq "$sysNum")
   if($isSys){$sysDiskType="$($d.MediaType)/$($d.BusType)"}
   $L.Add("[저장장치] $($d.FriendlyName) / $($d.MediaType) / $($d.BusType) / $(GB $d.Size) GB$(if($isSys){' (Windows 설치됨)'})")
   if($isSys -and "$($d.MediaType)" -eq 'HDD'){$R.Add('Windows가 HDD에 설치돼 있습니다. SSD로 옮기는 것이 체감 성능 향상이 가장 큽니다.')}
  }
 }catch{$L.Add("[저장장치] 확인 실패: $($_.Exception.Message)")}
 $c=Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
 $freePct=[math]::Round(100*$c.FreeSpace/$c.Size)
 $L.Add("[여유 공간] $($env:SystemDrive) $(GB $c.FreeSpace) GB 남음 / 전체 $(GB $c.Size) GB ($($freePct)%)")
 if($freePct -lt 15){$R.Add("$($env:SystemDrive) 여유 공간이 $($freePct)%입니다. 15% 이상 비워 두세요 (설정 > 시스템 > 저장소 > 정리 권장 사항).")}

 # 시작 프로그램
 $st=@(Get-CimInstance Win32_StartupCommand -ErrorAction SilentlyContinue)
 $L.Add("[시작 프로그램] $($st.Count)개: $(($st | ForEach-Object {$_.Caption} | Sort-Object -Unique) -join ', ')")
 if($st.Count -ge 8){$R.Add("시작 프로그램이 $($st.Count)개입니다. 작업 관리자 > 시작 앱에서 안 쓰는 것을 '사용 안 함'으로 바꾸세요.")}
 # 드라이버가 없거나 오류인 장치 (22 = 사용자가 사용 안 함으로 바꾼 장치는 제외)
 $bad=@(Get-CimInstance Win32_PnPEntity | Where-Object {$_.ConfigManagerErrorCode -ne 0 -and $_.ConfigManagerErrorCode -ne 22})
 $L.Add("[장치 오류] $(if($bad.Count){"$($bad.Count)개: $(($bad | Select-Object -First 5 | ForEach-Object {if($_.Name){$_.Name}else{$_.DeviceID}}) -join ', ')"}else{'없음'})")
 if($bad.Count){$R.Add("드라이버가 없거나 오류인 장치가 $($bad.Count)개 있습니다. 3DP Chip이나 메인보드·노트북 제조사 사이트에서 드라이버를 설치하세요 (장치 관리자의 노란 느낌표 항목).")}
 if($isLaptop){$R.Add('노트북: 충전 중 최고 성능이 필요하면 설정 > 시스템 > 전원 및 배터리 > 전원 모드 > 최고 성능.')}

 # GPU 예약(HAGS): 게임·녹화 프로그램에 따라 효과가 달라 자동으로 바꾸지 않고 현재 상태만 표시
 if($hasDGPU){
  $hs=(Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' -Name HwSchMode -ErrorAction SilentlyContinue).HwSchMode
  $L.Add("[GPU 예약(HAGS)] $(switch($hs){2{'켜짐'}1{'꺼짐'}default{'Windows 기본값'}}) (바꾸려면 설정 > 시스템 > 디스플레이 > 그래픽)")
 }
 # Windows 정품 인증 (읽기만 함)
 try{
  $lic=@(Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL AND LicenseIsAddon=False" -ErrorAction Stop)
  $act=if($lic.Count -eq 0){'확인 불가'}elseif(@($lic | Where-Object {$_.LicenseStatus -eq 1}).Count){'인증됨'}else{'인증 안 됨'}
 }catch{$act='확인 불가'}
 $L.Add("[정품 인증] $act")
 if($act -eq '인증 안 됨'){$R.Add('Windows 정품 인증이 안 돼 있습니다. 설정 > 시스템 > 정품 인증에서 확인하세요.')}

 $lowSpec=($ramGB -lt 7.5) -or ($threads -le 4)
 $L.Add("[판정] $(if($isLaptop){'노트북'}else{'데스크톱'}) / 저사양: $(if($lowSpec){'예'}else{'아니오'}) / 외장 그래픽: $(if($hasDGPU){'있음'}else{'없음'}) / 시스템 디스크: $sysDiskType")

 Write-Host ''; Write-Host '===== 하드웨어 점검 결과 =====' -ForegroundColor Cyan
 $L | ForEach-Object {Write-Host $_}
 if($R.Count -gt 0){Write-Host ''; Write-Host '===== 직접 하면 효과가 큰 것 (스크립트로 못 바꿈) =====' -ForegroundColor Cyan; $R | ForEach-Object {Write-Host "- $_" -ForegroundColor Yellow}}
 Write-Host ''
 (@("점검일: $(Get-Date -Format 'yyyy-MM-dd HH:mm')") + $L + @('','[권장 사항]') + @($R | ForEach-Object {"- $_"})) | Set-Content -LiteralPath $reportFile -Encoding UTF8
 return [pscustomobject]@{IsLaptop=$isLaptop;LowSpec=$lowSpec;HasDGPU=$hasDGPU;FreePct=$freePct;FreeGB=(GB $c.FreeSpace)}
}

# --- 시작 메뉴 ---
if(-not $mode){
 Write-Host ''
 Write-Host '===== Windows 11 성능 최적화 =====' -ForegroundColor Cyan
 Write-Host '  1) 점검 + 설정 적용'
 Write-Host '  2) 되돌리기 (적용 전 원래 상태로)'
 Write-Host '  3) 점검만 (아무것도 바꾸지 않음)'
 Write-Host '  0) 종료'
 if(-not $isAdmin){Write-Host '  ※ 관리자 권한이 아니라서 최대 절전·복원 지점은 건너뜁니다. (브라우저 정책은 PC에 따라 적용될 수 있음)' -ForegroundColor Yellow}
 $sel=''; while(@('0','1','2','3') -notcontains $sel){$sel="$(Read-Host '번호 입력')".Trim()}
 $mode=@{'1'='apply';'2'='restore';'3'='report';'0'='exit'}[$sel]
}
if($mode -eq 'exit'){ Write-Host '종료합니다.'; return }
if($mode -eq 'report'){ [void](Get-HW); Write-Host "점검 결과 저장: $reportFile"; return }

if($mode -eq 'apply'){
 $hw=Get-HW
 if(-not $isAdmin){Write-Host '참고: 관리자 권한이 아니어서 최대 절전·복원 지점은 건너뜁니다. 같은 계정에서 [관리자 권한으로 실행]하면 적용됩니다.' -ForegroundColor Yellow}
 # --- 시스템 복원 지점 (관리자 권한 필요, Windows는 24시간에 1개만 만듦) ---
 if($isAdmin){
  Write-Host '[처리 중] 시스템 복원 지점 만들기 (1분 정도 걸릴 수 있음)' -ForegroundColor Cyan
  try{ $wv=$null; Checkpoint-Computer -Description 'Win11_Performance 적용 전' -RestorePointType MODIFY_SETTINGS -WarningVariable wv -WarningAction SilentlyContinue -ErrorAction Stop
   if($wv){Skip '시스템 복원 지점' "$($wv[0])"}else{Report '시스템 복원 지점 만들기' $true} }
  catch{ Skip '시스템 복원 지점' "만들지 못함 - 시스템 보호가 꺼져 있을 수 있음 ($($_.Exception.Message))" }
 }

 # --- 주로 쓸 브라우저 선택 ---
 Write-Host ''
 Write-Host '주로 쓸 인터넷 브라우저를 고르세요.' -ForegroundColor Cyan
 Write-Host '  1) Chrome   2) Edge   3) Firefox   4) 네이버 웨일   5) Internet Explorer   0) 건너뛰기'
 $br=''; while(@('0','1','2','3','4','5') -notcontains $br){$br="$(Read-Host '번호 입력')".Trim()}
 $brName=@{'1'='Chrome';'2'='Edge';'3'='Firefox';'4'='Whale';'5'='Edge';'0'=''}[$br]
 if($br -eq '5'){Write-Host 'Internet Explorer는 Windows 11에서 따로 실행되지 않습니다(지원 종료). 옛날 사이트는 Edge의 IE 모드로 열어야 하므로 Edge 기준으로 설정합니다.' -ForegroundColor Yellow}
 # Edge는 '권장(Recommended)' 정책으로 설정: 기본값만 바꾸고 사용자가 Edge 설정에서 다시 켤 수 있음 (Microsoft Learn: Can be recommended: Yes)
 # 적용 시 브라우저에 '조직에서 관리' 문구가 보일 수 있음
 $ep='Software\Policies\Microsoft\Edge\Recommended'
 # 예전 버전이 강제 정책 경로에 만든 값(Edge 2개, Chrome 1개)은 정리 (원래 없던 값이고 이 스크립트가 넣은 0일 때만 삭제)
 # PowerShell 5.1의 ConvertFrom-Json은 배열을 한 덩어리로 내보내므로 변수에 먼저 받은 뒤 펼침
 $old=@{}; if(Test-Path -LiteralPath $backup){$bj=ConvertFrom-Json (Get-Content -LiteralPath $backup -Raw -Encoding UTF8); foreach($o in @($bj)){$old["$($o.Path)|$($o.Name)"]=$o}}
 foreach($pn in @(@('HKCU:\Software\Policies\Microsoft\Edge','StartupBoostEnabled'),@('HKCU:\Software\Policies\Microsoft\Edge','BackgroundModeEnabled'),@('HKCU:\Software\Policies\Google\Chrome','BackgroundModeEnabled'))){
  $mp=$pn[0]; $n=$pn[1]; $b=$old["$mp|$n"]
  $v=(Get-ItemProperty -LiteralPath $mp -Name $n -ErrorAction SilentlyContinue).$n
  if($b -and -not $b.Exists -and $v -eq 0){ try{ Remove-ItemProperty -LiteralPath $mp -Name $n -ErrorAction Stop; Write-Host "[정리] 예전 강제 정책 삭제: $mp\$n" -ForegroundColor Cyan }catch{ Write-Host "  예전 정책 $n 정리 실패: $($_.Exception.Message)" -ForegroundColor Yellow } }
 }
 if($brName -and $brName -ne 'Edge'){
  Add $ep StartupBoostEnabled 0      # Edge를 안 쓰면: 로그인할 때 Edge를 미리 띄워 두는 '시작 부스트' 끄기
  Add $ep BackgroundModeEnabled 0    # Edge 창을 닫으면 백그라운드에서도 완전히 종료
 }
 if($brName -eq 'Edge'){ Add $ep BackgroundModeEnabled 0 }   # Edge 사용자: 시작 부스트는 유지(빨리 열림), 창 닫으면 완전히 종료
 # Chrome 백그라운드 실행은 기본값이 꺼짐(Chromium 정책 정의: "If unset, background mode is off at first")이라 정책을 넣지 않음

 # --- 마우스 가속(포인터 정확도 향상) 끄기: 모든 PC ---
 Add 'Control Panel\Mouse' MouseSpeed '0'; Add 'Control Panel\Mouse' MouseThreshold1 '0'; Add 'Control Panel\Mouse' MouseThreshold2 '0'

 $a='Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
 # --- 작업표시줄 앱 우클릭 > '작업 끝내기' (작업 관리자 강제 종료와 같음, Windows 11 23H2 이상) ---
 Add "$a\TaskbarDeveloperSettings" TaskbarEndTask 1
 # --- 성능: 모든 PC ---
 Add 'System\GameConfigStore' GameDVR_Enabled 0                                  # 게임 백그라운드 녹화 끄기 (Win+Alt+R 녹화도 꺼짐)
 Add 'Software\Microsoft\Windows\CurrentVersion\GameDVR' AppCaptureEnabled 0
 Add 'Software\Microsoft\GameBar' AutoGameModeEnabled 1                          # 게임 모드 켜기
 # 창 모드 게임 최적화 켜기 (DX10/11 창 모드·테두리 없는 창 게임의 지연 감소). 같은 값에 다른 그래픽 설정이 있으면 유지하고 이 항목만 바꿈
 $dx='Software\Microsoft\DirectX\UserGpuPreferences'
 $cur=[string](Get-ItemProperty -LiteralPath "HKCU:\$dx" -Name DirectXUserGlobalSettings -ErrorAction SilentlyContinue).DirectXUserGlobalSettings
 if($cur -match 'SwapEffectUpgradeEnable=\d'){$dxv=$cur -replace 'SwapEffectUpgradeEnable=\d','SwapEffectUpgradeEnable=1'}else{if($cur -and -not $cur.EndsWith(';')){$cur+=';'}; $dxv=$cur+'SwapEffectUpgradeEnable=1;'}
 Add $dx DirectXUserGlobalSettings $dxv
 Add 'Control Panel\Desktop' MenuShowDelay '100'                                 # 메뉴 표시 지연 400ms -> 100ms
 # --- 성능: 저사양 PC만 (램 8GB 미만 또는 4스레드 이하) ---
 if($hw.LowSpec){
  Add 'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' EnableTransparency 0   # 투명 효과 끄기
  Add $a TaskbarAnimations 0                                                               # 작업표시줄 애니메이션 끄기
  Add 'Control Panel\Desktop\WindowMetrics' MinAnimate '0'                                 # 창 최소화/최대화 애니메이션 끄기
 }
 # GPU 예약(HAGS)은 게임·녹화 프로그램에 따라 역효과가 있어 자동 적용하지 않음 (예전에 바꾼 값은 2번 되돌리기로 복원 가능)

 Write-Host "레지스트리 설정 $($script:items.Count)개를 처리합니다."
 Write-Host "[처리 중] 기존 설정 백업 중..."
 $saved=@(); if(Test-Path -LiteralPath $backup){$tmp=ConvertFrom-Json (Get-Content -LiteralPath $backup -Raw -Encoding UTF8); $saved=@($tmp)}
 $known=@{}; foreach($s in $saved){$known["$($s.Path)|$($s.Name)"]=$true}
 # 변수에 먼저 받아야 배열이 항목별로 펼쳐짐 (PowerShell 5.1 ConvertFrom-Json 동작)
 $old=@{}; if(Test-Path -LiteralPath $oldBackup){$oj=ConvertFrom-Json (Get-Content -LiteralPath $oldBackup -Raw -Encoding UTF8); foreach($o in @($oj)){$old["$($o.Path)|$($o.Name)"]=$o}}
 $new=@(foreach($i in $script:items){$key="$($i.Path)|$($i.Name)"; if(-not $known.ContainsKey($key)){if($old.ContainsKey($key)){$old[$key]}else{Snapshot $i}}})
 # 임시 파일에 다 쓴 뒤 교체 (저장 중 꺼져도 기존 백업이 깨지지 않음). 실패하면 설정을 바꾸기 전에 멈춤
 if($new.Count -gt 0){ ConvertTo-Json -InputObject @($saved+$new) -Depth 5 | Set-Content -LiteralPath "$backup.tmp" -Encoding UTF8; Move-Item -LiteralPath "$backup.tmp" -Destination $backup -Force; Write-Host "  백업에 $($new.Count)개 항목 기록" }

 $count=0
 foreach($i in $script:items){
  $count++; $label="[$count/$($script:items.Count)] $($i.Name)"; if($i.Name -eq ''){$label="[$count/$($script:items.Count)] 기존 우클릭 메뉴"}
  Write-Host "[처리 중] $label" -ForegroundColor Cyan
  try{
   $kind=if($i.Value -is [string]){'String'}else{'DWord'}
   $key=(Base $i.Path).CreateSubKey($i.Path.Substring(6))
   try { $key.SetValue([string]$i.Name,$i.Value,[Microsoft.Win32.RegistryValueKind]$kind) } finally { $key.Dispose() }
   $key=Get-Item -LiteralPath $i.Path
   if($key.GetValueNames() -notcontains $i.Name -or $key.GetValue($i.Name) -ne $i.Value){throw '설정값 확인 실패'}
   Report $label $true
   if($i.Name -eq 'HwSchMode'){$script:needReboot=$true}
  }catch{
   if(IsDenied $_){Skip $label '권한 없음 (관리자 권한이 필요하거나 Windows가 이 값 변경을 막음)'}
   else{Report $label $false; Write-Host "  원인 (Windows 원본 오류): $($_.Exception.Message)"}
  }
 }

 # --- 작업 끝내기 적용 확인 ---
 $build=[int](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuild
 $et=(Get-ItemProperty -LiteralPath "HKCU:\$a\TaskbarDeveloperSettings" -Name TaskbarEndTask -ErrorAction SilentlyContinue).TaskbarEndTask
 if($et -eq 1){
  Write-Host "[확인] 작업 끝내기 설정값 = 1 (적용됨), Windows 빌드 $build" -ForegroundColor Green
  if($build -lt 22631){Write-Host '  이 Windows 버전에는 작업 끝내기 기능이 없을 수 있습니다. Windows 업데이트로 23H2(빌드 22631) 이상으로 올리세요.' -ForegroundColor Yellow}
 }else{
  Write-Host '[확인 실패] 작업 끝내기 설정값이 저장되지 않았습니다. 설정 창에서 직접 켜 주세요.' -ForegroundColor Red
 }
 # 작업표시줄 메뉴에 바로 반영되도록 항상 탐색기 재시작
 RestartExplorer
 Write-Host '  작업 끝내기 확인: 실행 중인 앱(Chrome 등) 아이콘 우클릭. 파일 탐색기에는 원래 표시되지 않습니다.' -ForegroundColor Yellow
 Write-Host '  그래도 안 보이면 지금 열리는 설정 창(시스템 > 개발자용)에서 [작업 종료]를 켜 주세요.' -ForegroundColor Yellow
 if($et -ne 1 -or $build -lt 22631){ try{Start-Process 'ms-settings:developers'}catch{} }

 # --- 전원 관리 옵션: 데스크톱만 '최고의 성능' (노트북은 배터리·발열 때문에 변경 안 함) ---
 Write-Host "[처리 중] 전원 관리 옵션" -ForegroundColor Cyan
 if($hw.IsLaptop){ Skip '전원 관리 옵션' '노트북이라 변경 안 함 (위 권장 사항 참고)' }
 elseif("$(Read-Host "  '최고의 성능' 전원 구성표로 바꿀까요? 쉬는 중에도 전기·발열이 늘고 체감 차이는 작을 수 있음 (Y/N, 기본 N)")" -notmatch '^[yY]'){ Skip '전원 관리 옵션' '변경 안 함 선택' }
 else{
  try{
   $pw=$null; if(Test-Path -LiteralPath $powerFile){$pw=ConvertFrom-Json (Get-Content -LiteralPath $powerFile -Raw -Encoding UTF8)}
   if(-not $pw){ $o=(powercfg /getactivescheme) -join ' '; if($o -notmatch $guidRx){throw '현재 전원 구성표를 읽지 못함'}; $pw=[pscustomobject]@{Original=$Matches[1];Created=$null} }
   $list=(powercfg /list) -join ' '
   $target=$null
   if($pw.Created -and $list -match [regex]::Escape($pw.Created)){$target=$pw.Created}   # 전에 만든 '최고의 성능' 재사용 (중복 생성 방지)
   if(-not $target){ $o=(powercfg -duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61) -join ' '; if($LASTEXITCODE -eq 0 -and $o -match $guidRx){$target=$Matches[1]; $pw.Created=$target} }
   $name='최고의 성능'
   if(-not $target -and $list -match '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'){$target='8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'; $name='고성능'}
   ConvertTo-Json -InputObject $pw | Set-Content -LiteralPath $powerFile -Encoding UTF8
   if($target){ powercfg /setactive $target | Out-Null; if($LASTEXITCODE -ne 0){throw "powercfg 오류 코드 $LASTEXITCODE"}; Report "전원 관리 옵션: $name" $true }
   else{ Skip '전원 관리 옵션' '이 PC에서는 고성능 구성표를 쓸 수 없음 (최신 대기 모드 PC 등)' }
  }catch{Report '전원 관리 옵션' $false; Write-Host "  원인: $($_.Exception.Message)"}
 }

 # --- 최대 절전 끄기: 데스크톱 + C: 여유 공간 20GB 미만 + 관리자 + 사용자가 Y일 때만 (hiberfil.sys 삭제로 램 용량 정도 공간 확보) ---
 # 끄면 빠른 시작·하이브리드 절전도 꺼져서 정전 시 절전 중이던 작업을 잃을 수 있음
 Write-Host "[처리 중] 최대 절전 파일(hiberfil.sys) 정리" -ForegroundColor Cyan
 if($hw.IsLaptop){ Skip '최대 절전 끄기' '노트북은 최대 절전이 필요해서 유지' }
 elseif($hw.FreeGB -ge 20){ Skip '최대 절전 끄기' "여유 공간이 충분해서 변경 안 함 ($($hw.FreeGB) GB)" }
 elseif(-not $isAdmin){ Skip '최대 절전 끄기' '관리자 권한 필요' }
 elseif("$(Read-Host "  C: 여유 공간이 $($hw.FreeGB) GB입니다. 최대 절전을 꺼서 공간을 확보할까요? 빠른 시작·하이브리드 절전도 꺼짐 (Y/N, 기본 N)")" -notmatch '^[yY]'){ Skip '최대 절전 끄기' '변경 안 함 선택' }
 else{
  try{
   $he=(Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -Name HibernateEnabled -ErrorAction SilentlyContinue).HibernateEnabled
   if($he -eq 0){ Skip '최대 절전 끄기' '이미 꺼져 있음' }
   else{ powercfg /hibernate off | Out-Null; if($LASTEXITCODE -ne 0){throw "powercfg 오류 코드 $LASTEXITCODE"}; ConvertTo-Json -InputObject ([pscustomobject]@{TurnedOff=$true}) | Set-Content -LiteralPath $hibFile -Encoding UTF8; Report '최대 절전 끄기 (빠른 시작도 꺼짐)' $true }
  }catch{Report '최대 절전 끄기' $false; Write-Host "  원인: $($_.Exception.Message)"}
 }

 if(MouseApply 0 0 0){Write-Host '[적용 완료] 마우스 가속 끄기 즉시 반영' -ForegroundColor Green}else{Write-Host '[안내] 마우스 가속 끄기는 로그아웃 후 다시 로그인하면 반영됩니다.' -ForegroundColor Yellow}

 # --- 선택한 브라우저: 설치 확인, 기본 브라우저 지정 안내, 브라우저 안에서 켤 설정 안내 ---
 if($brName){
  Write-Host "[처리 중] 브라우저 설정: $($brName)" -ForegroundColor Cyan
  $paths=@{
   'Chrome'=@("$env:ProgramFiles\Google\Chrome\Application\chrome.exe","${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe","$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe")
   'Firefox'=@("$env:ProgramFiles\Mozilla Firefox\firefox.exe","${env:ProgramFiles(x86)}\Mozilla Firefox\firefox.exe","$env:LOCALAPPDATA\Mozilla Firefox\firefox.exe")
   'Whale'=@("$env:ProgramFiles\Naver\Naver Whale\Application\whale.exe","${env:ProgramFiles(x86)}\Naver\Naver Whale\Application\whale.exe","$env:LOCALAPPDATA\Naver\Naver Whale\Application\whale.exe")
  }
  $ids=@{'Chrome'='Google.Chrome';'Firefox'='Mozilla.Firefox';'Whale'='NAVER.Whale'}
  if($paths.ContainsKey($brName) -and @($paths[$brName] | Where-Object {Test-Path -LiteralPath $_}).Count -eq 0){
   Write-Host "  $($brName) 브라우저가 설치돼 있지 않습니다." -ForegroundColor Yellow
   if(Get-Command winget -ErrorAction SilentlyContinue){
    if("$(Read-Host '  지금 설치할까요? (Y/N)')" -match '^[yY]'){
     winget install --id $ids[$brName] -e --accept-source-agreements --accept-package-agreements
     if($LASTEXITCODE -eq 0){Report "$($brName) 설치" $true}else{Report "$($brName) 설치" $false; Write-Host "  winget 오류 코드 $LASTEXITCODE - 공식 사이트에서 직접 설치하세요."}
    }else{Skip "$($brName) 설치" '설치 안 함 선택'}
   }else{Skip "$($brName) 설치" 'winget이 없음 - 공식 사이트에서 직접 설치하세요.'}
  }
  # --- 기본 브라우저 지정 ---
  # Windows는 프로그램이 기본 브라우저를 직접 바꾸지 못하게 막아 둠 -> 선택한 브라우저의 기본 앱 설정 화면을 바로 열어 버튼 한 번으로 바꾸게 함
  $progRx=@{'Chrome'='^ChromeHTML';'Edge'='^MSEdgeHTM';'Firefox'='^FirefoxURL';'Whale'='Whale'}[$brName]
  $regRx=@{'Chrome'='^Google Chrome$';'Edge'='^Microsoft Edge$';'Firefox'='^Firefox';'Whale'='Whale'}[$brName]
  $curProg=(Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice' -Name ProgId -ErrorAction SilentlyContinue).ProgId
  if($curProg -match $progRx){
   Skip "기본 브라우저 지정" "이미 $($brName)이(가) 기본 브라우저입니다"
  }else{
   # 브라우저가 Windows에 등록한 이름 찾기 (사용자별 설치 = HKCU, 전체 설치 = HKLM)
   $uri='ms-settings:defaultapps'
   foreach($h in @(@{Hive='HKCU:';Param='registeredAppUser'},@{Hive='HKLM:';Param='registeredAppMachine'})){
    $rk=Get-Item -LiteralPath "$($h.Hive)\Software\RegisteredApplications" -ErrorAction SilentlyContinue
    if($rk){ $nm=@($rk.GetValueNames() | Where-Object {$_ -match $regRx}) | Select-Object -First 1; if($nm){ $uri="ms-settings:defaultapps?$($h.Param)=$([uri]::EscapeDataString($nm))"; break } }
   }
   Write-Host "  [안내] 지금 열리는 설정 창에서 맨 위 [기본값으로 설정] 버튼을 누르면 $($brName)이(가) 기본 브라우저가 됩니다." -ForegroundColor Yellow
   if($uri -eq 'ms-settings:defaultapps'){Write-Host "  (설정 창에서 목록의 $($brName)을(를) 먼저 누른 뒤 [기본값으로 설정]을 누르세요)" -ForegroundColor Yellow}
   try{Start-Process $uri}catch{try{Start-Process 'ms-settings:defaultapps'}catch{}}
   $script:requested++
  }
  $tip=@{
   'Chrome'='Chrome 설정 > 성능 > 메모리 절약 모드 켜기, 안 쓰는 확장 프로그램 삭제'
   'Edge'='Edge 설정 > 시스템 및 성능 > 효율성 모드·절전 탭 켜기, 안 쓰는 확장 프로그램 삭제'
   'Firefox'='Firefox 설정 > 일반 > 성능에서 권장 성능 설정 사용 유지, 안 쓰는 부가 기능 삭제'
   'Whale'='웨일 설정에서 종료 후 백그라운드 실행 끄기·메모리 절약 기능 켜기, 안 쓰는 확장 프로그램 삭제'
  }[$brName]
  Write-Host "  [직접 설정 권장] $tip (메뉴 위치는 버전에 따라 다를 수 있음)" -ForegroundColor Yellow
 }
}
elseif($mode -eq 'restore'){
 if(!(Test-Path -LiteralPath $backup) -and !(Test-Path -LiteralPath $powerFile) -and !(Test-Path -LiteralPath $hibFile)){Write-Host '되돌릴 백업이 없습니다. (설정 적용을 한 번도 하지 않았거나 백업 파일이 지워짐)' -ForegroundColor Yellow; return}
 $tmp=@(); if(Test-Path -LiteralPath $backup){$tmp=ConvertFrom-Json (Get-Content -LiteralPath $backup -Raw -Encoding UTF8)}
 foreach($i in @($tmp)){
  Write-Host "[처리 중] 복원 $($i.Path) $($i.Name)" -ForegroundColor Cyan
  try{
   $base=Base $i.Path
   if($i.Exists){
    $k=$base.CreateSubKey($i.Path.Substring(6)); try{$k.SetValue([string]$i.Name,$i.Value,[Microsoft.Win32.RegistryValueKind]$i.Kind)}finally{$k.Dispose()}
   }elseif(Test-Path -LiteralPath $i.Path){
    $k=$base.OpenSubKey($i.Path.Substring(6),$true); try{$k.DeleteValue([string]$i.Name,$false)}finally{$k.Dispose()}
    if($i.Name -eq ''){
     foreach($kp in @($i.Path,(Split-Path $i.Path -Parent))){ $g=Get-Item -LiteralPath $kp -ErrorAction SilentlyContinue; if($g -and $g.ValueCount -eq 0 -and $g.SubKeyCount -eq 0){Remove-Item -LiteralPath $kp -Force} }
    }
   }
   Report "복원 $($i.Name)" $true
   if($i.Name -eq 'HwSchMode'){$script:needReboot=$true}
  }catch{
   if(IsDenied $_){Skip "복원 $($i.Name)" '권한 없음 (관리자 권한으로 실행 필요)'}
   else{Report "복원 $($i.Name)" $false; Write-Host "  원인 (Windows 원본 오류): $($_.Exception.Message)"}
  }
 }
 if(Test-Path -LiteralPath $powerFile){
  try{ $pw=ConvertFrom-Json (Get-Content -LiteralPath $powerFile -Raw -Encoding UTF8); powercfg /setactive $pw.Original | Out-Null; if($LASTEXITCODE -ne 0){throw "powercfg 오류 코드 $LASTEXITCODE"}; Report '복원 전원 관리 옵션' $true }catch{Report '복원 전원 관리 옵션' $false; Write-Host "  원인: $($_.Exception.Message)"}
 }
 if(@(@($tmp) | Where-Object {$_.Name -eq 'TaskbarEndTask'}).Count -gt 0){ RestartExplorer }
 $m=Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Mouse' -ErrorAction SilentlyContinue
 if($m){[void](MouseApply $m.MouseThreshold1 $m.MouseThreshold2 $m.MouseSpeed)}
 if(Test-Path -LiteralPath $hibFile){
  if(-not $isAdmin){ Skip '복원 최대 절전' '관리자 권한으로 실행해야 다시 켤 수 있음' }
  else{ try{ powercfg /hibernate on | Out-Null; if($LASTEXITCODE -ne 0){throw "powercfg 오류 코드 $LASTEXITCODE"}; Remove-Item -LiteralPath $hibFile -Force; Report '복원 최대 절전 켜기' $true }catch{Report '복원 최대 절전' $false; Write-Host "  원인: $($_.Exception.Message)"} }
 }
}
else{return}

Write-Host "투명 효과·애니메이션·메뉴 지연 설정은 로그아웃 후 다시 로그인하면 반영됩니다."
if($mode -eq 'apply'){
 Write-Host "작업 끝내기: 작업표시줄 앱 아이콘 우클릭 > 작업 끝내기 (Windows 11 23H2 이상, 저장 안 한 내용은 사라짐)"
 Write-Host "  메뉴가 안 보이면: 설정 > 시스템 > 개발자용 > 작업 끝내기 켜기"
}
$script:rebootNow=$false
if($script:needReboot){
 Write-Host 'GPU 예약(HwSchMode) 복원은 재부팅 후 적용됩니다.' -ForegroundColor Yellow
 $script:rebootNow="$(Read-Host '  지금 재부팅할까요? (Y=지금 / N=나중에)')" -match '^[yY]'
 if(-not $script:rebootNow){Write-Host '  나중에 직접 재부팅하세요.' -ForegroundColor Yellow}
}
Write-Host "완료: 성공 $($script:success) / 실패 $($script:failed) / 건너뜀 $($script:skipped) / 요청(미확인) $($script:requested)"
Write-Host "레지스트리 확인과 실제 화면 반영은 다를 수 있습니다."
Write-Host "백업 위치: $backup"
Write-Host "하드웨어 점검 결과: $reportFile"
Write-Host '결과 기록: %LOCALAPPDATA%\Win11Clean\last-run-perf.txt'
Write-Host '되돌리기: 이 파일을 다시 실행해서 2번 선택 (시스템 복원 지점으로도 되돌릴 수 있음)'
} finally { Stop-Transcript | Out-Null }
if($script:rebootNow){ shutdown.exe /r /t 15 /c '설정 적용을 위해 15초 후 재부팅합니다.'; Write-Host '15초 후 재부팅합니다. 열려 있는 작업을 저장하세요. (취소: 명령 프롬프트에서 shutdown /a)' -ForegroundColor Yellow }
if($script:failed -gt 0){exit 1}
exit 0
