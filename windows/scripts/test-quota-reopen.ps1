param([Parameter(Mandatory=$true)][string]$Exe)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Path (Join-Path $PSScriptRoot 'QuotaTrayDesktop.cs') -ReferencedAssemblies Accessibility.dll

[void][DesktopMouse]::SetProcessDPIAware()
$desktop = [System.Windows.Automation.AutomationElement]::RootElement
$children = [System.Windows.Automation.TreeScope]::Children
$descendants = [System.Windows.Automation.TreeScope]::Descendants
$any = [System.Windows.Automation.Condition]::TrueCondition

function Until([int]$Seconds, [string]$Operation, [scriptblock]$Poll) {
    $end = [DateTimeOffset]::UtcNow.AddSeconds($Seconds)
    do {
        $result = & $Poll
        if ($result) { return $result }
        Start-Sleep -Milliseconds 100
    } while ([DateTimeOffset]::UtcNow -lt $end)
    throw "Timed out: $Operation"
}
function Top([string]$ClassName) {
    $handle = [DesktopMouse]::FindWindow($ClassName, $null)
    if ($handle -ne [IntPtr]::Zero) { [System.Windows.Automation.AutomationElement]::FromHandle($handle) }
}
function Click($Element) {
    if ($Element -is [System.Windows.Automation.AutomationElement]) {
        $box = $Element.Current.BoundingRectangle
        if ($box.IsEmpty -or $box.Width -le 0 -or $box.Height -le 0 -or $Element.Current.IsOffscreen) {
            throw "Windows reports an off-screen target: $($Element.Current.Name)"
        }
    } else { $box = $Element }
    $x = [int]($box.X + $box.Width / 2)
    $y = [int]($box.Y + $box.Height / 2)
    if (-not [DesktopMouse]::SetCursorPos($x, $y)) { throw 'Unable to place Windows pointer' }
    Start-Sleep -Milliseconds 75
    [DesktopMouse]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
    [DesktopMouse]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
}
function Legacy([string]$ClassName) {
    [LegacyTray]::Controls([DesktopMouse]::FindWindow($ClassName, $null))
}
function TrayElement([string]$ClassName, [string]$Pattern) {
    $handle = [DesktopMouse]::FindWindow($ClassName, $null)
    if ($handle -eq [IntPtr]::Zero -or -not [LegacyTray]::IsWindowVisible($handle)) { return }
    $Parent = [System.Windows.Automation.AutomationElement]::FromHandle($handle)
    foreach ($item in $Parent.FindAll($descendants, $any)) {
        if ($item.Current.Name -match $Pattern -and -not $item.Current.IsOffscreen -and -not $item.Current.BoundingRectangle.IsEmpty) {
            return $item
        }
    }
    Legacy $ClassName | Where-Object Name -Match $Pattern | Select-Object -First 1
}
function Popup {
    $condition = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::NameProperty, 'Antigravity 配额')
    $desktop.FindFirst($children, $condition)
}
function LabelNames($Window) {
    foreach ($item in $Window.FindAll($descendants, $any)) {
        if ($item.Current.ControlType -eq [System.Windows.Automation.ControlType]::Text -and $item.Current.Name) {
            $item.Current.Name
        }
    }
}

$app = (Resolve-Path -LiteralPath $Exe).Path
$version = [Diagnostics.FileVersionInfo]::GetVersionInfo($app).ProductVersion.Split('+')[0]
$iconPattern = 'AGY.+TokenPulse|TokenPulse.+' + [regex]::Escape($version)
$profile = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'TokenPulse'
if (Test-Path -LiteralPath $profile) {
    throw 'The tray test needs a Windows desktop account with no existing TokenPulse data.'
}
$quotaPath = Join-Path $profile 'antigravity-quota.json'
$fixedMtime = [DateTime]::new(2025, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
function Save-Snapshot($Five, $Week, [int]$FiveBalance, [int]$WeekBalance, [long]$ObservedAt) {
    $snapshot = @{
        version = 1; observedAt = $ObservedAt; account = 'abcd1234'
        rows = @(
            @{ bucket = 'gemini-5h'; remainingPercent = $FiveBalance; resetAt = $Five.ToUnixTimeSeconds() },
            @{ bucket = 'gemini-weekly'; remainingPercent = $WeekBalance; resetAt = $Week.ToUnixTimeSeconds() }
        )
    } | ConvertTo-Json -Depth 4 -Compress
    $temporary = $quotaPath + '.tmp'
    [IO.File]::WriteAllText($temporary, $snapshot, [Text.UTF8Encoding]::new($false))
    [IO.File]::SetLastWriteTimeUtc($temporary, $fixedMtime)
    try {
        if ([IO.File]::Exists($quotaPath)) {
            [IO.File]::Replace($temporary, $quotaPath, ($temporary + '.backup'))
        } else {
            [IO.File]::Move($temporary, $quotaPath)
        }
    } finally {
        [IO.File]::Delete($temporary)
        [IO.File]::Delete($temporary + '.backup')
    }
}
function Find-ActualTrayIcon($Process, [string]$Pattern) {
    $icon = $null
    for ($attempt = 0; $attempt -lt 16 -and -not $icon; $attempt++) {
        $Process.Refresh()
        if ($Process.HasExited) { throw "TokenPulse exited before registering a tray icon: $($Process.ExitCode)" }
        $icon = TrayElement 'Shell_TrayWnd' $Pattern
        if (-not $icon) { $icon = TrayElement 'NotifyIconOverflowWindow' $Pattern }
        if (-not $icon) {
            $overflowHandle = [DesktopMouse]::FindWindow('NotifyIconOverflowWindow', $null)
            if (-not [LegacyTray]::IsWindowVisible($overflowHandle)) {
                $arrow = TrayElement 'Shell_TrayWnd' 'Show hidden icons|Hidden icons|Notification chevron|显示隐藏的图标'
                if ($arrow) { Click $arrow }
            }
        }
        if (-not $icon) { Start-Sleep -Milliseconds 550 }
    }
    if (-not $icon) { throw 'Explorer did not expose the TokenPulse tray icon' }
    $icon
}

function Has-QuotaRow([string[]]$Labels, [string]$Name, [string]$Balance, [string]$Reset) {
    $index = [Array]::IndexOf($Labels, $Name)
    return ($index -ge 0 -and ($index + 2) -lt $Labels.Count -and
        $Labels[$index+1] -eq $Balance -and $Labels[$index+2] -eq $Reset)
}

if (-not (Top 'Shell_TrayWnd')) { Start-Process "$env:windir\explorer.exe" }
$null = Until 20 'the Explorer tray' { Top 'Shell_TrayWnd' }

$previousLocalAppData = $env:LOCALAPPDATA
$running = $null
$focusApp = $null
New-Item -ItemType Directory $profile | Out-Null
try {
    $env:LOCALAPPDATA = Split-Path -Parent $profile
    $logRoot = New-Item -ItemType Directory (Join-Path $profile 'EmptyLogs')
    @{
        EnableClaude = $false; EnableCodex = $false; EnableCustom = $false
        EnableAntigravity = $true; EnableOllama = $false; AntigravityDirectory = $logRoot.FullName
    } | ConvertTo-Json | Set-Content -Encoding UTF8 (Join-Path $profile 'settings.json')
    'true' | Set-Content -Encoding ascii (Join-Path $profile 'antigravity-capsule.json')

    $now = [DateTimeOffset]::UtcNow
    $oldFive = $now.AddMinutes(-3)
    $oldWeek = $now.AddMinutes(-2)
    Save-Snapshot $oldFive $oldWeek 37 82 ($now.ToUnixTimeSeconds())
    $running = Start-Process $app -ArgumentList '--background' -PassThru
    $focusApp = Start-Process (Join-Path $env:windir 'System32\notepad.exe') -PassThru
    $focusHandle = Until 12 'an independent Notepad window' {
        $focusApp.Refresh()
        if ($focusApp.HasExited) { throw 'Notepad exited before showing its window' }
        if ($focusApp.MainWindowHandle -ne [IntPtr]::Zero) { $focusApp.MainWindowHandle }
    }
    if (-not [DesktopMouse]::SetWindowPos($focusHandle, [IntPtr]::Zero, 55, 60, 480, 265, 0x0014)) {
        throw 'Could not position Notepad'
    }
    $focusElement = [System.Windows.Automation.AutomationElement]::FromHandle($focusHandle)
    Click (Find-ActualTrayIcon $running $iconPattern)

    function Read-Panel {
        $running.Refresh()
        if ($running.HasExited) { throw 'TokenPulse exited during the test' }
        $panel = Popup
        if ($null -eq $panel -or $panel.Current.IsOffscreen) { return }
        if ($panel.Current.ProcessId -ne $running.Id) { throw 'A different process owns the quota panel' }
        $panel
    }

    function Wait-QuotaPanel([string]$Description, [string]$FiveBalance, [DateTimeOffset]$FiveReset,
                             [string]$WeekBalance, [DateTimeOffset]$WeekReset, [int]$TimeoutSeconds = 4) {
        $observed = @{ Labels = @() }
        try {
            $panel = Until $TimeoutSeconds $Description {
                $visible = Read-Panel
                if ($null -eq $visible) { return }
                $names = @(LabelNames $visible)
                $observed.Labels = $names
                if ((Has-QuotaRow $names 'gemini · 5 小时' $FiveBalance "重置 $($FiveReset.LocalDateTime.ToString('g'))") -and
                    (Has-QuotaRow $names 'gemini · 周' $WeekBalance "重置 $($WeekReset.LocalDateTime.ToString('g'))")) {
                    $visible
                }
            }
        } catch {
            throw "$_. Visible labels: $($observed.Labels -join ' / ')"
        }
        Write-Host ($observed.Labels -join ' / ')
        $panel
    }

    function Test-DetailsHidden([IntPtr]$Handle) {
        [DesktopMouse]::GetForegroundWindow() -eq $focusHandle -and
            -not [DesktopMouse]::IsWindow($Handle) -and $null -eq (Read-Panel)
    }

    function Hide-Details($Panel) {
        $handle = [IntPtr]$Panel.Current.NativeWindowHandle
        Click $focusElement
        $null = Until 8 'Notepad in the foreground and quota details closed' {
            if (Test-DetailsHidden $handle) { $true }
        }
        $handle
    }

    $original = Wait-QuotaPanel 'both old quotas pending' '待更新' $oldFive '待更新' $oldWeek -TimeoutSeconds 9
    $oldHandle = Hide-Details $original
    $oldId = [DesktopMouse]::FileIdentifier($quotaPath)
    $oldFile = Get-Item -LiteralPath $quotaPath
    $oldLength = $oldFile.Length
    $oldMtime = $oldFile.LastWriteTimeUtc.Ticks
    $now = [DateTimeOffset]::UtcNow
    $newFive = $now.AddSeconds(15)
    $newWeek = $now.AddDays(7)
    Save-Snapshot $newFive $newWeek 92 72 ($now.ToUnixTimeSeconds())
    $newFile = Get-Item -LiteralPath $quotaPath
    if ($oldId -eq [DesktopMouse]::FileIdentifier($quotaPath) -or
        $oldLength -ne $newFile.Length -or $oldMtime -ne $newFile.LastWriteTimeUtc.Ticks) {
        throw 'Replacement must preserve size and mtime and have a different file ID'
    }
    Start-Sleep -Milliseconds 3150
    if (-not (Test-DetailsHidden $oldHandle)) {
        throw 'TokenPulse details did not stay closed during replacement'
    }
    Write-Host 'Notepad held focus while the same-size, same-mtime snapshot was replaced.'
    Click (Find-ActualTrayIcon $running $iconPattern)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $reopened = Wait-QuotaPanel 'both new quotas after reopening' '剩余 92%' $newFive '剩余 72%' $newWeek
    Write-Host "Recovered after $($clock.ElapsedMilliseconds) ms in the same TokenPulse process."

    $reopenedHandle = Hide-Details $reopened
    if ([DateTimeOffset]::UtcNow -ge $newFive) { throw 'The 5-hour quota expired before the details closed' }
    $newId = [DesktopMouse]::FileIdentifier($quotaPath)
    $hash = (Get-FileHash -LiteralPath $quotaPath).Hash
    $null = Until 16 'the 5-hour reset while details are closed' {
        if (-not (Test-DetailsHidden $reopenedHandle)) { throw 'Details reopened before the 5-hour reset' }
        if ([DateTimeOffset]::UtcNow -ge $newFive) { $true }
    }
    if ($newId -ne [DesktopMouse]::FileIdentifier($quotaPath) -or
        $oldMtime -ne (Get-Item -LiteralPath $quotaPath).LastWriteTimeUtc.Ticks -or
        $hash -ne (Get-FileHash -LiteralPath $quotaPath).Hash) {
        throw 'The snapshot changed while waiting for the 5-hour reset'
    }
    Click (Find-ActualTrayIcon $running $iconPattern)
    $null = Wait-QuotaPanel 'only the 5-hour quota pending' '待更新' $newFive '剩余 72%' $newWeek
    Write-Host 'Only the 5-hour quota expired while hidden. The weekly balance and both reset times stayed correct.'
} finally {
    foreach ($process in @($running, $focusApp)) {
        if ($null -ne $process -and -not $process.HasExited) {
            Stop-Process -Id $process.Id -Force
            $null = $process.WaitForExit(5000)
        }
    }
    $env:LOCALAPPDATA = $previousLocalAppData
    Remove-Item -LiteralPath $profile -Recurse -Force
}
