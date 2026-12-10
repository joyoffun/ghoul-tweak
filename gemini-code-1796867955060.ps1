#requires -RunAsAdministrator
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ==============================================================================
# 1. STORAGE, LOGGING, SAFETY GUARD & RESTORE ENGINE
# ==============================================================================
$script:AppRoot     = Join-Path $env:ProgramData "NexusTweaks"
$script:BackupFile  = Join-Path $script:AppRoot "backup_state.json"
$script:ProfileDir  = Join-Path $script:AppRoot "Profiles"
$script:LogFile     = Join-Path $script:AppRoot "nexus_tweaks.log"

foreach ($dir in @($script:AppRoot, $script:ProfileDir)) {
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

$script:ProtectedProcesses = @(
    "System", "Idle", "Registry", "smss", "csrss", "wininit", "services",
    "lsass", "lsm", "svchost", "winlogon", "dwm", "explorer", "fontdrvhost",
    "Memory Compression", "MsMpEng", "NisSrv", "SecurityHealthService",
    "SecurityHealthSystray", "audiodg", "spoolsv", "WmiPrvSE", "taskmgr",
    "powershell", "pwsh", "WindowsTerminal"
)

$script:ProtectedServices = @(
    "WinDefend", "WdNisSvc", "Sense", "mpssvc", "BFE", "wuauserv",
    "TrustedInstaller", "RpcSs", "RpcEptMapper", "DcomLaunch", "LSM",
    "SamSs", "EventLog", "PlugPlay", "Power", "ProfSvc", "UserManager",
    "CryptSvc", "Dhcp", "Dnscache", "nsi", "Netman", "NlaSvc", "WlanSvc",
    "AudioSrv", "AudioEndpointBuilder", "hidserv", "USBHUB3", "usbhub", "usbxhci"
)

function Write-NexusLog {
    param([string]$Message, [string]$Level = "INFO")
    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Level, $Message
    Add-Content -LiteralPath $script:LogFile -Value $line
}

function Test-ProtectedProcess {
    param([string]$Name)
    $clean = [System.IO.Path]::GetFileNameWithoutExtension($Name)
    return ($script:ProtectedProcesses -contains $clean)
}

function Test-ProtectedService {
    param([string]$Name)
    return ($script:ProtectedServices -contains $Name)
}

function Test-SafeCleanPath {
    param([string]$PathToCheck)
    if ([string]::IsNullOrWhiteSpace($PathToCheck)) { return $false }
    $full = [System.IO.Path]::GetFullPath($PathToCheck)
    $forbidden = @(
        [Environment]::GetFolderPath("MyDocuments"),
        [Environment]::GetFolderPath("Desktop"),
        [Environment]::GetFolderPath("MyPictures"),
        [Environment]::GetFolderPath("MyMusic"),
        [Environment]::GetFolderPath("MyVideos"),
        (Join-Path $env:USERPROFILE "Downloads")
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

    foreach ($f in $forbidden) {
        if ($full.StartsWith([System.IO.Path]::GetFullPath($f), [System.StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }
    return $true
}

function Get-BackupStore {
    if (-not (Test-Path -LiteralPath $script:BackupFile)) {
        return @()
    }
    $raw = Get-Content -LiteralPath $script:BackupFile -Raw
    if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
    return @($raw | ConvertFrom-Json)
}

function Save-BackupEntry {
    param(
        [string]$TweakId,
        [string]$Category,
        [string]$Title,
        [hashtable]$Data
    )
    $store = [System.Collections.ArrayList]@(Get-BackupStore)
    $entry = [PSCustomObject]@{
        Id        = [guid]::NewGuid().ToString("N")
        TweakId   = $TweakId
        Category  = $Category
        Title     = $Title
        Timestamp = (Get-Date).ToString("o")
        Data      = $Data
    }
    [void]$store.Add($entry)
    $store | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:BackupFile -Encoding UTF8
    Write-NexusLog "Saved backup for '$Title' ($TweakId)"
}

function Set-RegistryTweakSafe {
    param(
        [string]$TweakId,
        [string]$Category,
        [string]$Title,
        [string]$Path,
        [string]$Name,
        [object]$Value,
        [Microsoft.Win32.RegistryValueKind]$Kind = [Microsoft.Win32.RegistryValueKind]::DWord
    )
    $upper = $Path.ToUpperInvariant()
    if ($upper.Contains("WINDOWS DEFENDER") -or $upper.Contains("FIREWALLPOLICY") -or
        $upper.Contains("SERVICES\WINDEFEND") -or $upper.Contains("SERVICES\MPSSVC")) {
        throw "SafetyGuard blocked modification to protected security path: $Path"
    }

    $existed = $false
    $prevVal = $null
    $prevKind = $Kind

    if (Test-Path -LiteralPath $Path) {
        $item = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue
        if ($null -ne $item) {
            $existed = $true
            $prevVal = $item.$Name
        }
    } else {
        New-Item -Path $Path -Force | Out-Null
    }

    Save-BackupEntry -TweakId $TweakId -Category $Category -Title $Title -Data @{
        Type    = "Registry"
        Path    = $Path
        Name    = $Name
        Existed = $existed
        PrevVal = $prevVal
        Kind    = $prevKind.ToString()
    }

    New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Kind -Force | Out-Null
}

function Undo-LastTweak {
    $store = [System.Collections.ArrayList]@(Get-BackupStore)
    if ($store.Count -eq 0) {
        Write-Host "No reversible tweaks in backup history." -ForegroundColor Yellow
        return
    }

    $last = $store[$store.Count - 1]
    $d = $last.Data

    switch ($d.Type) {
        "Registry" {
            if (-not $d.Existed) {
                Remove-ItemProperty -LiteralPath $d.Path -Name $d.Name -ErrorAction SilentlyContinue
            } elseif ($null -ne $d.PrevVal) {
                New-ItemProperty -Path $d.Path -Name $d.Name -Value $d.PrevVal -Force | Out-Null
            }
        }
        "Service" {
            if (-not (Test-ProtectedService -Name $d.ServiceName)) {
                Set-Service -Name $d.ServiceName -StartupType $d.PrevStartupType -ErrorAction SilentlyContinue
                if ($d.WasRunning) {
                    Start-Service -Name $d.ServiceName -ErrorAction SilentlyContinue
                }
            }
        }
        "PowerPlan" {
            if ($d.PrevGuid) {
                powercfg /setactive $d.PrevGuid | Out-Null
            }
        }
        "Mouse" {
            [NexusWin32]::SetMouseSpeed($d.PrevSpeed) | Out-Null
        }
    }

    $store.RemoveAt($store.Count - 1)
    $store | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:BackupFile -Encoding UTF8
    Write-Host "Reverted: $($last.Title)" -ForegroundColor Green
    Write-NexusLog "Reverted tweak: $($last.Title)"
}

function Undo-AllTweaks {
    $count = @(Get-BackupStore).Count
    while (@(Get-BackupStore).Count -gt 0) {
        Undo-LastTweak
    }
    Write-Host "Undo All complete ($count operations restored)." -ForegroundColor Cyan
}

# ==============================================================================
# 2. WIN32 NATIVE INTEROP (MOUSE SPEED, KEYBOARD REPEAT, WINDOW REFRESH)
# ==============================================================================
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class NexusWin32 {
    public const uint SPI_GETMOUSESPEED = 0x0070;
    public const uint SPI_SETMOUSESPEED = 0x0071;
    public const uint SPI_GETKEYBOARDDELAY = 0x0016;
    public const uint SPI_SETKEYBOARDDELAY = 0x0017;
    public const uint SPI_GETKEYBOARDSPEED = 0x000A;
    public const uint SPI_SETKEYBOARDSPEED = 0x000B;
    public const uint SPIF_UPDATEINIFILE = 0x01;
    public const uint SPIF_SENDCHANGE = 0x02;

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, ref int pvParam, uint fWinIni);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, IntPtr pvParam, uint fWinIni);

    public static int GetMouseSpeed() {
        int speed = 10;
        SystemParametersInfo(SPI_GETMOUSESPEED, 0, ref speed, 0);
        return speed;
    }

    public static bool SetMouseSpeed(int speed) {
        if (speed < 1 || speed > 20) return false;
        return SystemParametersInfo(SPI_SETMOUSESPEED, 0, new IntPtr(speed), SPIF_UPDATEINIFILE | SPIF_SENDCHANGE);
    }

    public static bool SetKeyboardTiming(int delay0to3, int speed0to31) {
        if (delay0to3 < 0 || delay0to3 > 3 || speed0to31 < 0 || speed0to31 > 31) return false;
        bool a = SystemParametersInfo(SPI_SETKEYBOARDDELAY, (uint)delay0to3, IntPtr.Zero, SPIF_UPDATEINIFILE | SPIF_SENDCHANGE);
        bool b = SystemParametersInfo(SPI_SETKEYBOARDSPEED, (uint)speed0to31, IntPtr.Zero, SPIF_UPDATEINIFILE | SPIF_SENDCHANGE);
        return a && b;
    }
}
"@

# ==============================================================================
# 3. HARDWARE DETECTOR, TELEMETRY & BOTTLENECK CLASSIFIER
# ==============================================================================
function Get-NexusHardwareProfile {
    $os   = Get-CimInstance -ClassName Win32_OperatingSystem
    $cpu  = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
    $gpus = @(Get-CimInstance -ClassName Win32_VideoController)
    $cs   = Get-CimInstance -ClassName Win32_ComputerSystem
    $enc  = Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction SilentlyContinue
    $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"

    $ramGb = [Math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
    $freeGb = [Math]::Round($disk.FreeSpace / 1GB, 1)
    $cores = [int]$cpu.NumberOfCores
    $threads = [int]$cpu.NumberOfLogicalProcessors

    $vramGb = 0.0
    foreach ($g in $gpus) {
        if ($g.AdapterRAM -and $g.AdapterRAM -gt 0) {
            $gb = [Math]::Round($g.AdapterRAM / 1GB, 2)
            if ($gb -gt $vramGb) { $vramGb = $gb }
        }
    }

    $laptopCodes = @(8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32)
    $isLaptop = $false
    if ($enc -and $enc.ChassisTypes) {
        $isLaptop = [bool](@($enc.ChassisTypes | Where-Object { $laptopCodes -contains $_ }).Count -gt 0)
    }

    $cpuScore = if ($cores -ge 12) { 4 } elseif ($cores -ge 8) { 3 } elseif ($cores -ge 6) { 2 } elseif ($cores -ge 4) { 1 } else { 0 }
    $gpuScore = if ($vramGb -ge 12) { 4 } elseif ($vramGb -ge 8) { 3 } elseif ($vramGb -ge 6) { 2 } elseif ($vramGb -ge 3.5) { 1 } else { 0 }
    $ramScore = if ($ramGb -ge 31) { 4 } elseif ($ramGb -ge 15.5) { 3 } elseif ($ramGb -ge 11.5) { 2 } elseif ($ramGb -ge 7.5) { 1 } else { 0 }

    $tier = if ($ramGb -le 6.0 -or $vramGb -lt 2.0 -or $cores -le 2) {
        "POTATO PC"
    } elseif (($cpuScore + $gpuScore + $ramScore) -le 4) {
        "LOW-END PC"
    } elseif (($cpuScore + $gpuScore + $ramScore) -le 7) {
        "MID-RANGE PC"
    } elseif (($cpuScore + $gpuScore + $ramScore) -le 10) {
        "HIGH-END PC"
    } else {
        "EXTREME PC"
    }

    $bottleneck = if ($ramGb -lt 8.5) {
        "RAM Capacity Bottleneck (< 8.5 GB)"
    } elseif (($cpuScore - $gpuScore) -ge 2) {
        "GPU-Bound (Lower shadows/render scale)"
    } elseif (($gpuScore - $cpuScore) -ge 2) {
        "CPU-Bound (Lower draw distance/crowd density/background tasks)"
    } else {
        "Balanced CPU/GPU Pipeline"
    }

    $activePlan = (powercfg /getactivescheme) -replace '^Power Scheme GUID:\s*', ''

    [PSCustomObject]@{
        OSName          = "$($os.Caption) (Build $($os.BuildNumber))"
        CPU             = $cpu.Name.Trim()
        CoresThreads    = "$cores Cores / $threads Threads"
        GPUs            = ($gpus.Name -join " | ")
        MaxVRAM_GB      = $vramGb
        RAM_GB          = $ramGb
        SystemFree_GB   = $freeGb
        FormFactor      = if ($isLaptop) { "Laptop" } else { "Desktop" }
        PowerPlan       = $activePlan
        Uptime          = ((Get-Date) - $os.LastBootUpTime).ToString("dd\.hh\:mm\:ss")
        HardwareTier    = $tier
        Bottleneck      = $bottleneck
    }
}

function Show-Dashboard {
    $hw = Get-NexusHardwareProfile
    $cpuLoad = (Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average
    $os = Get-CimInstance Win32_OperatingSystem
    $usedRamGb = [Math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1)
    $totalRamGb = [Math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
    $procCount = @(Get-Process).Count

    Write-Host "`n=== NEXUS TWEAKS — DASHBOARD ===" -ForegroundColor Cyan
    Write-Host "OS          : $($hw.OSName) ($($hw.FormFactor))"
    Write-Host "CPU         : $($hw.CPU) [$($hw.CoresThreads)] — Load: $([Math]::Round($cpuLoad,1))%"
    Write-Host "GPU         : $($hw.GPUs) (VRAM: $($hw.MaxVRAM_GB) GB)"
    Write-Host "RAM         : $usedRamGb / $totalRamGb GB Used"
    Write-Host "Storage C:  : $($hw.SystemFree_GB) GB Free"
    Write-Host "Power Plan  : $($hw.PowerPlan)"
    Write-Host "Processes   : $procCount active | Uptime: $($hw.Uptime)"
    Write-Host "Tier / Bottl: $($hw.HardwareTier) | $($hw.Bottleneck)" -ForegroundColor Magenta
}

# ==============================================================================
# 4. OPTIMIZATION MODULES (FPS, POTATO, ZERO DELAY, INPUT, NETWORK, CLEANER)
# ==============================================================================
function Invoke-PowerPlanOptimize {
    param([ValidateSet("Balanced", "HighPerformance", "UltimatePerformance")][string]$Mode = "HighPerformance")
    $currentRaw = powercfg /getactivescheme
    $prevGuid = if ($currentRaw -match "([0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})") { $Matches[1] } else { "" }

    Save-BackupEntry -TweakId "power_plan" -Category "FPS Booster" -Title "Power Plan ($Mode)" -Data @{
        Type     = "PowerPlan"
        PrevGuid = $prevGuid
    }

    switch ($Mode) {
        "Balanced"            { powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e | Out-Null }
        "HighPerformance"     { powercfg /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c | Out-Null }
        "UltimatePerformance" {
            $ultGuid = "e9a42b02-d5df-448d-aa00-03f14749eb61"
            $list = powercfg /list
            if ($list -notmatch $ultGuid) {
                $dup = powercfg -duplicatescheme $ultGuid
                if ($dup -match "([0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})") {
                    $ultGuid = $Matches[1]
                }
            }
            powercfg /setactive $ultGuid | Out-Null
        }
    }
    Write-Host "Active power plan set to $Mode." -ForegroundColor Green
}

function Invoke-PotatoPreset {
    param([ValidateSet("ULTRA_POTATO", "LOW_END_GAMING", "MAXIMUM_FPS", "BALANCED")][string]$Preset)

    Set-RegistryTweakSafe -TweakId "potato_transparency" -Category "Potato Mode" `
        -Title "Disable Transparency ($Preset)" `
        -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize" `
        -Name "EnableTransparency" -Value 0

    Set-RegistryTweakSafe -TweakId "potato_visualfx" -Category "Potato Mode" `
        -Title "Lightweight Visual Effects ($Preset)" `
        -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects" `
        -Name "VisualFXSetting" -Value 2

    if ($Preset -in @("ULTRA_POTATO", "MAXIMUM_FPS")) {
        Invoke-PowerPlanOptimize -Mode "HighPerformance"
    } else {
        Invoke-PowerPlanOptimize -Mode "Balanced"
    }

    Write-Host "Applied preset: $Preset (reversible via Undo Last / Undo All)." -ForegroundColor Green
}

function Invoke-ZeroDelayScanAndApply {
    Write-Host "`nRunning Zero Delay & Latency Diagnostics..." -ForegroundColor Cyan
    $pingRes = Test-Connection -ComputerName "1.1.1.1" -Count 4 -ErrorAction SilentlyContinue
    $avgPing = if ($pingRes) { [Math]::Round(($pingRes | Measure-Object -Property Latency -Average).Average, 1) } else { -1 }
    Write-Host "ICMP Ping to 1.1.1.1 Average: $avgPing ms"

    $confirm = Read-Host "Apply MMCSS Gaming Priority, Game Mode, and TCPNoDelay/TcpAckFrequency tweaks? (Y/N)"
    if ($confirm -notin @("Y", "y")) {
        Write-Host "Skipped Zero Delay changes." -ForegroundColor Yellow
        return
    }

    Set-RegistryTweakSafe -TweakId "zd_gamemode" -Category "Zero Delay" `
        -Title "Enable Windows Game Mode" `
        -Path "HKCU:\Software\Microsoft\GameBar" -Name "AutoGameModeEnabled" -Value 1

    Set-RegistryTweakSafe -TweakId "zd_mmcss_resp" -Category "Zero Delay" `
        -Title "MMCSS SystemResponsiveness = 0" `
        -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" `
        -Name "SystemResponsiveness" -Value 0

    $nics = Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces" -ErrorAction SilentlyContinue
    foreach ($nic in $nics) {
        if ($nic.GetValue("DhcpIPAddress") -or $nic.GetValue("IPAddress")) {
            Set-RegistryTweakSafe -TweakId "zd_tcp_nodelay" -Category "Zero Delay" `
                -Title "Disable Nagle on $($nic.PSChildName)" `
                -Path $nic.PSPath -Name "TCPNoDelay" -Value 1
            Set-RegistryTweakSafe -TweakId "zd_tcp_ack" -Category "Zero Delay" `
                -Title "TcpAckFrequency = 1 on $($nic.PSChildName)" `
                -Path $nic.PSPath -Name "TcpAckFrequency" -Value 1
        }
    }

    Write-Host "Zero Delay optimizations applied." -ForegroundColor Green
}

function Invoke-InputAndUsbReport {
    $prevSpeed = [NexusWin32]::GetMouseSpeed()
    Save-BackupEntry -TweakId "mouse_speed" -Category "Mouse Tweaks" -Title "Mouse Pointer Speed" -Data @{
        Type     = "Mouse"
        PrevSpeed = $prevSpeed
    }
    [NexusWin32]::SetMouseSpeed(10) | Out-Null
    [NexusWin32]::SetKeyboardTiming(0, 31) | Out-Null

    $usbDevices = Get-PnpDevice -Class USB -PresentOnly -ErrorAction SilentlyContinue | Select-Object -First 10 Status, FriendlyName
    Write-Host "Mouse speed set to 10/20 (1:1); keyboard repeat delay=0, speed=31." -ForegroundColor Green
    $usbDevices | Format-Table -AutoSize
}

function Invoke-SafeTempCleaner {
    $targets = @(
        (Join-Path $env:TEMP "*"),
        (Join-Path $env:WINDIR "Temp\*"),
        (Join-Path $env:LOCALAPPDATA "D3DSCache\*")
    )
    $removed = 0
    foreach ($t in $targets) {
        $parent = Split-Path -Path $t -Parent
        if (Test-SafeCleanPath -PathToCheck $parent) {
            Get-ChildItem -Path $t -Force -ErrorAction SilentlyContinue | ForEach-Object {
                try {
                    Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Stop
                    $removed++
                } catch { }
            }
        }
    }
    Write-Host "Cleaned $removed temporary items safely (user documents/downloads untouched)." -ForegroundColor Green
}

function Show-TopProcesses {
    Get-Process |
        Where-Object { -not (Test-ProtectedProcess -Name $_.ProcessName) } |
        Sort-Object WorkingSet64 -Descending |
        Select-Object -First 15 Id, ProcessName, @{Name="RAM_MB";Expression={[Math]::Round($_.WorkingSet64 / 1MB, 1)}}, @{Name="CPU_s";Expression={[Math]::Round($_.CPU, 1)}} |
        Format-Table -AutoSize
}

# ==============================================================================
# 5. INTERACTIVE CONSOLE LOOP
# ==============================================================================
do {
    Write-Host "`n================ NEXUS TWEAKS (POWERSHELL) ================" -ForegroundColor Cyan
    Write-Host "[1] Dashboard & Hardware Tier    [2] Top Non-System Processes"
    Write-Host "[3] Potato Mode (ULTRA_POTATO)   [4] Zero Delay Scan & Apply"
    Write-Host "[5] Mouse & Keyboard Low-Latency [6] Safe Temp Cache Cleaner"
    Write-Host "[7] Undo Last Tweak              [8] Undo ALL Tweaks"
    Write-Host "[0] Exit"
    $choice = Read-Host "Select option"

    switch ($choice) {
        "1" { Show-Dashboard }
        "2" { Show-TopProcesses }
        "3" { Invoke-PotatoPreset -Preset "ULTRA_POTATO" }
        "4" { Invoke-ZeroDelayScanAndApply }
        "5" { Invoke-InputAndUsbReport }
        "6" { Invoke-SafeTempCleaner }
        "7" { Undo-LastTweak }
        "8" { Undo-AllTweaks }
        "0" { Write-Host "Exiting NEXUS TWEAKS." -ForegroundColor Cyan }
        default { Write-Host "Invalid selection." -ForegroundColor Yellow }
    }
} while ($choice -ne "0")