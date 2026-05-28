#requires -RunAsAdministrator
<#
Remove-EasyConnect.ps1

Purpose:
  Fully cleanup Sangfor / EasyConnect / aTrust / SSL VPN leftovers.

Changes in v10:
  - No automatic reboot.
  - Schedules locked files for deletion BEFORE trying immediate deletion.
  - Uses multiple process-kill passes to handle ECAgent.exe being respawned.
  - Final check now lists residual files under Sangfor folders.
  - Uses extended Win32 paths for delete-on-reboot to reduce Win32Error=3 on very long paths.
  - Suppresses per-file delete-on-reboot warning spam by default and prints a summary instead.
  - Removes EasyConnect/Sangfor shortcuts from Desktop, Start Menu and taskbar pinned shortcuts.
  - Disables/deletes services before killing processes to reduce respawn.
  - The post-reboot final-pass task overwrites the old task and deletes itself after it runs.
  - The staged script under C:\ProgramData\EasyConnectCleanup is removed after final pass.

Preview:
  .\Remove-EasyConnect.ps1

Recommended cleanup:
  .\Remove-EasyConnect.ps1 -Apply -DeepDriverClean -ScheduleDeleteOnReboot -PostRebootFinalPass

Then reboot manually:
  shutdown /r /t 0

Optional:
  Add -ResetNetwork only if you also want to reset Winsock/IP/DNS.
#>

[CmdletBinding()]
param(
    [switch]$Apply,
    [switch]$DeepDriverClean,
    [switch]$ResetNetwork,
    [switch]$ScheduleDeleteOnReboot,
    [switch]$PostRebootFinalPass,
    [switch]$FinalPass,
    [switch]$VerboseDeleteSchedule
)

$ErrorActionPreference = "Continue"

$script:DeleteOnRebootSuccessCount = 0
$script:DeleteOnRebootFailureCount = 0
$script:DeleteOnRebootFailures = New-Object System.Collections.Generic.List[string]

$TaskName = "EasyConnectCleanupFinalPass"
$StageDir = Join-Path $env:ProgramData "EasyConnectCleanup"
$StageScript = Join-Path $StageDir "Remove-EasyConnect.ps1"

$Pattern = "Sangfor|EasyConnect|aTrust|SangforVnic|SangforNsp|SangforTcpDrv|SangforDnsDrv|PWEx|ECService|ECAgent|ECClient|ECUpdate|SangforCSClient|SangforUD|SangforPromote|TcpDriver|DnsDriver"

$KnownProcessNames = @(
    "ECAgent.exe",
    "ECClient.exe",
    "ECUpdate.exe",
    "EasyConnect.exe",
    "EasyConnectLogin.exe",
    "SangforCSClient.exe",
    "SangforUD.exe",
    "SangforUDProtectEx.exe",
    "SangforPWEx.exe",
    "SangforPW.exe",
    "SangforUDProtect.exe",
    "SangforPromote.exe",
    "SangforPromoteService.exe"
)

function Test-RelatedText {
    param([AllowNull()][string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $false
    }

    return ($Text -match $Pattern)
}

function Test-KnownProcessName {
    param([AllowNull()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) {
        return $false
    }

    foreach ($known in $KnownProcessNames) {
        if ($Name -ieq $known) {
            return $true
        }
    }

    return $false
}

function Test-ProcessShouldBeIgnored {
    param($ProcessObject)

    if ($null -eq $ProcessObject) {
        return $true
    }

    if ($ProcessObject.ProcessId -eq $PID) {
        return $true
    }

    if ($ProcessObject.Name -ieq "pcaui.exe" -and $ProcessObject.ExecutablePath -like "$env:WINDIR\System32\pcaui.exe") {
        return $true
    }

    return $false
}

function Invoke-Do {
    param(
        [string]$Message,
        [scriptblock]$Action
    )

    if ($Apply) {
        Write-Host "[DO] $Message" -ForegroundColor Yellow
        try {
            & $Action
        } catch {
            Write-Warning "Failed: $Message"
            Write-Warning $_.Exception.Message
        }
    } else {
        Write-Host "[PREVIEW] $Message" -ForegroundColor Cyan
    }
}

function Enable-MoveFileEx {
    if ("Win32.NativeMethods" -as [type]) {
        return
    }

    Add-Type @"
using System;
using System.Runtime.InteropServices;

namespace Win32 {
    public static class NativeMethods {
        [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
        public static extern bool MoveFileEx(string lpExistingFileName, string lpNewFileName, int dwFlags);
    }
}
"@
}

function Convert-ToExtendedPath {
    param([string]$Path)

    $fullPath = [System.IO.Path]::GetFullPath($Path)

    if ($fullPath.StartsWith("\\?\")) {
        return $fullPath
    }

    if ($fullPath.StartsWith("\\")) {
        return "\\?\UNC\" + $fullPath.Substring(2)
    }

    return "\\?\" + $fullPath
}

function Register-DeleteOnReboot {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    if (-not $Apply) {
        if ($VerboseDeleteSchedule) {
            Write-Host "[PREVIEW] Schedule delete on reboot: $Path" -ForegroundColor Cyan
        }
        return
    }

    try {
        Enable-MoveFileEx
        $fullPath = [System.IO.Path]::GetFullPath($Path)
        $nativePath = Convert-ToExtendedPath -Path $fullPath
        $MOVEFILE_DELAY_UNTIL_REBOOT = 0x4
        $ok = [Win32.NativeMethods]::MoveFileEx($nativePath, $null, $MOVEFILE_DELAY_UNTIL_REBOOT)

        if ($ok) {
            $script:DeleteOnRebootSuccessCount++
            if ($VerboseDeleteSchedule) {
                Write-Host "[DO] Scheduled delete on reboot: $fullPath" -ForegroundColor Yellow
            }
        } else {
            $script:DeleteOnRebootFailureCount++
            $err = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
            $script:DeleteOnRebootFailures.Add("$fullPath, Win32Error=$err") | Out-Null

            if ($VerboseDeleteSchedule) {
                Write-Warning "Failed to schedule delete on reboot: $fullPath, Win32Error=$err"
            }
        }
    } catch {
        $script:DeleteOnRebootFailureCount++
        $script:DeleteOnRebootFailures.Add("$Path, Exception=$($_.Exception.Message)") | Out-Null

        if ($VerboseDeleteSchedule) {
            Write-Warning "Failed to schedule delete on reboot: $Path"
            Write-Warning $_.Exception.Message
        }
    }
}

function Register-TreeDeleteOnReboot {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) {
        return
    }

    if (-not $item.PSIsContainer) {
        Register-DeleteOnReboot -Path $Path
        return
    }

    $files = Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
             Sort-Object { $_.FullName.Length } -Descending

    foreach ($f in $files) {
        Register-DeleteOnReboot -Path $f.FullName
    }

    $dirs = Get-ChildItem -LiteralPath $Path -Recurse -Force -Directory -ErrorAction SilentlyContinue |
            Sort-Object { $_.FullName.Length } -Descending

    foreach ($d in $dirs) {
        Register-DeleteOnReboot -Path $d.FullName
    }

    Register-DeleteOnReboot -Path $Path
}

function Grant-AdminPermission {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) {
        return
    }

    try {
        if ($item.PSIsContainer) {
            takeown.exe /F "$Path" /A /R /D Y | Out-Null
        } else {
            takeown.exe /F "$Path" /A | Out-Null
        }
    } catch {}

    try {
        if ($item.PSIsContainer) {
            icacls.exe "$Path" /grant "*S-1-5-32-544:(OI)(CI)F" /T /C | Out-Null
        } else {
            icacls.exe "$Path" /grant "*S-1-5-32-544:F" /C | Out-Null
        }
    } catch {}
}

function Clear-FileAttributes {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) {
        return
    }

    try {
        if ($item.PSIsContainer) {
            attrib.exe -R -S -H "$Path" /S /D | Out-Null
        } else {
            attrib.exe -R -S -H "$Path" | Out-Null
        }
    } catch {}
}

function Stop-RelatedProcesses {
    param(
        [string]$Stage = "process pass",
        [int]$Rounds = 3
    )

    for ($i = 1; $i -le $Rounds; $i++) {
        Write-Host "---- Process cleanup: $Stage, round $i/$Rounds ----" -ForegroundColor Green

        $processes = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object {
            if (Test-ProcessShouldBeIgnored $_) {
                return $false
            }

            $isRelated = (Test-KnownProcessName $_.Name) -or
                         (Test-RelatedText $_.Name) -or
                         (Test-RelatedText $_.ExecutablePath) -or
                         (Test-RelatedText $_.CommandLine)

            return $isRelated
        }

        foreach ($p in $processes) {
            $pidValue = $p.ProcessId
            $nameValue = $p.Name
            $pathValue = $p.ExecutablePath

            Invoke-Do "Stop process: $nameValue PID=$pidValue Path=$pathValue" {
                Stop-Process -Id $pidValue -Force -ErrorAction SilentlyContinue
                taskkill.exe /F /PID $pidValue 2>$null | Out-Null
            }
        }

        foreach ($procName in $KnownProcessNames) {
            $baseName = [System.IO.Path]::GetFileNameWithoutExtension($procName)
            $found = Get-Process -Name $baseName -ErrorAction SilentlyContinue

            if ($found) {
                Invoke-Do "Force kill known process image: $procName" {
                    taskkill.exe /F /IM "$procName" 2>$null | Out-Null
                }
            }
        }

        Start-Sleep -Milliseconds 800
    }
}

function Remove-RelatedServices {
    param([switch]$Drivers)

    if ($Drivers) {
        $items = Get-CimInstance Win32_SystemDriver -ErrorAction SilentlyContinue |
        Where-Object {
            (Test-RelatedText $_.Name) -or
            (Test-RelatedText $_.DisplayName) -or
            (Test-RelatedText $_.PathName)
        }

        foreach ($drv in $items) {
            $name = $drv.Name
            $display = $drv.DisplayName
            $path = $drv.PathName

            Invoke-Do "Stop, disable and delete driver service: $name / $display / $path" {
                sc.exe config "$name" start= disabled | Out-Null
                Start-Sleep -Milliseconds 300
                sc.exe stop "$name" | Out-Null
                Start-Sleep -Milliseconds 800
                sc.exe delete "$name" | Out-Null
            }
        }
    } else {
        $items = Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
        Where-Object {
            (Test-RelatedText $_.Name) -or
            (Test-RelatedText $_.DisplayName) -or
            (Test-RelatedText $_.PathName)
        }

        foreach ($svc in $items) {
            $name = $svc.Name
            $display = $svc.DisplayName
            $path = $svc.PathName

            Invoke-Do "Stop, disable and delete service: $name / $display / $path" {
                sc.exe config "$name" start= disabled | Out-Null
                Start-Sleep -Milliseconds 300
                sc.exe stop "$name" | Out-Null
                Start-Sleep -Milliseconds 800
                sc.exe delete "$name" | Out-Null
            }
        }
    }
}

function Remove-PathForce {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    Invoke-Do "Remove path: $Path" {
        Grant-AdminPermission -Path $Path
        Clear-FileAttributes -Path $Path

        if ($ScheduleDeleteOnReboot) {
            Register-TreeDeleteOnReboot -Path $Path
        }

        $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        if ($null -eq $item) {
            return
        }

        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
        } catch {}

        if (Test-Path -LiteralPath $Path) {
            try {
                if ($item.PSIsContainer) {
                    cmd.exe /c rmdir /s /q "$Path" 2>$null
                } else {
                    cmd.exe /c del /f /q "$Path" 2>$null
                }
            } catch {}
        }

        if (Test-Path -LiteralPath $Path) {
            if (-not $ScheduleDeleteOnReboot) {
                Write-Warning "Still exists, maybe locked by service/driver: $Path"
                Write-Warning "Use -ScheduleDeleteOnReboot, then reboot. If it still fails, run in Windows Safe Mode."
            } else {
                Write-Warning "Still exists now, but it has been scheduled for deletion on reboot: $Path"
            }
        }
    }
}


function Get-ShortcutSearchRoots {
    $roots = New-Object System.Collections.Generic.List[string]

    $candidateRoots = @(
        (Join-Path $env:USERPROFILE "Desktop"),
        (Join-Path $env:PUBLIC "Desktop"),
        (Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs"),
        (Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs"),
        (Join-Path $env:APPDATA "Microsoft\Internet Explorer\Quick Launch"),
        (Join-Path $env:APPDATA "Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar"),
        (Join-Path $env:APPDATA "Microsoft\Internet Explorer\Quick Launch\User Pinned\StartMenu")
    )

    foreach ($root in $candidateRoots) {
        if (-not [string]::IsNullOrWhiteSpace($root) -and (Test-Path -LiteralPath $root)) {
            $roots.Add($root)
        }
    }

    return ($roots | Select-Object -Unique)
}

function Test-ShortcutRelated {
    param([string]$ShortcutPath)

    if ([string]::IsNullOrWhiteSpace($ShortcutPath)) {
        return $false
    }

    $name = [System.IO.Path]::GetFileNameWithoutExtension($ShortcutPath)

    if (Test-RelatedText $name) {
        return $true
    }

    try {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($ShortcutPath)

        if ((Test-RelatedText $shortcut.TargetPath) -or
            (Test-RelatedText $shortcut.Arguments) -or
            (Test-RelatedText $shortcut.WorkingDirectory) -or
            ($shortcut.TargetPath -like "*\Sangfor\*") -or
            ($shortcut.TargetPath -like "*\EasyConnect*") -or
            ($shortcut.WorkingDirectory -like "*\Sangfor\*") -or
            ($shortcut.WorkingDirectory -like "*\EasyConnect*")) {
            return $true
        }
    } catch {}

    return $false
}

function Remove-RelatedShortcuts {
    Write-Host ""
    Write-Host "---- Shortcuts ----" -ForegroundColor Green

    $roots = Get-ShortcutSearchRoots

    foreach ($root in $roots) {
        $items = Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Extension -ieq ".lnk" -and (Test-ShortcutRelated $_.FullName)
        }

        foreach ($item in $items) {
            Remove-PathForce -Path $item.FullName
        }

        # Remove empty folders left under Start Menu after shortcut cleanup.
        if ($root -match "Start Menu\\Programs") {
            Get-ChildItem -LiteralPath $root -Recurse -Force -Directory -ErrorAction SilentlyContinue |
            Sort-Object { $_.FullName.Length } -Descending |
            Where-Object {
                (Test-RelatedText $_.Name) -or ($_.FullName -like "*\Sangfor*") -or ($_.FullName -like "*\EasyConnect*")
            } |
            ForEach-Object {
                try {
                    $hasChild = Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($null -eq $hasChild) {
                        Remove-PathForce -Path $_.FullName
                    }
                } catch {}
            }
        }
    }
}


function Register-PostRebootFinalPassTask {
    if (-not $Apply -or -not $PostRebootFinalPass -or $FinalPass) {
        return
    }

    if ([string]::IsNullOrWhiteSpace($PSCommandPath) -or -not (Test-Path -LiteralPath $PSCommandPath)) {
        Write-Warning "Cannot register final-pass task because PSCommandPath is unavailable."
        return
    }

    Invoke-Do "Register post-reboot final-pass scheduled task: $TaskName" {
        New-Item -ItemType Directory -Force -Path $StageDir | Out-Null
        Copy-Item -LiteralPath $PSCommandPath -Destination $StageScript -Force

        $args = "-NoProfile -ExecutionPolicy Bypass -File `"$StageScript`" -Apply -DeepDriverClean -ScheduleDeleteOnReboot -FinalPass"
        $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $args
        $trigger = New-ScheduledTaskTrigger -AtStartup
        $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -RunLevel Highest

        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null
    }
}

function Unregister-PostRebootFinalPassTask {
    if (-not $FinalPass) {
        return
    }

    try {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
        Write-Host "[DO] Unregistered final-pass scheduled task: $TaskName" -ForegroundColor Yellow
    } catch {}
}

function Remove-StageFilesAfterExit {
    if (-not $FinalPass) {
        return
    }

    try {
        $cmd = "timeout /t 8 /nobreak >nul & del /f /q `"$StageScript`" >nul 2>nul & rmdir /s /q `"$StageDir`" >nul 2>nul"
        Start-Process -FilePath "cmd.exe" -ArgumentList "/c $cmd" -WindowStyle Hidden
        Write-Host "[DO] Scheduled staged script cleanup: $StageDir" -ForegroundColor Yellow
    } catch {}
}

if ($FinalPass) {
    Start-Sleep -Seconds 20
}

Write-Host ""
Write-Host "======== Remove Sangfor / EasyConnect leftovers one-shot v10 ========" -ForegroundColor Green

if ($Apply) {
    Write-Host "Mode: APPLY, changes will be made." -ForegroundColor Yellow
} else {
    Write-Host "Mode: PREVIEW, no changes will be made." -ForegroundColor Cyan
}

if ($FinalPass) {
    Write-Host "Mode: FINAL PASS after reboot." -ForegroundColor Yellow
}

Write-Host ""

Register-PostRebootFinalPassTask

# 1. Disable and delete normal services first to reduce process respawn.
Write-Host "---- 1. Services ----" -ForegroundColor Green
Remove-RelatedServices

# 2. Kill processes several times, because EasyConnect may respawn once or twice.
Stop-RelatedProcesses -Stage "after service deletion" -Rounds 4

# 3. Disable and delete driver services.
Write-Host ""
Write-Host "---- 3. System drivers ----" -ForegroundColor Green
Remove-RelatedServices -Drivers

# 4. Driver package cleanup.
Write-Host ""
Write-Host "---- 4. Driver package cleanup ----" -ForegroundColor Green

if ($DeepDriverClean) {
    Write-Host "DeepDriverClean enabled." -ForegroundColor Yellow

    try {
        $windowsDrivers = Get-WindowsDriver -Online -ErrorAction SilentlyContinue |
        Where-Object {
            (Test-RelatedText $_.ProviderName) -or
            (Test-RelatedText $_.OriginalFileName) -or
            (Test-RelatedText $_.Driver) -or
            (Test-RelatedText $_.ClassName)
        }

        foreach ($d in $windowsDrivers) {
            $driverName = $d.Driver
            $provider = $d.ProviderName
            $original = $d.OriginalFileName

            Invoke-Do "Remove driver package: $driverName / Provider=$provider / Original=$original" {
                pnputil.exe /delete-driver "$driverName" /uninstall /force
            }
        }
    } catch {
        Write-Warning "Get-WindowsDriver failed. You can manually run:"
        Write-Warning 'pnputil /enum-drivers | findstr /i "sangfor easyconnect atrust"'
    }

    if ($env:WINDIR) {
        $driverDir = Join-Path $env:WINDIR "System32\drivers"

        if (Test-Path $driverDir) {
            $driverFiles = Get-ChildItem $driverDir -ErrorAction SilentlyContinue |
            Where-Object {
                $_.Name -match "Sangfor|SangforVnic|SangforNsp|SangforTcpDrv|SangforDnsDrv"
            }

            foreach ($file in $driverFiles) {
                Remove-PathForce -Path $file.FullName
            }
        }
    }
} else {
    Write-Host "DeepDriverClean disabled. Driver packages will not be removed." -ForegroundColor Cyan
}

# 5. Kill processes again before removing folders.
Stop-RelatedProcesses -Stage "before folder deletion" -Rounds 4

# 6. Scheduled tasks
Write-Host ""
Write-Host "---- 6. Scheduled tasks ----" -ForegroundColor Green

$tasks = Get-ScheduledTask -ErrorAction SilentlyContinue |
Where-Object {
    $_.TaskName -ne $TaskName -and
    (
        (Test-RelatedText $_.TaskName) -or
        (Test-RelatedText $_.TaskPath) -or
        (Test-RelatedText ($_.Actions | Out-String))
    )
}

foreach ($task in $tasks) {
    $taskName = $task.TaskName
    $taskPath = $task.TaskPath

    Invoke-Do "Delete scheduled task: $taskPath$taskName" {
        Unregister-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Confirm:$false -ErrorAction SilentlyContinue
    }
}

# 7. Shortcuts
Remove-RelatedShortcuts

# 8. Startup registry items
Write-Host ""
Write-Host "---- 8. Startup registry items ----" -ForegroundColor Green

$runKeys = @(
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run",
    "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run",
    "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run"
)

foreach ($key in $runKeys) {
    if (-not (Test-Path $key)) {
        continue
    }

    $props = Get-ItemProperty $key -ErrorAction SilentlyContinue

    foreach ($prop in $props.PSObject.Properties) {
        if ($prop.Name -match "^PS") {
            continue
        }

        if ((Test-RelatedText $prop.Name) -or (Test-RelatedText ([string]$prop.Value))) {
            $propName = $prop.Name
            $propValue = [string]$prop.Value

            Invoke-Do "Delete startup item: $key -> $propName = $propValue" {
                Remove-ItemProperty -Path $key -Name $propName -ErrorAction SilentlyContinue
            }
        }
    }
}

# 9. Common folders
Write-Host ""
Write-Host "---- 9. Common folders ----" -ForegroundColor Green

$commonPaths = New-Object System.Collections.Generic.List[string]

if ($env:ProgramFiles) {
    $commonPaths.Add((Join-Path $env:ProgramFiles "Sangfor"))
}

$pf86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
if ($pf86) {
    $commonPaths.Add((Join-Path $pf86 "Sangfor"))
}

if ($env:ProgramData) {
    $commonPaths.Add((Join-Path $env:ProgramData "Sangfor"))
}

if ($env:APPDATA) {
    $commonPaths.Add((Join-Path $env:APPDATA "Sangfor"))
}

if ($env:LOCALAPPDATA) {
    $commonPaths.Add((Join-Path $env:LOCALAPPDATA "Sangfor"))
}

if ($env:TEMP) {
    $commonPaths.Add((Join-Path $env:TEMP "Sangfor"))
}

if ($env:PUBLIC) {
    $commonPaths.Add((Join-Path $env:PUBLIC "Sangfor"))
}

$paths = $commonPaths | Select-Object -Unique

foreach ($path in $paths) {
    Remove-PathForce -Path $path
}

# 10. Registry leftovers
Write-Host ""
Write-Host "---- 10. Registry leftovers ----" -ForegroundColor Green

$regPaths = @(
    "HKLM:\SOFTWARE\Sangfor",
    "HKLM:\SOFTWARE\WOW6432Node\Sangfor",
    "HKCU:\SOFTWARE\Sangfor",
    "HKLM:\SOFTWARE\EasyConnect",
    "HKLM:\SOFTWARE\WOW6432Node\EasyConnect",
    "HKCU:\SOFTWARE\EasyConnect",
    "HKLM:\SOFTWARE\aTrust",
    "HKLM:\SOFTWARE\WOW6432Node\aTrust",
    "HKCU:\SOFTWARE\aTrust"
)

foreach ($reg in $regPaths) {
    if (Test-Path $reg) {
        Invoke-Do "Delete registry key: $reg" {
            Remove-Item -Path $reg -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# 11. Services registry keys
Write-Host ""
Write-Host "---- 11. Services registry keys ----" -ForegroundColor Green

$serviceRoot = "HKLM:\SYSTEM\CurrentControlSet\Services"

if (Test-Path $serviceRoot) {
    $serviceKeys = Get-ChildItem $serviceRoot -ErrorAction SilentlyContinue |
    Where-Object {
        $item = $_
        $p = Get-ItemProperty -Path $item.PSPath -ErrorAction SilentlyContinue

        (Test-RelatedText $item.PSChildName) -or
        (Test-RelatedText $p.DisplayName) -or
        (Test-RelatedText $p.ImagePath)
    }

    foreach ($key in $serviceKeys) {
        $keyPath = $key.PSPath
        $keyName = $key.PSChildName

        Invoke-Do "Delete Services registry key: $keyName" {
            Remove-Item -Path $keyPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# 12. Network reset
Write-Host ""
Write-Host "---- 12. Network reset ----" -ForegroundColor Green

if ($ResetNetwork) {
    Invoke-Do "netsh winsock reset" {
        netsh winsock reset
    }

    Invoke-Do "netsh int ip reset" {
        netsh int ip reset
    }

    Invoke-Do "ipconfig /flushdns" {
        ipconfig /flushdns
    }
} else {
    Write-Host "ResetNetwork disabled." -ForegroundColor Cyan
}

# 13. Final process pass and final check
Stop-RelatedProcesses -Stage "final" -Rounds 2

Write-Host ""
Write-Host "---- 13. Final check ----" -ForegroundColor Green

Write-Host ""
Write-Host "Remaining processes:" -ForegroundColor Yellow
Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
Where-Object {
    if (Test-ProcessShouldBeIgnored $_) {
        return $false
    }

    (Test-KnownProcessName $_.Name) -or
    (Test-RelatedText $_.Name) -or
    (Test-RelatedText $_.ExecutablePath) -or
    (Test-RelatedText $_.CommandLine)
} |
Select-Object ProcessId, Name, ExecutablePath |
Format-Table -AutoSize

Write-Host ""
Write-Host "Remaining services:" -ForegroundColor Yellow
Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
Where-Object {
    (Test-RelatedText $_.Name) -or
    (Test-RelatedText $_.DisplayName) -or
    (Test-RelatedText $_.PathName)
} |
Select-Object Name, DisplayName, State, StartMode, PathName |
Format-Table -AutoSize

Write-Host ""
Write-Host "Remaining system drivers:" -ForegroundColor Yellow
Get-CimInstance Win32_SystemDriver -ErrorAction SilentlyContinue |
Where-Object {
    (Test-RelatedText $_.Name) -or
    (Test-RelatedText $_.DisplayName) -or
    (Test-RelatedText $_.PathName)
} |
Select-Object Name, DisplayName, State, StartMode, PathName |
Format-Table -AutoSize

Write-Host ""
Write-Host "Common folder check:" -ForegroundColor Yellow
foreach ($path in $paths) {
    if (Test-Path -LiteralPath $path) {
        Write-Host "Still exists: $path" -ForegroundColor Red
    } else {
        Write-Host "Not found: $path" -ForegroundColor DarkGray
    }
}

Write-Host ""
Write-Host "Residual file detail:" -ForegroundColor Yellow
foreach ($path in $paths) {
    if (Test-Path -LiteralPath $path) {
        Write-Host "Residual under: $path" -ForegroundColor Red

        Get-ChildItem -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue |
        Select-Object -First 200 FullName, Length, LastWriteTime |
        Format-Table -AutoSize

        $total = @(Get-ChildItem -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue).Count
        if ($total -gt 200) {
            Write-Host "Only first 200 items shown. Total residual items: $total" -ForegroundColor Yellow
        }
    }
}

Write-Host ""
if ($Apply -and $ScheduleDeleteOnReboot) {
    Write-Host "Delete-on-reboot schedule summary:" -ForegroundColor Yellow
    Write-Host "  Scheduled successfully: $script:DeleteOnRebootSuccessCount" -ForegroundColor DarkGray
    Write-Host "  Failed to schedule:      $script:DeleteOnRebootFailureCount" -ForegroundColor DarkGray

    if ($script:DeleteOnRebootFailureCount -gt 0) {
        Write-Host "  Failed items are usually already removed or path-related. Use -VerboseDeleteSchedule to print every item." -ForegroundColor DarkGray
        Write-Host "  First failed items:" -ForegroundColor DarkGray
        $script:DeleteOnRebootFailures | Select-Object -First 10 | ForEach-Object {
            Write-Host "    $_" -ForegroundColor DarkGray
        }
    }
}

Write-Host ""
if ($Apply) {
    Write-Host "Cleanup executed." -ForegroundColor Green

    if ($ScheduleDeleteOnReboot) {
        Write-Host "Locked files, if any, were scheduled for deletion on reboot." -ForegroundColor Yellow
    }

    if ($PostRebootFinalPass -and (-not $FinalPass)) {
        Write-Host "Post-reboot final-pass task has been registered or updated: $TaskName" -ForegroundColor Yellow
        Write-Host "Please reboot manually when you are ready. The task will run once at startup." -ForegroundColor Green
    } elseif (-not $FinalPass) {
        Write-Host "Please reboot Windows if any driver is still in Stop Pending state." -ForegroundColor Green
    }
} else {
    Write-Host "Preview finished. To apply changes, run with -Apply." -ForegroundColor Cyan
}

if ($FinalPass) {
    Unregister-PostRebootFinalPassTask
    Remove-StageFilesAfterExit
}
