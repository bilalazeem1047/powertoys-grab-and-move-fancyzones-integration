<#
.SYNOPSIS
  Swaps in the patched PowerToys.GrabAndMove.exe that matches the installed PowerToys.
.DESCRIPTION
  Default       : download the patched exe for the installed version, verify, swap, restart PowerToys.
  -Restore      : put the original exe back.
  -Install      : register a per-user scheduled task (logon + daily) that runs this script quietly.
  -Uninstall    : remove that task.
  -Quiet        : no console output (log file only).
#>
[CmdletBinding()]
param(
    [switch]$Restore,
    [switch]$Install,
    [switch]$Uninstall,
    [switch]$Quiet,
    [string]$Repo = 'bilalazeem1047/powertoys-grab-and-move-fancyzones-integration'
)

$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 does not use TLS 1.2 by default.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$ExeName  = 'PowerToys.GrabAndMove.exe'
$TaskName = 'PowerToys GM Patch'
$DataDir  = Join-Path $env:LOCALAPPDATA 'PowerToys-gm-patch'
$LogFile  = Join-Path $DataDir 'update.log'
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null

function Write-Log([string]$Msg) {
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Msg
    Add-Content -Path $LogFile -Value $line
    if (-not $Quiet) { Write-Host $Msg }
}

function Get-PtDir {
    foreach ($d in @((Join-Path $env:LOCALAPPDATA 'PowerToys'), (Join-Path $env:ProgramFiles 'PowerToys'))) {
        if (Test-Path (Join-Path $d 'PowerToys.exe')) { return $d }
    }
    throw 'PowerToys installation not found'
}

function Get-Sha([string]$Path) { (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLower() }

function Stop-PowerToys {
    $procs = Get-Process -Name 'PowerToys*' -ErrorAction SilentlyContinue
    if ($procs) {
        $procs | Stop-Process -Force -ErrorAction SilentlyContinue
        $procs | Wait-Process -Timeout 15 -ErrorAction SilentlyContinue
    }
}

function Copy-Swap([string]$Source, [string]$Dest, [string]$PtDir) {
    Stop-PowerToys
    Copy-Item -Path $Source -Destination $Dest -Force
    Start-Process -FilePath (Join-Path $PtDir 'PowerToys.exe')
}

# --- scheduled task management (no admin needed for a per-user task) ---
if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Log "Removed scheduled task '$TaskName'"
    return
}
if ($Install) {
    $target = Join-Path $DataDir 'update-gm.ps1'
    if ($MyInvocation.MyCommand.Path -and ($MyInvocation.MyCommand.Path -ne $target)) {
        Copy-Item -Path $MyInvocation.MyCommand.Path -Destination $target -Force
    }
    $argLine = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Quiet -Repo {1}' -f $target, $Repo
    $action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argLine
    $triggers = @((New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME), (New-ScheduledTaskTrigger -Daily -At '12:00'))
    $settings = New-ScheduledTaskSettingsSet -Hidden -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings `
        -Description 'Keeps the patched PowerToys Grab & Move exe in place' -Force | Out-Null
    Write-Log "Registered scheduled task '$TaskName' (logon and daily)"
    return
}

try {
    $pt   = Get-PtDir
    $exe  = Join-Path $pt $ExeName
    $orig = "$exe.orig"

    if ($Restore) {
        if (-not (Test-Path $orig)) { Write-Log 'No backup found, nothing to restore'; return }
        Copy-Swap $orig $exe $pt
        Write-Log 'Restored original exe'
        return
    }

    # 0.102.3290.0 -> v0.102.3290
    $v = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $pt 'PowerToys.exe')).FileVersion
    $p = $v.Split('.')
    $tag = 'v{0}.{1}.{2}' -f $p[0], $p[1], $p[2]

    $base = "https://github.com/$Repo/releases/download/$tag"
    $tmp  = Join-Path $env:TEMP "gm-patch-$tag"
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $newExe = Join-Path $tmp $ExeName
    $newSha = "$newExe.sha256"

    try {
        Invoke-WebRequest -UseBasicParsing -Uri "$base/$ExeName.sha256" -OutFile $newSha
        Invoke-WebRequest -UseBasicParsing -Uri "$base/$ExeName" -OutFile $newExe
    } catch {
        $status = $null
        if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
        if ($status -eq 404) {
            Write-Log "No patched build for $tag yet (CI runs daily); keeping current exe"
            return
        }
        throw
    }

    $expected = ((Get-Content $newSha -Raw).Trim() -split '\s+')[0].ToLower()
    $actual = Get-Sha $newExe
    if ($actual -ne $expected) { throw "Hash mismatch for download ($actual vs $expected)" }

    if ((Test-Path $exe) -and ((Get-Sha $exe) -eq $actual)) {
        if (-not $Quiet) { Write-Host 'Already patched' }
        return
    }

    # Current exe is not the patched one, so it is a fresh official exe: refresh the backup.
    if (Test-Path $exe) { Copy-Item -Path $exe -Destination $orig -Force }

    Copy-Swap $newExe $exe $pt
    Write-Log "Installed patched $ExeName for $tag (sha256 $actual)"
} catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    if (-not $Quiet) { throw }
    exit 1
}
