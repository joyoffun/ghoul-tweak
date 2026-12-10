Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$ErrorActionPreference = 'Stop'

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Nexus Tweaks" Width="860" Height="600" Background="#0D0F1E">
  <Window.Resources>
    <Style TargetType="Button"><Setter Property="Background" Value="#6D3BFF"/><Setter Property="Foreground" Value="White"/><Setter Property="Padding" Value="16,8"/><Setter Property="Margin" Value="0,8,8,0"/></Style>
  </Window.Resources>
  <TabControl TabStripPlacement="Left" Background="#14172B">
    <TabItem Header="Dashboard">
      <StackPanel Margin="24">
        <TextBlock Name="Stats" Foreground="#22D3FF" FontSize="20"/>
        <TextBlock Name="Hardware" Foreground="White" Margin="0,24" TextWrapping="Wrap"/>
      </StackPanel>
    </TabItem>
    <TabItem Header="Processes">
      <DockPanel Margin="16">
        <TextBox Name="Search" DockPanel.Dock="Top" Margin="0,0,0,8" Padding="6" ToolTip="Search by name"/>
        <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal"><Button Name="Refresh" Content="Refresh"/><Button Name="End" Content="End selected"/></StackPanel>
        <DataGrid Name="Grid" IsReadOnly="True"/>
      </DockPanel>
    </TabItem>
    <TabItem Header="Tweaks">
      <DockPanel Margin="24">
        <StackPanel DockPanel.Dock="Bottom">
          <WrapPanel><Button Name="Apply" Content="Preview and apply"/><Button Name="Undo" Content="Undo all"/><Button Name="Game" Content="Pick a game: use fast GPU"/><Button Name="Point" Content="Create restore point"/></WrapPanel>
          <TextBlock Name="Status" Foreground="White" Margin="0,12" TextWrapping="Wrap"/>
        </StackPanel>
        <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel Name="List"/></ScrollViewer>
      </DockPanel>
    </TabItem>
  </TabControl>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
'Stats','Hardware','Search','Refresh','End','Grid','List','Apply','Undo','Point','Status','Game' | ForEach-Object { $ui[$_] = $window.FindName($_) }

function New-Setting($key, $name, $value, $type = 'String') { @{ Key = $key; Name = $name; Value = $value; Type = $type } }
function New-Tweak($group, $label, $items, [switch]$Admin) { @{ Group = $group; Label = $label; Items = @($items); Admin = [bool]$Admin } }
$cp = 'HKCU:\Control Panel'
$cv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion'
$sys = 'HKLM:\SYSTEM\CurrentControlSet\Control'
$tweaks = @(
    New-Tweak 'FPS' 'Turn on Game Mode' (New-Setting 'HKCU:\Software\Microsoft\GameBar' AutoGameModeEnabled 1 DWord)
    New-Tweak 'FPS' 'Turn off background game recording' @((New-Setting 'HKCU:\System\GameConfigStore' GameDVR_Enabled 0 DWord), (New-Setting "$cv\GameDVR" AppCaptureEnabled 0 DWord))
    New-Tweak 'FPS' 'High performance power plan' (New-Setting POWER Plan '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c')
    New-Tweak 'FPS' 'Turn off transparency' (New-Setting "$cv\Themes\Personalize" EnableTransparency 0 DWord)
    New-Tweak 'FPS' 'Turn off background Store apps (Windows 10)' (New-Setting "$cv\BackgroundAccessApplications" GlobalUserDisabled 1 DWord)
    New-Tweak 'FPS' 'Hardware GPU scheduling (supported GPUs, restart)' (New-Setting "$sys\GraphicsDrivers" HwSchMode 2 DWord) -Admin
    New-Tweak 'FPS' 'Turn off power throttling (more heat and battery use)' (New-Setting "$sys\Power\PowerThrottling" PowerThrottlingOff 1 DWord) -Admin
    New-Tweak 'Input delay' 'Turn off mouse acceleration' @((New-Setting "$cp\Mouse" MouseSpeed 0), (New-Setting "$cp\Mouse" MouseThreshold1 0), (New-Setting "$cp\Mouse" MouseThreshold2 0))
    New-Tweak 'Input delay' 'Shortest keyboard repeat delay' (New-Setting "$cp\Keyboard" KeyboardDelay 0)
    New-Tweak 'Input delay' 'Fastest keyboard repeat rate' (New-Setting "$cp\Keyboard" KeyboardSpeed 31)
    New-Tweak 'Input delay' 'Turn off USB selective suspend (plugged in)' (New-Setting '2a737441-1930-4402-8d77-b2bebba308a3' '48e6b7a6-50f5-4782-a5d4-53bb8f07e226' 0 Power)
    New-Tweak 'Input delay' 'Turn off PCI Express power saving (plugged in)' (New-Setting '501a4d13-42af-4429-9fd1-a8218c268e20' 'ee12f906-d277-404b-b6da-e5fa1a576df5' 0 Power)
    New-Tweak 'Input delay' 'Turn off Sticky, Filter and Toggle Keys shortcuts' @((New-Setting "$cp\Accessibility\StickyKeys" Flags 506), (New-Setting "$cp\Accessibility\Keyboard Response" Flags 122), (New-Setting "$cp\Accessibility\ToggleKeys" Flags 58))
    New-Tweak 'Desktop' 'Turn off minimize animations' (New-Setting "$cp\Desktop\WindowMetrics" MinAnimate 0)
    New-Tweak 'Desktop' 'Turn off taskbar animations' (New-Setting "$cv\Explorer\Advanced" TaskbarAnimations 0 DWord)
    New-Tweak 'Desktop' 'Open menus instantly' (New-Setting "$cp\Desktop" MenuShowDelay 0)
)

$dir = Join-Path $env:LOCALAPPDATA 'NexusTweaks'
New-Item $dir -ItemType Directory -Force | Out-Null
$file = Join-Path $dir 'backup-ps.json'
$backup = @{}
if (Test-Path $file) {
    (Get-Content $file -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object {
        $v = $_.Value
        if ($v -is [System.Management.Automation.PSCustomObject]) { $v = $null }
        $backup[$_.Name] = $v
    }
}
function Save-Backup { $backup | ConvertTo-Json | Set-Content $file }
function Get-Scheme { [regex]::Match("$(powercfg /getactivescheme)", '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}').Value }

function Get-Val($i) {
    if ($i.Key -eq 'POWER') { return Get-Scheme }
    if ($i.Type -eq 'Power') {
        $hex = [regex]::Matches("$(powercfg /query (Get-Scheme) $i.Key $i.Name)", '0x[0-9a-fA-F]{8}')
        if ($hex.Count -lt 2) { throw 'Not available on this PC.' }
        return [Convert]::ToInt32($hex[$hex.Count - 2].Value, 16)
    }
    if (Test-Path $i.Key) { (Get-Item $i.Key).GetValue($i.Name) }
}
function Set-Val($i, $value, $scheme) {
    if ($i.Key -eq 'POWER') {
        powercfg /setactive $value
        if ($LASTEXITCODE) { throw 'That power plan is not available on this PC.' }
    } elseif ($i.Type -eq 'Power') {
        if (-not $scheme) { $scheme = Get-Scheme }
        powercfg /setacvalueindex $scheme $i.Key $i.Name $value
        if ($LASTEXITCODE) { throw 'Could not change that power setting.' }
        powercfg /setactive (Get-Scheme)
    } else {
        if (-not (Test-Path $i.Key)) { New-Item $i.Key -Force | Out-Null }
        if ($null -ne $value) { New-ItemProperty $i.Key $i.Name -Value $value -PropertyType $i.Type -Force | Out-Null }
        elseif ($null -ne (Get-Val $i)) { Remove-ItemProperty $i.Key $i.Name }
    }
}
function Set-Saved($i) {
    $id = "$($i.Key)|$($i.Name)"
    if ($i.Type -eq 'Power') { $id += "|$(Get-Scheme)" }
    if (-not $backup.ContainsKey($id)) {
        $old = Get-Val $i
        if ($null -eq $old) { $old = $null }
        $backup[$id] = $old
        Save-Backup
    }
    Set-Val $i $i.Value
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
foreach ($g in 'FPS', 'Input delay', 'Desktop') {
    [void]$ui.List.Children.Add((New-Object Windows.Controls.TextBlock -Property @{ Text = $g; Foreground = '#22D3FF'; FontSize = 18; Margin = '0,8' }))
    foreach ($t in $tweaks | Where-Object { $_.Group -eq $g }) {
        $box = New-Object Windows.Controls.CheckBox -Property @{ Content = $t.Label; Tag = $t; Foreground = 'White'; Margin = '0,4' }
        if ($t.Admin -and -not $isAdmin) { $box.IsEnabled = $false; $box.Content = "$($t.Label) - run as administrator" }
        [void]$ui.List.Children.Add($box)
    }
}

$ui.Apply.Add_Click({
    try {
        $chosen = @($ui.List.Children | Where-Object IsChecked | ForEach-Object Tag)
        if ($chosen.Count -eq 0) { $ui.Status.Text = 'Select at least one tweak.'; return }
        $preview = foreach ($t in $chosen) { foreach ($i in $t.Items) {
            try { "$($t.Label): $(Get-Val $i) to $($i.Value)" } catch { "$($t.Label): not available" }
        } }
        if ([Windows.MessageBox]::Show(($preview -join "`n"), 'Apply these changes?', 'YesNo') -ne 'Yes') { return }
        $failed = @()
        foreach ($t in $chosen) {
            try { foreach ($i in $t.Items) { Set-Saved $i } } catch { $failed += "$($t.Label): $_" }
        }
        $ui.Status.Text = if ($failed) { "Some tweaks failed:`n" + ($failed -join "`n") } else { 'Applied. Restart your PC to finish.' }
    } catch { $ui.Status.Text = "Failed: $_" }
})

$ui.Undo.Add_Click({
    $failed = @()
    foreach ($id in @($backup.Keys)) {
        try {
            $key, $name, $scheme = $id -split '\|'
            $item = $tweaks | ForEach-Object { $_.Items } | Where-Object { $_.Key -eq $key -and $_.Name -eq $name } | Select-Object -First 1
            if (-not $item) { $item = New-Setting $key $name $null }
            Set-Val $item $backup[$id] $scheme
            $backup.Remove($id)
            Save-Backup
        } catch { $failed += "$name - $_" }
    }
    $ui.Status.Text = if ($failed) { "Could not undo (try as administrator):`n" + ($failed -join "`n") } else { 'Original settings restored. Restart your PC.' }
})

$ui.Game.Add_Click({
    try {
        $d = New-Object Microsoft.Win32.OpenFileDialog -Property @{ Filter = 'Game (*.exe)|*.exe' }
        if ($d.ShowDialog()) {
            Set-Saved (New-Setting 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' $d.FileName 'GpuPreference=2;')
            $ui.Status.Text = 'That game is set to the high performance GPU. Restart the game.'
        }
    } catch { $ui.Status.Text = "Failed: $_" }
})

$ui.Point.Add_Click({
    try {
        $cmd = "try { Checkpoint-Computer -Description 'Nexus Tweaks' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningAction Stop } catch { exit 1 }"
        $p = Start-Process powershell.exe -Verb RunAs -Wait -PassThru -ArgumentList "-NoProfile -Command `"$cmd`""
        $ui.Status.Text = if ($p.ExitCode) { 'No restore point made. Check that System Protection is on.' } else { 'Restore point created.' }
    } catch { $ui.Status.Text = "Failed: $_" }
})

$script:procs = @()
function Show-Procs { $ui.Grid.ItemsSource = @($script:procs | Where-Object { $_.Name -like "*$($ui.Search.Text)*" }) }
function Load-Procs {
    $before = @{}
    Get-Process | ForEach-Object { $before[$_.Id] = $_.CPU }
    Start-Sleep -Milliseconds 500
    $script:procs = @(Get-Process | ForEach-Object {
        $pct = if ($before.ContainsKey($_.Id)) { [math]::Max(0, ($_.CPU - $before[$_.Id]) / 0.5 / [Environment]::ProcessorCount * 100) } else { 0 }
        [pscustomobject]@{ Name = $_.ProcessName; PID = $_.Id; CPU = [math]::Round($pct, 1); RAM_MB = [math]::Round($_.WorkingSet64 / 1MB) }
    } | Sort-Object RAM_MB -Descending)
    Show-Procs
}
$ui.Search.Add_TextChanged({ Show-Procs })
$ui.Refresh.Add_Click({ Load-Procs })

$protected = 'explorer','dwm','winlogon','csrss','wininit','services','lsass','smss','svchost','sihost','ctfmon','fontdrvhost','taskhostw','MsMpEng','SecurityHealthSystray','RuntimeBroker','powershell'
$ui.End.Add_Click({
    try {
        $x = $ui.Grid.SelectedItem
        if (-not $x) { return }
        $p = Get-Process -Id $x.PID
        if ($p.ProcessName -ne $x.Name -or $p.SessionId -ne (Get-Process -Id $PID).SessionId -or $protected -contains $x.Name) {
            [void][Windows.MessageBox]::Show('This process is protected or has changed.'); return
        }
        if ([Windows.MessageBox]::Show("End $($x.Name)? Unsaved work in it will be lost.", 'Confirm', 'YesNo') -eq 'Yes') {
            Stop-Process -Id $x.PID -Force
            Load-Procs
        }
    } catch { [void][Windows.MessageBox]::Show("$_") }
})

function Update-Stats {
    try {
        $cpu = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
        $os = Get-CimInstance Win32_OperatingSystem
        $drive = Get-PSDrive $env:SystemDrive.TrimEnd(':')
        $ui.Stats.Text = "CPU $cpu%`nRAM {0:0}%`nSystem drive {1:0}% full`nProcesses $(@(Get-Process).Count)`nUptime {2:d\.hh\:mm}" -f `
            (100 - 100 * $os.FreePhysicalMemory / $os.TotalVisibleMemorySize), (100 * $drive.Used / ($drive.Used + $drive.Free)), ((Get-Date) - $os.LastBootUpTime)
    } catch { $ui.Stats.Text = "Monitoring failed: $_" }
}
$timer = New-Object Windows.Threading.DispatcherTimer -Property @{ Interval = [TimeSpan]::FromSeconds(2) }
$timer.Add_Tick({ Update-Stats })

$window.Add_ContentRendered({
    Update-Stats
    $ui.Hardware.Text = "Windows: $((Get-CimInstance Win32_OperatingSystem).Caption)`nCPU: $((Get-CimInstance Win32_Processor).Name -join ', ')`nGPU: $((Get-CimInstance Win32_VideoController).Name -join ', ')"
    Load-Procs
    $timer.Start()
})
[void]$window.ShowDialog()
$timer.Stop()
