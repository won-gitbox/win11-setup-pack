@echo off
setlocal
set "SELF=%~f0"
set "WIN11_RESTORE="
if /i "%~1"=="restore" set "WIN11_RESTORE=1"
powershell.exe -NoProfile -Command "$s=Get-Content -LiteralPath $env:SELF -Raw -Encoding UTF8; & ([scriptblock]::Create(($s -split '(?m)^# POWERSHELL\r?$',2)[1]))"
set "RESULT=%errorlevel%"
pause
exit /b %RESULT%
# POWERSHELL
$ErrorActionPreference='Stop'
if ([int](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber -lt 22000) { throw 'Windows 11에서만 실행할 수 있습니다.' }
$dir=Join-Path $env:LOCALAPPDATA 'Win11Clean'; New-Item -ItemType Directory -Force $dir | Out-Null
# v3/v4와 같은 백업 파일을 계속 사용 (처음 값 유지, 새 항목만 추가 기록)
$backup=Join-Path $dir 'original-v3.json'
Start-Transcript -Path (Join-Path $dir 'last-run-ui.txt') -Force | Out-Null
try {
$script:items=New-Object System.Collections.ArrayList
$script:success=0
$script:skipped=0
$script:requested=0
$script:failed=0
function Report($name,$ok){if($ok){$script:success++; Write-Host "[적용 완료] $name" -ForegroundColor Green}else{$script:failed++; Write-Host "[실패] $name" -ForegroundColor Red}}
function Skip($name,$why){$script:skipped++; Write-Host "[건너뜀] $name - $why" -ForegroundColor Yellow}
function IsDenied($err){$e=$err.Exception.GetBaseException(); return ($e -is [System.UnauthorizedAccessException] -or $e -is [System.Security.SecurityException])}
function Add($path,$name,$value){ [void]$script:items.Add([pscustomobject]@{Path="HKCU:\$path";Name=$name;Value=$value}) }
function Snapshot($i){$k=Get-Item -LiteralPath $i.Path -ErrorAction SilentlyContinue; $exists=$null -ne $k -and $k.GetValueNames() -contains $i.Name; [pscustomobject]@{Path=$i.Path;Name=$i.Name;Exists=$exists;Value=$(if($exists){$k.GetValue($i.Name,$null,'DoNotExpandEnvironmentNames')});Kind=$(if($exists){$k.GetValueKind($i.Name).ToString()})}}

# --- 작업표시줄 / 시작 메뉴 / 파일 탐색기 ---
$a='Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
Add $a TaskbarAl 0; Add $a TaskbarDa 0; Add $a ShowTaskViewButton 0; Add $a ShowSyncProviderNotifications 0; Add $a HideFileExt 0; Add $a Start_IrisRecommendations 0; Add $a Start_AccountNotifications 0; Add $a Start_TrackDocs 0; Add $a Start_TrackProgs 0; Add $a LaunchTo 1
Add $a ShowCopilotButton 0                                   # [추가] 작업표시줄 Copilot 버튼 숨김 (버튼이 있는 빌드에서만 의미 있음)
# '작업 끝내기'(작업표시줄 우클릭 강제 종료)는 2_Win11_Performance.bat으로 옮김
# --- 검색 ---
Add 'Software\Microsoft\Windows\CurrentVersion\Search' SearchboxTaskbarMode 0
Add 'Software\Microsoft\Windows\CurrentVersion\Search' BingSearchEnabled 0   # [추가] 시작 검색의 Bing 웹 결과 끄기 (최신 빌드에서는 효과 없을 수 있음)
Add 'Software\Microsoft\Windows\CurrentVersion\SearchSettings' IsDynamicSearchBoxEnabled 0
Add 'Software\Policies\Microsoft\Windows\Explorer' DisableSearchBoxSuggestions 1   # 정책 경로: PC에 따라 관리자 권한이 필요할 수 있음 (막히면 건너뜀)
# --- 광고·추천 콘텐츠 ---
$c='Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
foreach($n in 'SubscribedContent-310093Enabled','SubscribedContent-338387Enabled','SubscribedContent-338388Enabled','SubscribedContent-338389Enabled','SubscribedContent-338393Enabled','SubscribedContent-353694Enabled','SubscribedContent-353696Enabled','SilentInstalledAppsEnabled','SystemPaneSuggestionsEnabled','RotatingLockScreenOverlayEnabled'){Add $c $n 0}   # [추가] 338387 = 잠금 화면 팁·재미있는 정보
Add 'Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' Enabled 0
Add 'Software\Microsoft\Windows\CurrentVersion\Privacy' TailoredExperiencesWithDiagnosticDataEnabled 0
Add 'Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement' ScoobeSystemSettingEnabled 0
Add 'Software\Microsoft\Windows\CurrentVersion\Explorer' ShowRecent 0; Add 'Software\Microsoft\Windows\CurrentVersion\Explorer' ShowFrequent 0
# 우클릭 메뉴는 Windows 11 기본 메뉴를 사용 (기존 Win10식 메뉴 설정은 제거함)
# --- 바탕화면 아이콘 간격 (-1125 = Windows 기본값으로 되돌림) ---
Add 'Control Panel\Desktop\WindowMetrics' IconSpacing '-1125'
Add 'Control Panel\Desktop\WindowMetrics' IconVerticalSpacing '-1125'

# 시작 메뉴 (명령 프롬프트에서 'restore'를 붙여 실행하면 메뉴 없이 바로 되돌리기)
if($env:WIN11_RESTORE -eq '1'){$choice='2'}
else{
 Write-Host ''
 Write-Host '===== Windows 11 화면 정리 =====' -ForegroundColor Cyan
 Write-Host '  1) 설정 적용 (Windows 10 스타일·광고 끄기)'
 Write-Host '  2) 되돌리기 (적용 전 원래 상태로)'
 Write-Host '  0) 종료'
 $choice=''; while(@('0','1','2') -notcontains $choice){$choice="$(Read-Host '번호 입력')".Trim()}
}
if($choice -eq '1'){
 Write-Host "설정 $($script:items.Count)개를 처리합니다."
 Write-Host "[처리 중] 기존 설정 백업 중..."
 # 백업이 이미 있으면 처음 값은 그대로 두고, 백업에 없는 새 항목만 추가 기록
 $saved=@(); if(Test-Path -LiteralPath $backup){$tmp=ConvertFrom-Json (Get-Content -LiteralPath $backup -Raw -Encoding UTF8); $saved=@($tmp)}
 $known=@{}; foreach($s in $saved){$known["$($s.Path)|$($s.Name)"]=$true}
 $new=@(foreach($i in $script:items){if(-not $known.ContainsKey("$($i.Path)|$($i.Name)")){Snapshot $i}})
 # 임시 파일에 다 쓴 뒤 교체 (저장 중 꺼져도 기존 백업이 깨지지 않음). 실패하면 설정을 바꾸기 전에 멈춤
 if($new.Count -gt 0){ ConvertTo-Json -InputObject @($saved+$new) -Depth 5 | Set-Content -LiteralPath "$backup.tmp" -Encoding UTF8; Move-Item -LiteralPath "$backup.tmp" -Destination $backup -Force; Write-Host "  백업에 $($new.Count)개 항목 기록" }
 $count=0
 foreach($i in $script:items){
  $count++; $label="[$count/$($script:items.Count)] $($i.Name)"; if($i.Name -eq ''){$label="[$count/$($script:items.Count)] 기존 우클릭 메뉴"}
  Write-Host "[처리 중] $label" -ForegroundColor Cyan
  try{
   $kind=if($i.Value -is [string]){'String'}else{'DWord'}
   $key=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($i.Path.Substring(6))
   try { $key.SetValue([string]$i.Name,$i.Value,[Microsoft.Win32.RegistryValueKind]$kind) } finally { $key.Dispose() }
   $key=Get-Item -LiteralPath $i.Path
   if($key.GetValueNames() -notcontains $i.Name -or $key.GetValue($i.Name) -ne $i.Value){throw '설정값 확인 실패'}
   Report $label $true
  }catch{
   if(IsDenied $_){Skip $label '권한 없음 (관리자 권한이 필요하거나 Windows가 이 값 변경을 막음)'}
   else{Report $label $false; Write-Host "  원인 (Windows 원본 오류): $($_.Exception.Message)"}
  }
 }
 # 예전에 이 스크립트로 바꾼 기존(Win10식) 우클릭 메뉴가 남아 있으면 지워서 Windows 11 기본 메뉴로 되돌림
 $ctxKey='HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}'
 if(Test-Path -LiteralPath $ctxKey){
  Write-Host '[처리 중] Windows 11 기본 우클릭 메뉴로 복원' -ForegroundColor Cyan
  try{ Remove-Item -LiteralPath $ctxKey -Recurse -Force; Report 'Windows 11 기본 우클릭 메뉴로 복원' $true }catch{ Report 'Windows 11 기본 우클릭 메뉴로 복원' $false; Write-Host "  원인 (Windows 원본 오류): $($_.Exception.Message)" }
 }
 # Unpin only when the Windows shell exposes the unpin verb; never uninstall Store or Mail.
 Write-Host "[처리 중] 메일 및 스토어 작업표시줄 고정 해제" -ForegroundColor Cyan
 try{$shell=New-Object -ComObject Shell.Application; $folder=$shell.Namespace('shell:AppsFolder'); $found=0; foreach($app in $folder.Items()){if($app.Path -match 'WindowsStore|windowscommunicationsapps|OutlookForWindows'){foreach($verb in $app.Verbs()){if(($verb.Name -replace '&','') -match 'Unpin from taskbar|작업 표시줄에서 제거|작업 표시줄에서 고정 해제'){$verb.DoIt(); $found++; $script:requested++; Write-Host "[요청 완료] $($app.Name) 고정 해제 요청 (실제 반영 미확인)" -ForegroundColor Yellow}}}}; if($found -eq 0){Skip '메일/스토어 고정 해제' '명령을 찾지 못함 (앱이 없거나 이미 해제됐거나 Windows가 지원하지 않음)'}}catch{$script:failed++; Write-Host "[실패] 작업표시줄 고정 해제 실패: $($_.Exception.Message)" -ForegroundColor Red}
}elseif($choice -eq '2'){
 if(!(Test-Path -LiteralPath $backup)){Write-Host '되돌릴 백업이 없습니다. (설정 적용을 한 번도 하지 않았거나 백업 파일이 지워짐)' -ForegroundColor Yellow; return}
 $tmp=ConvertFrom-Json (Get-Content -LiteralPath $backup -Raw -Encoding UTF8)
 # 이 파일이 바꾸는 항목만 복원 (v6에서 같이 백업된 성능 항목은 2_Win11_Performance.bat이 담당)
 $mine=@{}; foreach($x in $script:items){$mine["$($x.Path)|$($x.Name)"]=$true}
 foreach($i in @(@($tmp) | Where-Object {$mine.ContainsKey("$($_.Path)|$($_.Name)")})){
  Write-Host "[처리 중] 복원 $($i.Path) $($i.Name)" -ForegroundColor Cyan
  try{
   if($i.Exists){
    $k=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($i.Path.Substring(6)); try{$k.SetValue([string]$i.Name,$i.Value,[Microsoft.Win32.RegistryValueKind]$i.Kind)}finally{$k.Dispose()}
   }elseif(Test-Path -LiteralPath $i.Path){
    $k=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($i.Path.Substring(6),$true); try{$k.DeleteValue([string]$i.Name,$false)}finally{$k.Dispose()}
    # 우클릭 메뉴 키는 값이 비면 InprocServer32와 상위 {86ca...} 키까지 삭제해야 Windows 11 메뉴로 돌아옴
    if($i.Name -eq ''){
     $p=$i.Path
     foreach($kp in @($p,(Split-Path $p -Parent))){ $g=Get-Item -LiteralPath $kp -ErrorAction SilentlyContinue; if($g -and $g.ValueCount -eq 0 -and $g.SubKeyCount -eq 0){Remove-Item -LiteralPath $kp -Force} }
    }
   }
   Report "복원 $($i.Name)" $true
  }catch{
   if(IsDenied $_){Skip "복원 $($i.Name)" '권한 없음 (관리자 권한 필요)'}
   else{Report "복원 $($i.Name)" $false; Write-Host "  원인 (Windows 원본 오류): $($_.Exception.Message)"}
  }
 }
}else{Write-Host '종료합니다.'; return}

# 작업표시줄·우클릭 메뉴 변경을 바로 반영하려고 탐색기 재시작 (열린 파일 탐색기 창은 닫힘)
Write-Host "[처리 중] 탐색기 재시작 (열려 있던 파일 탐색기 창이 닫힙니다)" -ForegroundColor Cyan
try{
 Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force
 # Windows가 탐색기를 자동으로 다시 켤 때까지 최대 10초 기다림
 for($w=0; $w -lt 10 -and -not (Get-Process explorer -ErrorAction SilentlyContinue); $w++){Start-Sleep -Seconds 1}
 if(-not (Get-Process explorer -ErrorAction SilentlyContinue)){Start-Process explorer.exe}
}catch{Write-Host "  탐색기 재시작 실패: 직접 로그아웃 후 다시 로그인하세요. ($($_.Exception.Message))" -ForegroundColor Yellow}

Write-Host "바탕화면 아이콘 간격: Windows 기본값(-1125)으로 설정. 반영하려면 로그아웃 후 다시 로그인하세요."
Write-Host "완료: 성공 $($script:success) / 실패 $($script:failed) / 건너뜀 $($script:skipped) / 요청(미확인) $($script:requested)"
Write-Host "레지스트리 확인과 실제 화면 반영은 다를 수 있습니다."
Write-Host "백업 위치: $backup"
Write-Host '결과 기록: %LOCALAPPDATA%\Win11Clean\last-run-ui.txt'
Write-Host '되돌리기: 이 파일을 다시 실행해서 2번 선택'
} finally { Stop-Transcript | Out-Null }
if($script:failed -gt 0){exit 1}
exit 0
