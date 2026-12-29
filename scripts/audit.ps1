$reportPath = if (Test-Path "C:\Windows\Setup\Scripts") {
    "C:\Windows\Setup\Scripts\AuditReport.txt"
} else {
    "$env:USERPROFILE\Desktop\AuditReport.txt"
}

$results = [System.Collections.Generic.List[string]]::new()
$passCount = 0
$failCount = 0

function Add-Check {
    param([string]$Category, [string]$Name, [bool]$Passed, [string]$Actual)
    $status = if ($Passed) { "[PASS]"; $script:passCount++ } else { "[FAIL]"; $script:failCount++ }
    $line = "{0,-6} [{1}] {2} -> {3}" -f $status, $Category, $Name, $Actual
    $script:results.Add($line)
    Write-Host $line -ForegroundColor $(if ($Passed) { "Green" } else { "Red" })
}

# 1. Runtime Health & No Respawn Loops
Start-Sleep -Seconds 5
$cpu = (Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average
$werRunning = [bool](Get-Process WerFault* -ErrorAction SilentlyContinue)
$systrayCount = @(Get-Process systray -ErrorAction SilentlyContinue).Count
$msmpeng = [bool](Get-Process MsMpEng -ErrorAction SilentlyContinue)
$wsearch = (Get-Service WSearch -ErrorAction SilentlyContinue).Status

Add-Check "HEALTH" "Idle CPU Usage (< 40%)" ($cpu -lt 40) "$cpu%"
Add-Check "HEALTH" "No WerFault Loop" (-not $werRunning) "Running=$werRunning"
Add-Check "HEALTH" "No systray Stub Loop (< 3)" ($systrayCount -lt 3) "Count=$systrayCount"
Add-Check "HEALTH" "Defender AV Engine Preserved" $msmpeng "Running=$msmpeng"
Add-Check "HEALTH" "Windows Search Preserved" ($wsearch -in @('Running', 'Stopped')) "Status=$wsearch"

# 2. Deleted Services
foreach ($svc in @('DiagTrack', 'Sense', 'WerSvc', 'CDPSvc', 'dmwappushservice', 'lfsvc', 'MapsBroker', 'RetailDemo')) {
    $exists = [bool](Get-Service $svc -ErrorAction SilentlyContinue)
    Add-Check "SERVICE" "$svc Deleted" (-not $exists) "Exists=$exists"
}

# 3. Disabled Per-User Services
foreach ($usvc in @('AarSvc', 'BcastDVRUserService', 'CDPUserSvc', 'MessagingService', 'OneSyncSvc', 'UnistoreSvc', 'UserDataSvc')) {
    $reg = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$usvc" -ErrorAction SilentlyContinue
    $ok = (-not $reg) -or ($reg.Start -eq 4)
    Add-Check "USERSVC" "$usvc Disabled/Removed" $ok "Start=$($reg.Start)"
}

# 4. CBS Packages & Optional Features
$remCbs = @(Get-WindowsPackage -Online | Where-Object {
    $_.PackageName -match 'Copilot|Holographic|AssignedAccess|MultiPoint|XboxLive|WindowsMail|Internet-Browser|UnifiedWriteFilter' -and $_.PackageState -eq 'Installed'
})
Add-Check "CBS" "Target CBS Packages Removed" ($remCbs.Count -eq 0) "Remaining=$($remCbs.Count)"

$wmpState = (Get-WindowsOptionalFeature -Online -FeatureName WindowsMediaPlayer -ErrorAction SilentlyContinue).State
$netFx3State = (Get-WindowsOptionalFeature -Online -FeatureName NetFx3 -ErrorAction SilentlyContinue).State
Add-Check "FEATURE" "WindowsMediaPlayer Disabled" ($wmpState -eq 'Disabled' -or $wmpState -eq 'DisabledWithPayloadRemoved') "State=$wmpState"
Add-Check "FEATURE" "NetFx3 Enabled (unattend-01)" ($netFx3State -eq 'Enabled') "State=$netFx3State"

# 5. Registry Policies, IFEO & Network Probes
$telemetry = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' -ErrorAction SilentlyContinue).AllowTelemetry
$copilot = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' -ErrorAction SilentlyContinue).AllowWindowsCopilot
$smartScreen = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer' -ErrorAction SilentlyContinue).SmartScreenEnabled
$edgeCopilot = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' -ErrorAction SilentlyContinue).HubsSidebarEnabled
$dot3 = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -ErrorAction SilentlyContinue).NtfsDisable8dot3NameCreation
$ncsi = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\NlaSvc\Parameters\Internet' -ErrorAction SilentlyContinue).ActiveWebProbeHost
$ntp = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters' -ErrorAction SilentlyContinue).NtpServer

Add-Check "POLICY" "AllowTelemetry = 0" ($telemetry -eq 0) "Value=$telemetry"
Add-Check "POLICY" "AllowWindowsCopilot = 0" ($copilot -eq 0) "Value=$copilot"
Add-Check "POLICY" "SmartScreenEnabled = Off" ($smartScreen -eq 'Off') "Value=$smartScreen"
Add-Check "POLICY" "Edge HubsSidebarEnabled = 0" ($edgeCopilot -eq 0) "Value=$edgeCopilot"
Add-Check "FS" "8.3 Short Names Disabled" ($dot3 -eq 1) "Value=$dot3"
Add-Check "NET" "NCSI Debian Probe Active" ($ncsi -eq 'network-test.debian.org') "Host=$ncsi"
Add-Check "NET" "NTP Server = pool.ntp.org" ($ntp -like 'pool.ntp.org*') "Server=$ntp"

# 6. IFEO Redirects (Verify systray.exe stub & NO WerFault/DefenderSessionHelper block)
foreach ($bin in @('CompatTelRunner.exe', 'DeviceCensus.exe', 'AggregatorHost.exe', 'DefenderAiPlatformHost.exe', 'DefenderAgentScan.exe', 'MdOdrMcpFilter.exe')) {
    $dbg = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$bin" -ErrorAction SilentlyContinue).Debugger
    Add-Check "IFEO" "$bin Redirected" ($dbg -like '*systray.exe*') "Debugger=$dbg"
}
$werIfeo = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\WerFault.exe" -ErrorAction SilentlyContinue).Debugger
Add-Check "IFEO" "WerFault.exe NOT Blocked" (-not $werIfeo) "Debugger=$werIfeo"

# 7. Scheduled Tasks & Edge Folder
$compatTask = [bool](Get-ScheduledTask -TaskName 'Microsoft Compatibility Appraiser' -ErrorAction SilentlyContinue)
$pauseTask = (Get-ScheduledTask -TaskName 'PauseWindowsUpdate' -ErrorAction SilentlyContinue).State
$edgeExists = Test-Path 'C:\Program Files (x86)\Microsoft\Edge'

Add-Check "TASK" "Telemetry Appraiser Deleted" (-not $compatTask) "Exists=$compatTask"
Add-Check "TASK" "PauseWindowsUpdate Ready" ($pauseTask -eq 'Ready') "State=$pauseTask"
Add-Check "CLEANUP" "Pre-installed Edge Purged" (-not $edgeExists) "Exists=$edgeExists"

$header = @(
    "============================================================",
    "  WINDOWS 10 IOT LTSC 2021 POST-INSTALL AUDIT REPORT",
    "  Passed: $passCount | Failed: $failCount | Total: $($passCount + $failCount)",
    "============================================================"
)

($header + $results) | Set-Content -Path $reportPath -Encoding UTF8
Write-Host "`nReport saved to $reportPath" -ForegroundColor Cyan
