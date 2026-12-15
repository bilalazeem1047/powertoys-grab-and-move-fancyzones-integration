<#
.SYNOPSIS
  Swaps in the patched PowerToys.GrabAndMove.exe that matches the installed PowerToys.
.DESCRIPTION
  Default       : download the patched exe for the installed version, verify, swap, restart PowerToys.
  -Restore      : put the original exe back.
  -Install      : register a scheduled task (logon + daily, run level Highest) that runs this script quietly.
                  Must be run from an elevated PowerShell.
  Note          : if PowerToys runs as administrator, run this script from an elevated PowerShell too.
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

$WingetHint = 'To recover the stock exe, run: winget install Microsoft.PowerToys --force'

# True only for the official build: valid Authenticode signature from Microsoft Corporation.
# Our CI builds are unsigned, so they never qualify.
function Test-MicrosoftSigned([string]$Path) {
    try {
        $sig = Get-AuthenticodeSignature -LiteralPath $Path
        return (($sig.Status -eq 'Valid') -and $sig.SignerCertificate -and ($sig.SignerCertificate.Subject -like '*Microsoft Corporation*'))
    } catch {
        return $false
    }
}

$ElevatedMsg = 'PowerToys is running as administrator. Re-run this script from an elevated PowerShell.'

function Test-Elevated {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Returns $true when no PowerToys process remains (all stopped), $false if some survive 15 s.
function Stop-PowerToys {
    $procs = @(Get-Process -Name 'PowerToys*' -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return $true }
    # An elevated process cannot be stopped from a non-elevated shell (access denied); log it, keep going.
    $procs | Stop-Process -Force -ErrorAction SilentlyContinue -ErrorVariable stopErr
    if ($stopErr) { Write-Log "Stop-Process: $($stopErr[0].Exception.Message)" }
    $deadline = (Get-Date).AddSeconds(15)
    do {
        $left = @(Get-Process -Name 'PowerToys*' -ErrorAction SilentlyContinue)
        if ($left.Count -eq 0) { return $true }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    return $false
}

function Copy-Swap([string]$Source, [string]$Dest, [string]$PtDir) {
    if (-not (Stop-PowerToys)) {
        Write-Log "ERROR: $ElevatedMsg"
        exit 1
    }
    Copy-Item -Path $Source -Destination $Dest -Force
    Start-Process -FilePath (Join-Path $PtDir 'PowerToys.exe')
}

# --- scheduled task management ---
if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Log "Removed scheduled task '$TaskName'"
    return
}
if ($Install) {
    if (-not (Test-Elevated)) {
        Write-Log 'Run -Install from an elevated PowerShell'
        exit 1
    }
    $target = Join-Path $DataDir 'update-gm.ps1'
    if ($MyInvocation.MyCommand.Path -and ($MyInvocation.MyCommand.Path -ne $target)) {
        Copy-Item -Path $MyInvocation.MyCommand.Path -Destination $target -Force
    }
    if (-not (Test-Path -LiteralPath $target)) {
        Write-Log "ERROR: script copy not found at $target. Save the script to a file and run it from there with -Install."
        exit 1
    }
    $argLine = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Quiet -Repo {1}' -f $target, $Repo
    $action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argLine
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Highest
    $triggers = @((New-ScheduledTaskTrigger -AtLogOn -User $me), (New-ScheduledTaskTrigger -Daily -At '12:00'))
    $settings = New-ScheduledTaskSettingsSet -Hidden -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings -Principal $principal `
        -Description 'Keeps the patched PowerToys Grab & Move exe in place' -Force | Out-Null
    Write-Log "Registered scheduled task '$TaskName' (logon and daily, highest privileges)"
    return
}

# Fail early when PowerToys is configured to run elevated and we are not.
if (-not (Test-Elevated)) {
    $settingsFile = Join-Path $env:LOCALAPPDATA 'Microsoft\PowerToys\settings.json'
    if (Test-Path -LiteralPath $settingsFile) {
        $runElevated = $false
        try { $runElevated = ((Get-Content -LiteralPath $settingsFile -Raw | ConvertFrom-Json).run_elevated -eq $true) } catch { }
        if ($runElevated) {
            Write-Log $ElevatedMsg
            exit 1
        }
    }
}

try {
    $pt   = Get-PtDir
    $exe  = Join-Path $pt $ExeName
    $orig = "$exe.orig"

    if ($Restore) {
        if (-not (Test-Path $orig)) {
            Write-Log "No backup found, refusing to restore. $WingetHint"
            exit 1
        }
        if (-not (Test-MicrosoftSigned $orig)) {
            Write-Log "Backup $orig is not validly signed by Microsoft Corporation, refusing to restore. $WingetHint"
            exit 1
        }
        Copy-Swap $orig $exe $pt
        Write-Log 'Restored original exe'
        return
    }

    # 0.102.3290.0 -> v0.102.3290
    $v = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $pt 'PowerToys.exe')).FileVersion
    $p = $v.Split('.')
    $tag = 'v{0}.{1}.{2}' -f $p[0], $p[1], $p[2]

    $base = "https://github.com/$Repo/releases/download/$tag"
    $tmp  = Join-Path $env:TEMP "gm-patch-$tag-$PID"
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

    # Back up only an official (Microsoft-signed) exe, so a previously patched exe never overwrites the backup.
    if (Test-Path $exe) {
        if (Test-MicrosoftSigned $exe) {
            Copy-Item -Path $exe -Destination $orig -Force
        } elseif (-not (Test-Path $orig)) {
            Write-Log "WARNING: current $ExeName is not Microsoft-signed and no $ExeName.orig exists, so -Restore will not be available. $WingetHint"
        }
    }

    Copy-Swap $newExe $exe $pt
    Write-Log "Installed patched $ExeName for $tag (sha256 $actual)"
} catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    if (-not $Quiet) { throw }
    exit 1
} finally {
    if ($tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
