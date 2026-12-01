<#
.SYNOPSIS
    Keeps the AI Smartphone Security Simulator reachable without manual steps.

.DESCRIPTION
    Run this after a reboot, or let the scheduled task installed by
    install-keepalive.ps1 run it for you. It is idempotent: if the site is
    already answering it does nothing and exits 0.

    What it does, in order:

      1. Asks http://127.0.0.1/api/health whether the site is up.
      2. If not, starts Docker Desktop and waits for the engine.
      3. Brings the stack up with --env-file .env.stack, which is the file that
         points the app at the PostgreSQL instance on this machine. Without
         that flag Compose would substitute the localhost URL from .env and
         the app would fail to start.
      4. Waits for the health check to pass again.

    Every run appends one line to tools/out/keep-site-up.log so a failure
    leaves evidence instead of silence.

.PARAMETER Force
    Act even when the site is already healthy. Useful for confirming the
    recovery path works.

.PARAMETER Quiet
    Write only to the log file, not to the console.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\keep-site-up.ps1

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\keep-site-up.ps1 -Force
#>

[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$Quiet,
    [int]$EngineTimeoutSeconds = 240,
    [int]$HealthTimeoutSeconds = 150
)

$ErrorActionPreference = 'Continue'

$projectRoot = Split-Path -Parent $PSScriptRoot
$logDir      = Join-Path $projectRoot 'tools\out'
$logFile     = Join-Path $logDir 'keep-site-up.log'
$providers   = @('http://127.0.0.1/api/health', 'http://localhost/api/health')

# Docker Desktop's launcher, with a couple of fallbacks. The CLI lives beside
# it under resources\bin, and is not always on PATH inside a scheduled task.
$desktopCandidates = @(
    (Join-Path $env:LOCALAPPDATA 'Programs\DockerDesktop\Docker Desktop.exe'),
    'C:\Program Files\Docker\Docker\Docker Desktop.exe',
    (Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe')
)

if (-not (Test-Path $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}

function Write-RunLog {
    param([string]$Message)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    try { Add-Content -Path $logFile -Value $line -Encoding UTF8 } catch { }
    if (-not $Quiet) { Write-Host $line }
}

function Resolve-DockerCli {
    $cmd = Get-Command docker.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidate = Join-Path $env:LOCALAPPDATA 'Programs\DockerDesktop\resources\bin\docker.exe'
    if (Test-Path $candidate) { return $candidate }
    return $null
}

function Resolve-DockerDesktop {
    foreach ($p in $desktopCandidates) {
        if ($p -and (Test-Path $p)) { return $p }
    }
    return $null
}

function Test-SiteHealthy {
    foreach ($url in $providers) {
        try {
            $r = Invoke-WebRequest -Uri $url -TimeoutSec 6 -UseBasicParsing -ErrorAction Stop
            if ($r.StatusCode -eq 200 -and $r.Content -match 'running') { return $true }
        } catch { }
    }
    return $false
}

function Test-EngineUp {
    param([string]$Docker)
    if (-not $Docker) { return $false }
    $null = & $Docker info --format '{{.ServerVersion}}' 2>$null
    return ($LASTEXITCODE -eq 0)
}

# --------------------------------------------------
# Log rotation: keep the file small enough to read.
# --------------------------------------------------
if ((Test-Path $logFile) -and ((Get-Item $logFile).Length -gt 512KB)) {
    $keep = Get-Content $logFile -Tail 200
    Set-Content -Path $logFile -Value $keep -Encoding UTF8
}

Write-RunLog '--- run started ---'

# Check first, then decide what to log. Reporting 'site not answering' before
# looking is what made a -Force run look like an outage in the log.
if (Test-SiteHealthy) {
    if (-not $Force) {
        Write-RunLog 'site already healthy, nothing to do'
        exit 0
    }
    Write-RunLog 'site healthy, continuing because -Force was given'
} else {
    Write-RunLog 'site not answering'
}

$docker = Resolve-DockerCli
if (-not $docker) {
    Write-RunLog 'FATAL: docker CLI not found; cannot continue'
    exit 1
}

if (-not (Test-EngineUp -Docker $docker)) {
    $desktop = Resolve-DockerDesktop
    if (-not $desktop) {
        Write-RunLog 'FATAL: Docker engine is down and Docker Desktop was not found'
        exit 1
    }

    Write-RunLog "starting Docker Desktop: $desktop"
    try {
        Start-Process -FilePath $desktop -ErrorAction Stop | Out-Null
    } catch {
        Write-RunLog "could not start Docker Desktop: $($_.Exception.Message)"
    }

    $deadline = (Get-Date).AddSeconds($EngineTimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        if (Test-EngineUp -Docker $docker) { break }
    }
}

if (-not (Test-EngineUp -Docker $docker)) {
    Write-RunLog "FATAL: engine still unavailable after $EngineTimeoutSeconds seconds"
    exit 1
}

Write-RunLog 'engine responding, bringing the stack up'

Push-Location $projectRoot
try {
    $envFile = Join-Path $projectRoot '.env.stack'
    if (Test-Path $envFile) {
        $output = & $docker compose --env-file $envFile up -d 2>&1
    } else {
        Write-RunLog 'WARNING: .env.stack is missing; falling back to compose defaults'
        $output = & $docker compose up -d 2>&1
    }
    $code = $LASTEXITCODE

    foreach ($line in $output) {
        if ("$line".Trim()) { Write-RunLog "  $line" }
    }

    if ($code -ne 0) {
        Write-RunLog "WARNING: compose exited with code $code"
    }
} catch {
    Write-RunLog "compose failed: $($_.Exception.Message)"
} finally {
    Pop-Location
}

$deadline = (Get-Date).AddSeconds($HealthTimeoutSeconds)
while ((Get-Date) -lt $deadline) {
    if (Test-SiteHealthy) {
        Write-RunLog 'site healthy again'
        exit 0
    }
    Start-Sleep -Seconds 5
}

Write-RunLog "FATAL: site still not healthy after $HealthTimeoutSeconds seconds"
Write-RunLog 'check: docker ps ; docker logs sim-app --tail 40'
exit 1
