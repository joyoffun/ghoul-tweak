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
      <StackPanel Margin="24">
        <StackPanel Name="List"/>
        <StackPanel Orientation="Horizontal"><Button Name="Apply" Content="Preview and apply"/><Button Name="Undo" Content="Undo all"/><Button Name="Point" Content="Create restore point"/></StackPanel>
        <TextBlock Name="Status" Foreground="White" Margin="0,16" TextWrapping="Wrap"/>
      </StackPanel>
    </TabItem>
  </TabControl>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
'Stats','Hardware','Search','Refresh','End','Grid','List','Apply','Undo','Point','Status' | ForEach-Object { $ui[$_] = $window.FindName($_) }

function New-Setting($key, $name, $value, $type = 'String') { @{ Key = $key; Name = $name; Value = $value; Type = $type } }
$cp = 'HKCU:\Control Panel'
$cv = 'HKCU:\Software\Microsoft'
$tweaks = @(
    @{ Label = 'Turn on Game Mode'; Items = @(New-Setting "$cv\GameBar" AutoGameModeEnabled 1 DWord) }
    @{ Label = 'Turn off transparency'; Items = @(New-Setting "$cv\Windows\CurrentVersion\Themes\Personalize" EnableTransparency 0 DWord) }
    @{ Label = 'Turn off minimize animations'; Items = @(New-Setting "$cp\Desktop\WindowMetrics" MinAnimate 0) }
    @{ Label = 'Turn off the Sticky Keys shortcut'; Items = @(New-Setting "$cp\Accessibility\StickyKeys" Flags 506) }
    @{ Label = 'Shortest keyboard repeat delay'; Items = @(New-Setting "$cp\Keyboard" KeyboardDelay 0) }
    @{ Label = 'Fastest keyboard repeat rate'; Items = @(New-Setting "$cp\Keyboard" KeyboardSpeed 31) }
    @{ Label = 'Turn off mouse acceleration'; Items = @((New-Setting "$cp\Mouse" MouseSpeed 0), (New-Setting "$cp\Mouse" MouseThreshold1 0), (New-Setting "$cp\Mouse" MouseThreshold2 0)) }
    @{ Label = 'Use the High performance power plan'; Items = @(New-Setting POWER Plan '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c') }
)

$dir = Join-Path $env:LOCALAPPDATA 'NexusTweaks'
New-Item $dir -ItemType Directory -Force | Out-Null
$file = Join-Path $dir 'backup-ps.json'
$backup = @{}
if (Test-Path $file) { (Get-Content $file -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $backup[$_.Name] = $_.Value } }

function Get-Val($i) {
    if ($i.Key -eq 'POWER') { return [regex]::Match((powercfg /getactivescheme), '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}').Value }
    if (Test-Path $i.Key) { (Get-Item $i.Key).GetValue($i.Name) }
}
function Set-Val($i, $value) {
    if ($i.Key -eq 'POWER') {
        powercfg /setactive $value
        if ($LASTEXITCODE) { throw 'That power plan is not available on this PC.' }
        return
    }
    if (-not (Test-Path $i.Key)) { New-Item $i.Key -Force | Out-Null }
    if ($null -eq $value) { Remove-ItemProperty $i.Key $i.Name -ErrorAction SilentlyContinue }
    else { New-ItemProperty $i.Key $i.Name -Value $value -PropertyType $i.Type -Force | Out-Null }
}
function Save-Backup { $backup | ConvertTo-Json | Set-Content $file }

foreach ($t in $tweaks) {
    $box = New-Object Windows.Controls.CheckBox -Property @{ Content = $t.Label; Tag = $t; Foreground = 'White'; Margin = '0,6' }
    [void]$ui.List.Children.Add($box)
}

$ui.Apply.Add_Click({
    try {
        $chosen = @($ui.List.Children | Where-Object IsChecked | ForEach-Object Tag)
        if (-not $chosen) { $ui.Status.Text = 'Select at least one tweak.'; return }
        $preview = foreach ($t in $chosen) { foreach ($i in $t.Items) { "$($t.Label) [$($i.Name)]: $(Get-Val $i) to $($i.Value)" } }
        if ([Windows.MessageBox]::Show(($preview -join "`n"), 'Apply these changes?', 'YesNo') -ne 'Yes') { return }
        foreach ($i in $chosen.Items) {
            $id = "$($i.Key)|$($i.Name)"
            if (-not $backup.ContainsKey($id)) { $backup[$id] = Get-Val $i; Save-Backup }
            Set-Val $i $i.Value
        }
        $ui.Status.Text = 'Applied. Sign out and back in for all settings to take effect.'
    } catch { $ui.Status.Text = "Failed: $_" }
})

$ui.Undo.Add_Click({
    try {
        foreach ($i in $tweaks.Items) {
            $id = "$($i.Key)|$($i.Name)"
            if ($backup.ContainsKey($id)) { Set-Val $i $backup[$id]; $backup.Remove($id); Save-Backup }
        }
        $ui.Status.Text = 'Original settings restored. Sign out and back in.'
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
