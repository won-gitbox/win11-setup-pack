@echo off
setlocal
set "SELF=%~f0"
set "WIN11_ARG=%~1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$s=Get-Content -LiteralPath $env:SELF -Raw -Encoding UTF8; & ([scriptblock]::Create(($s -split '(?m)^# POWERSHELL\r?$',2)[1]))"
set "RESULT=%errorlevel%"
if "%RESULT%"=="99" exit /b 0
pause
exit /b %RESULT%
# POWERSHELL
# 새 Windows 설치 후 실행: 1) 프로그램 최신 버전 설치  2) NVIDIA 최신 그래픽 드라이버 설치  3) 3DP Chip 받기
# 프로그램을 추가하려면 $apps 목록에 한 줄 추가. ID 찾기: winget search 이름

# 관리자 권한 확인 (net session은 Server 서비스가 꺼져 있으면 관리자여도 실패해 UAC 창이 반복될 수 있어 Windows 권한 정보로 직접 확인)
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    if ($env:WIN11_ARG -eq 'elevated') { Write-Host '관리자 권한을 얻지 못했습니다. 파일을 우클릭 > [관리자 권한으로 실행]으로 다시 실행하세요.' -ForegroundColor Red; exit 1 }
    try {
        Start-Process -FilePath $env:SELF -ArgumentList 'elevated' -Verb RunAs -ErrorAction Stop
        exit 99   # 관리자 권한 창에서 계속 진행 -> 이 창은 바로 닫음
    } catch {
        Write-Host '관리자 권한 요청이 취소되었습니다. 이 파일은 프로그램·드라이버 설치를 위해 관리자 권한이 필요합니다.' -ForegroundColor Red
        exit 1
    }
}
function SignedBy($f, $pattern) {
    # 디지털 서명이 정상(Valid)이고 서명한 회사가 예상과 같을 때만 true
    $s = Get-AuthenticodeSignature -LiteralPath $f
    Write-Host "  서명: $($s.Status) / $($s.SignerCertificate.Subject)"
    return ($s.Status -eq 'Valid' -and "$($s.SignerCertificate.Subject)" -match $pattern)
}

$apps = @(
    @{Id='Google.Chrome';        Name='Chrome'}
    @{Id='Bandisoft.Bandizip';   Name='반디집'}
    @{Id='emoacht.Monitorian';   Name='Monitorian'}
    @{Id='voidtools.Everything'; Name='Everything'}
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$dir = Join-Path $env:LOCALAPPDATA 'Win11Clean'; New-Item -ItemType Directory -Force $dir | Out-Null
Start-Transcript -Path (Join-Path $dir 'last-run-setup.txt') -Force | Out-Null
$ok=@(); $skip=@(); $fail=@(); $reboot=$false

# 재부팅 대기 상태 확인 (Windows 업데이트가 재부팅을 기다리는 중이면 프로그램·드라이버 설치가 실패할 수 있음)
$rbKeys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
if (@($rbKeys | Where-Object { Test-Path -LiteralPath $_ }).Count -gt 0) {
    Write-Host '[주의] Windows 업데이트 때문에 재부팅이 필요한 상태입니다. 재부팅한 뒤 실행하는 것을 권장합니다.' -ForegroundColor Yellow
    if ("$(Read-Host '  지금 재부팅할까요? (Y=지금 재부팅 후 이 파일 다시 실행 / N=나중에, 이번에는 그대로 진행)')" -match '^[yY]') {
        Stop-Transcript | Out-Null
        shutdown.exe /r /t 15 /c 'Windows 업데이트 마무리를 위해 15초 후 재부팅합니다.'
        Write-Host '15초 후 재부팅합니다. 재부팅 뒤 이 파일을 다시 실행하세요. (취소: 명령 프롬프트에서 shutdown /a)' -ForegroundColor Yellow
        exit 0
    }
}

# =====================================================================
# 1) 프로그램 설치 (winget = 항상 최신 버전)
# =====================================================================
Write-Host "`n===== 1/3 프로그램 설치 =====" -ForegroundColor Cyan
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Write-Host 'winget이 아직 준비되지 않았습니다. 열리는 Microsoft Store 창에서 [앱 설치 관리자]를 업데이트한 뒤 다시 실행하세요.' -ForegroundColor Red
    Start-Process 'ms-windows-store://pdp/?ProductId=9NBLGGH4NNS1'
    $fail += '프로그램 설치 전체 (winget 없음)'
} else {
    winget source update --name winget | Out-Null
    foreach ($a in $apps) {
        Write-Host "[처리 중] $($a.Name)" -ForegroundColor Cyan
        winget install --id $a.Id --exact --source winget --silent --accept-package-agreements --accept-source-agreements
        $code = $LASTEXITCODE
        # Chrome은 winget 설치 파일 확인값이 자주 어긋나 실패함 -> Google 공식 설치 파일로 다시 시도
        # 단, '이미 설치됨/업데이트 없음' 코드이거나 Chrome이 어디든(전체·사용자별) 설치돼 있으면 다시 설치하지 않음
        $chromeExists = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe" | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }).Count -gt 0
        if ($a.Id -eq 'Google.Chrome' -and @(0, -1978335135, -1978335189) -notcontains $code -and -not $chromeExists) {
            Write-Host '  winget 설치 실패 -> Google 공식 설치 파일로 다시 시도' -ForegroundColor Yellow
            $cf = Join-Path $env:TEMP 'chrome_installer.exe'
            & curl.exe -L --fail -s -o $cf 'https://dl.google.com/chrome/install/latest/chrome_installer.exe'
            if ($LASTEXITCODE -eq 0) {
                if (SignedBy $cf 'Google LLC') { $cp = Start-Process -FilePath $cf -ArgumentList '/silent','/install' -Wait -PassThru; if ($cp.ExitCode -eq 0) { $code = 0 } }
                else { Write-Host '  [실패] Chrome 설치 파일 서명이 Google이 아니라 실행하지 않습니다.' -ForegroundColor Red }
            }
        }
        switch ($code) {
            0           { $ok   += $a.Name; Write-Host "[설치 완료] $($a.Name)" -ForegroundColor Green }
            -1978335189 { $skip += $a.Name; Write-Host "[건너뜀] $($a.Name) - 이미 최신 버전" -ForegroundColor Yellow }
            -1978335135 { $skip += $a.Name; Write-Host "[건너뜀] $($a.Name) - 이미 설치됨" -ForegroundColor Yellow }
            default     { $fail += $a.Name; Write-Host "[실패] $($a.Name) - 오류 코드 $code" -ForegroundColor Red }
        }
    }
}

# =====================================================================
# 2) NVIDIA 그래픽 드라이버: 내 그래픽카드 이름으로 NVIDIA 공식 서버에서 최신 버전 조회 -> 다운로드 -> 설치
# =====================================================================
Write-Host "`n===== 2/3 NVIDIA 그래픽 드라이버 =====" -ForegroundColor Cyan
$nvPage = 'https://www.nvidia.com/ko-kr/drivers/'
function Norm($s){ ("$s" -replace '^\s*NVIDIA\s+','').Trim().ToLower() }
try {
    $nvDev = @(Get-CimInstance Win32_PnPEntity | Where-Object { $_.PNPClass -eq 'Display' -and "$($_.HardwareID)" -match 'VEN_10DE' })
    if ($nvDev.Count -eq 0) {
        $skip += 'NVIDIA 드라이버'; Write-Host '[건너뜀] NVIDIA 그래픽카드가 없습니다.' -ForegroundColor Yellow
    } else {
        $gpu = @(Get-CimInstance Win32_VideoController | Where-Object { $_.Name -match 'NVIDIA' } | Select-Object -ExpandProperty Name) | Select-Object -First 1
        if (-not $gpu) { throw '그래픽카드 모델명을 읽지 못함 (Windows 기본 드라이버 상태). 몇 분 뒤 Windows 업데이트가 끝나면 다시 실행하거나 열리는 NVIDIA 페이지에서 직접 받으세요.' }
        Write-Host "  그래픽카드: $gpu"
        # 제품 목록에서 내 그래픽카드의 시리즈 ID(psid)·제품 ID(pfid) 찾기
        $xml = [xml](Invoke-WebRequest -UseBasicParsing -Uri 'https://www.nvidia.com/Download/API/lookupValueSearch.aspx?TypeID=3').Content
        $hit = @($xml.LookupValueSearch.LookupValues.LookupValue | Where-Object { (Norm $_.Name) -eq (Norm $gpu) }) | Select-Object -First 1
        if (-not $hit) { throw "NVIDIA 제품 목록에서 '$gpu'를 찾지 못함" }
        # 최신 Game Ready(WHQL, DCH) 드라이버 조회
        $api = "https://gfwsl.geforce.com/services_toolkit/services/com/nvidia/services/AjaxDriverService.php?func=DriverManualLookup&psid=$($hit.ParentID)&pfid=$($hit.Value)&osID=57&languageCode=1033&isWHQL=1&dch=1&sort1=0&numberOfResults=1"
        $info = (Invoke-RestMethod -UseBasicParsing -Uri $api).IDS[0].downloadInfo
        $url = "$($info.DownloadURL)"; $ver = "$($info.Version)"
        if ($url -notmatch '^https://[a-z.]*download\.nvidia\.com/.+\.exe$') { throw "다운로드 주소가 올바르지 않음: $url" }
        $cur = (Get-CimInstance Win32_VideoController | Where-Object { $_.Name -eq $gpu } | Select-Object -First 1).DriverVersion
        Write-Host "  최신 버전: $ver ($([uri]::UnescapeDataString("$($info.ReleaseDateTime)")))  /  현재 드라이버: $cur"
        # 현재 버전 비교 (Windows 표기 31.0.15.6214 -> NVIDIA 표기 562.14)
        $curNv = ''
        $pv = "$cur".Split('.')
        if ($pv.Count -eq 4) { $d = $pv[2] + $pv[3]; if ($d.Length -ge 5) { $d = $d.Substring($d.Length-5); $curNv = $d.Substring(0,3) + '.' + $d.Substring(3) } }
        # 버전 크기로 비교 (같은 문자열 비교만 하면 현재 드라이버가 더 새 버전일 때 낮은 버전으로 내려 설치하게 됨)
        $vCur = $null; $vNew = $null
        if (-not [version]::TryParse($ver, [ref]$vNew)) { throw "NVIDIA 최신 버전 정보를 읽지 못함: '$ver'" }
        [void][version]::TryParse($curNv, [ref]$vCur)   # 읽지 못하면(드라이버 없음 등) 설치 진행
        if ($vCur -and $vCur -ge $vNew) {
            $skip += "NVIDIA 드라이버 $curNv"; Write-Host "[건너뜀] 현재 드라이버($curNv)가 최신($ver)과 같거나 더 새 버전입니다." -ForegroundColor Yellow
        } else {
            $file = Join-Path $env:USERPROFILE "Downloads\$(Split-Path $url -Leaf)"
            Write-Host "[처리 중] 다운로드 (약 700MB 내외): $file"
            & curl.exe -L --fail -o $file $url
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path $file)) { throw "다운로드 실패 (curl 오류 $LASTEXITCODE)" }
            if (-not (SignedBy $file 'NVIDIA Corporation')) { throw "설치 파일 서명이 NVIDIA가 아니거나 정상이 아니라 실행하지 않음: $file" }
            Write-Host '[처리 중] 설치 (화면이 몇 번 깜빡일 수 있음)'
            $p = Start-Process -FilePath $file -ArgumentList '-s','-noreboot' -Wait -PassThru
            if ($p.ExitCode -eq 0) { $ok += "NVIDIA 드라이버 $ver"; $reboot = $true; Write-Host "[설치 완료] NVIDIA 드라이버 $ver" -ForegroundColor Green }
            else { $fail += 'NVIDIA 드라이버 설치'; Write-Host "[실패] 설치 오류 코드 $($p.ExitCode) - 받은 파일을 직접 더블클릭해서 설치하세요: $file" -ForegroundColor Red }
        }
    }
} catch {
    $fail += 'NVIDIA 드라이버'
    Write-Host "[실패] NVIDIA 드라이버: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "  NVIDIA 공식 드라이버 페이지를 엽니다: $nvPage" -ForegroundColor Yellow
    Start-Process $nvPage
}

# =====================================================================
# 3) 3DP Chip: 공식 한국어 다운로드 페이지에 적힌 최신 파일을 받고 설치 창 띄우기 (설치는 직접 진행)
# =====================================================================
Write-Host "`n===== 3/3 3DP Chip =====" -ForegroundColor Cyan
# 3DP 서버는 Referer(어느 페이지에서 왔는지)가 없는 파일 요청을 404로 막음 -> 모든 파일 요청에 공식 다운로드 페이지를 Referer로 붙임
# 파일 이름을 추측하지 않고, 공식 다운로드 페이지에 적힌 exe 주소를 그대로 사용 (이름 규칙이 바뀌어도 동작)
$chipPage = 'https://www.3dpchip.com/3dp/chip_down_kor.php'
$chipUrl = $null
$html = (& curl.exe -s -L --fail $chipPage) -join "`n"
if ($LASTEXITCODE -eq 0 -and $html -match 'https://www\.3dpchip\.com/new/3DP_Chip_v\d+\.exe') {
    $cand = $Matches[0]
    # 파일 앞부분 1바이트만 요청해서 실제 exe가 오는지 확인
    $r = & curl.exe -s -L -o NUL -r 0-0 -e $chipPage -w '%{http_code}|%{content_type}' $cand
    if ($r -match '^(200|206)\|' -and $r -notmatch 'html') { $chipUrl = $cand } else { Write-Host "  파일 확인 실패: $cand ($r)" -ForegroundColor Yellow }
}
if (-not $chipUrl) {
    $fail += '3DP Chip (최신 파일 못 찾음)'
    Write-Host '[실패] 3DP Chip 최신 파일을 찾지 못했습니다. 공식 다운로드 페이지를 엽니다.' -ForegroundColor Red
    Start-Process $chipPage
} else {
    $chipFile = Join-Path $env:USERPROFILE "Downloads\$(Split-Path $chipUrl -Leaf)"
    Write-Host "[처리 중] 다운로드: $chipUrl"
    & curl.exe -L --fail -e $chipPage -o $chipFile $chipUrl
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $chipFile)) {
        $fail += '3DP Chip 다운로드'; Write-Host "[실패] 다운로드 오류 $LASTEXITCODE" -ForegroundColor Red
    } else {
        # 관리자 권한으로 실행되므로 서명이 정상(Valid)이고 서명자가 3DP일 때만 실행
        if (-not (SignedBy $chipFile '^CN=3DP,')) {
            $fail += '3DP Chip 서명 확인 실패'
            Write-Host "[실패] 디지털 서명이 정상이 아니라 실행하지 않습니다. 파일: $chipFile" -ForegroundColor Red
        } else {
            Write-Host '  설치 창이 뜹니다. 함께 설치되는 다른 프로그램(백신 등)이 보이면 체크 해제하세요.' -ForegroundColor Yellow
            $p = Start-Process -FilePath $chipFile -Wait -PassThru
            if ($p.ExitCode -eq 0) { $ok += "3DP Chip ($(Split-Path $chipUrl -Leaf))" } else { $fail += "3DP Chip 설치 (코드 $($p.ExitCode))" }
        }
    }
}

# =====================================================================
# 결과
# =====================================================================
Write-Host "`n===== 결과 =====" -ForegroundColor Cyan
Write-Host "설치 완료 ($($ok.Count)): $($ok -join ', ')"   -ForegroundColor Green
Write-Host "건너뜀 ($($skip.Count)): $($skip -join ', ')"  -ForegroundColor Yellow
Write-Host "실패 ($($fail.Count)): $($fail -join ', ')"    -ForegroundColor Red
Write-Host "기록: $dir\last-run-setup.txt"
$rbNow = $false
if ($reboot) {
    Write-Host '그래픽 드라이버 적용을 위해 재부팅이 필요합니다.' -ForegroundColor Yellow
    $rbNow = "$(Read-Host '  지금 재부팅할까요? (Y=지금 / N=나중에)')" -match '^[yY]'
    if (-not $rbNow) { Write-Host '  나중에 직접 재부팅하세요. 재부팅 후 2_Win11_Performance.bat을 실행하세요.' -ForegroundColor Yellow }
}
Stop-Transcript | Out-Null
if ($rbNow) {
    shutdown.exe /r /t 15 /c '그래픽 드라이버 적용을 위해 15초 후 재부팅합니다.'
    Write-Host '15초 후 재부팅합니다. 열려 있는 작업을 저장하세요. (취소: 명령 프롬프트에서 shutdown /a)' -ForegroundColor Yellow
}
if ($fail.Count -gt 0) { exit 1 } else { exit 0 }
