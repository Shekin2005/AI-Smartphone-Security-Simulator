<#
.SYNOPSIS
    Registers a Windows scheduled task that keeps the simulator reachable.

.DESCRIPTION
    The site depends on three things that do not all survive a reboot:
    Docker Desktop's engine, the containers inside it, and the PostgreSQL
    Windows service. Containers and PostgreSQL come back on their own; Docker
    Desktop does not always, and when its engine is absent nothing listens on
    port 80 and the site is unreachable.

    This installs a task that runs tools/keep-site-up.ps1 at sign-in and every
    five minutes. When the site is healthy the script exits immediately, so the
    cost per run is one HTTP request.

    Registering a logon-triggered task for the current user does not require
    administrator rights. If Windows still refuses, run the same command from
    an elevated PowerShell.

.PARAMETER IntervalMinutes
    How often the watchdog re-checks. Default 5.

.PARAMETER Uninstall
    Remove the task instead of creating it.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\install-keepalive.ps1

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\install-keepalive.ps1 -Uninstall
#>

[CmdletBinding()]
param(
    [int]$IntervalMinutes = 5,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'

$taskName    = 'AI-Simulator-KeepAlive'
$projectRoot = Split-Path -Parent $PSScriptRoot
$watchdog    = Join-Path $PSScriptRoot 'keep-site-up.ps1'

if ($Uninstall) {
    $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($existing) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        Write-Host "removed task $taskName"
    } else {
        Write-Host "task $taskName was not registered"
    }
    exit 0
}

if (-not (Test-Path $watchdog)) {
    throw "watchdog script not found: $watchdog"
}

$action = New-ScheduledTaskAction `
    -Execute 'powershell.exe' `
    -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Quiet' -f $watchdog) `
    -WorkingDirectory $projectRoot

# Fire shortly after sign-in: Docker Desktop needs an interactive session, so a
# boot-time trigger would run before the engine could ever be started.
$logon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$logon.Delay = 'PT45S'

# Then keep checking. Ten years is treated as "indefinitely" by the scheduler.
$repeat = New-ScheduledTaskTrigger `
    -Once `
    -At (Get-Date).AddMinutes(1) `
    -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) `
    -RepetitionDuration (New-TimeSpan -Days 3650)

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 15)

Register-ScheduledTask `
    -TaskName $taskName `
    -Action $action `
    -Trigger @($logon, $repeat) `
    -Settings $settings `
    -Description 'Starts Docker Desktop and brings the AI Smartphone Security Simulator back up when it is unreachable. Runs keep-site-up.ps1, which is idempotent.' `
    -Force | Out-Null

$task = Get-ScheduledTask -TaskName $taskName
$info = Get-ScheduledTaskInfo -TaskName $taskName

Write-Host ''
Write-Host "registered : $taskName"
Write-Host "state      : $($task.State)"
Write-Host "script     : $watchdog"
Write-Host "runs       : at sign-in (+45s) and every $IntervalMinutes minutes"
Write-Host "log        : $(Join-Path $projectRoot 'tools\out\keep-site-up.log')"
Write-Host ''
Write-Host 'Test it now:'
Write-Host "  Start-ScheduledTask -TaskName $taskName"
Write-Host "  Get-Content '$projectRoot\tools\out\keep-site-up.log' -Tail 20"
