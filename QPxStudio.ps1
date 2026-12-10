<#
    QPx Studio 1.0
    A point and click front end for QPxTool (cdvdcontrol + qscan), built for Mike's Plextor PX-760A.

    Tabs:
      Drive     drive identity, firmware, life counters, supported features
      Settings  Plextor settings with presets (Silent mode is locked off)
      Scan      quality scans with live graphs, PASS / MARGINAL / FAIL verdict, auto saved reports
      History   every saved scan, side by side numbers, overlay graphs to compare burns
      Burn      ImgBurn burn + verify at the right speed (DL 6x, SL 8x), then an automatic scan

    QPxTool is GPL v2 software by Gennady "ShultZ" Kozlov. This front end is GPL v2 as well.
#>
param([switch]$NoGui)

$ErrorActionPreference = 'Stop'
# When started from QPxStudio.exe the script runs from a temp copy, and the exe passes its own folder in QPX_STUDIO_ROOT.
$script:AppRoot = $(if ($env:QPX_STUDIO_ROOT -and (Test-Path -LiteralPath $env:QPX_STUDIO_ROOT)) { $env:QPX_STUDIO_ROOT } else { Split-Path -Parent $PSCommandPath })
$script:LogFile = Join-Path $script:AppRoot 'QPxStudio.log'
function Write-StudioLog([string]$t) { try { Add-Content -LiteralPath $script:LogFile -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $t) } catch {} }
trap {
    Write-StudioLog ("ERROR: " + $_.Exception.Message + "`r`n    at " + $_.InvocationInfo.PositionMessage + "`r`n" + $_.ScriptStackTrace)
    try { Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.MessageBox]::Show("QPx Studio hit an error:`n`n" + $_.Exception.Message + "`n`nDetails were saved to QPxStudio.log", 'QPx Studio') | Out-Null } catch {}
    break
}
Write-StudioLog ("Start. PS " + $PSVersionTable.PSVersion + "  NoGui=" + $NoGui)
$script:AppName = 'QPx Studio'
$script:AppVersion = '1.3.1'
$script:Root = $script:AppRoot
$script:ScansDir = Join-Path $script:Root 'Scans'

# ---------------------------------------------------------------------------------------------
#  Parsing helpers (no UI, testable on their own)
# ---------------------------------------------------------------------------------------------

function ConvertFrom-DriveList([string]$Text) {
    $list = @()
    foreach ($line in ($Text -split "`n")) {
        $m = [regex]::Match($line, "^D:\s*\[\d+\]\s*'([^']+)':\s*'([^']*)'\s*'([^']*)'\s*'([^']*)'")
        if ($m.Success) {
            $list += [pscustomobject]@{
                Path     = $m.Groups[1].Value.Trim()
                Vendor   = $m.Groups[2].Value.Trim()
                Model    = ($m.Groups[3].Value -replace '\s+', ' ').Trim()
                Firmware = $m.Groups[4].Value.Trim()
            }
        }
    }
    return ,$list
}

function ConvertFrom-ColonLines([string]$Text) {
    # "Name    : value" lines into an ordered hashtable (first occurrence wins)
    $h = [ordered]@{}
    foreach ($line in ($Text -split "`n")) {
        $l = $line -replace '^(ID|IM|SM|CV):\s*', ''
        $m = [regex]::Match($l, '^\s*([A-Za-z][A-Za-z0-9 \+\-\(\)/\.#]*?)\s*:\s*(.*?)\s*$')
        if ($m.Success) {
            $k = $m.Groups[1].Value.Trim()
            if (-not $h.Contains($k)) { $h[$k] = $m.Groups[2].Value.Trim() }
        }
    }
    return $h
}

$script:ScanModes = @{
    dvd = @{
        Title   = 'DVD error scan (PI / PO)'
        Regex   = '^cur\s*:\s*(\d+)\s*\|\s*([\d.]+)\s*X\s*(\d+)\s*kB/s\s*\|\s*(-?\d+)\s+(-?\d+)\s+(-?\d+)\s*\|\s*(-?\d+)\s+(-?\d+)\s+(-?\d+)\s*\|\s*(-?\d+)'
        Fields  = @('PIE','PI8','PIF','POE','PO8','POF','UNCR')
        Summary = @('PIE','PI8','PIF','POE','PO8','POF','UNCR')
        Plot    = @(
            @{ Name='PI8';  Area='Top';    Axis='Primary';   Type='Column'; Color='#3fb950' },
            @{ Name='PIF';  Area='Top';    Axis='Secondary'; Type='Line';   Color='#f0883e' },
            @{ Name='POF';  Area='Bottom'; Axis='Primary';   Type='Column'; Color='#f85149' },
            @{ Name='Speed';Area='Bottom'; Axis='Secondary'; Type='Line';   Color='#58a6ff' }
        )
        Headline = @('PI8','PIF','POF')
    }
    cd = @{
        Title   = 'CD error scan (C1 / C2)'
        Regex   = '^cur\s*:\s*(\d+)\s*\|\s*([\d.]+)\s*X\s*(\d+)\s*kB/s\s*\|\s*(-?\d+)\s*\|\s*(-?\d+)\s+(-?\d+)\s+(-?\d+)\s*\|\s*(-?\d+)\s+(-?\d+)\s+(-?\d+)\s*\|\s*(-?\d+)'
        Fields  = @('BLER','E11','E21','E31','E12','E22','E32','UNCR')
        Summary = @('BLER','E11','E21','E31','E12','E22','E32','UNCR')
        Plot    = @(
            @{ Name='BLER'; Area='Top';    Axis='Primary';   Type='Column'; Color='#3fb950' },
            @{ Name='E22';  Area='Top';    Axis='Secondary'; Type='Line';   Color='#f0883e' },
            @{ Name='E32';  Area='Bottom'; Axis='Primary';   Type='Column'; Color='#f85149' },
            @{ Name='Speed';Area='Bottom'; Axis='Secondary'; Type='Line';   Color='#58a6ff' }
        )
        Headline = @('BLER','E22','E32')
    }
    bd = @{
        Title   = 'BD error scan (LDC / BIS)'
        Regex   = '^cur\s*:\s*(\d+)\s*\|\s*([\d.]+)\s*X\s*(\d+)\s*kB/s\s*\|\s*(-?\d+)\s+(-?\d+)\s*\|\s*(-?\d+)'
        Fields  = @('LDC','BIS','UNCR')
        Summary = @('LDC','BIS','UNCR')
        Plot    = @(
            @{ Name='LDC';  Area='Top';    Axis='Primary';   Type='Column'; Color='#3fb950' },
            @{ Name='BIS';  Area='Top';    Axis='Secondary'; Type='Line';   Color='#f0883e' },
            @{ Name='UNCR'; Area='Bottom'; Axis='Primary';   Type='Column'; Color='#f85149' },
            @{ Name='Speed';Area='Bottom'; Axis='Secondary'; Type='Line';   Color='#58a6ff' }
        )
        Headline = @('LDC','BIS','UNCR')
    }
    jb = @{
        Title   = 'Jitter and asymmetry'
        Regex   = '^cur\s*:\s*(\d+)\s*\|\s*([\d.]+)\s*X\s*(\d+)\s*kB/s\s*\|\s*(-?[\d.]+)\s*\|\s*(-?[\d.]+)\s*$'
        Fields  = @('Jitter','Asymmetry')
        Summary = @('Jitter','Asymmetry')
        Plot    = @(
            @{ Name='Jitter';    Area='Top';    Axis='Primary';   Type='Line'; Color='#3fb950' },
            @{ Name='Asymmetry'; Area='Bottom'; Axis='Primary';   Type='Line'; Color='#f0883e' },
            @{ Name='Speed';     Area='Bottom'; Axis='Secondary'; Type='Line'; Color='#58a6ff' }
        )
        Headline = @('Jitter','Asymmetry')
    }
    ft = @{
        Title   = 'Focus and tracking errors'
        Regex   = '^cur\s*:\s*(\d+)\s*\|\s*([\d.]+)\s*X\s*(\d+)\s*kB/s\s*\|\s*(-?[\d.]+)\s*\|\s*(-?[\d.]+)\s*$'
        Fields  = @('FE','TE')
        Summary = @('FE','TE')
        Plot    = @(
            @{ Name='FE';    Area='Top';    Axis='Primary';   Type='Column'; Color='#3fb950' },
            @{ Name='TE';    Area='Bottom'; Axis='Primary';   Type='Column'; Color='#f0883e' },
            @{ Name='Speed'; Area='Bottom'; Axis='Secondary'; Type='Line';   Color='#58a6ff' }
        )
        Headline = @('FE','TE')
    }
    rt = @{
        Title   = 'Read transfer rate'
        Regex   = '^lba:\s*(\d+)\s+speed:\s*([\d.]+)\s*X\s*(\d+)\s*kB/s'
        Fields  = @()
        Summary = @()
        Plot    = @(
            @{ Name='Speed'; Area='Top';    Axis='Primary'; Type='Line'; Color='#58a6ff' },
            @{ Name='KBs';   Area='Bottom'; Axis='Primary'; Type='Line'; Color='#3fb950' }
        )
        Headline = @()
    }
    ta = @{
        Title   = 'Time Analyser (pit and land timing)'
        Regex   = '^TA\s+(\d+)\s+(-?\d+)\s+(-?\d+)'
        Fields  = @()
        Summary = @()
        Plot    = @()
        Headline = @()
    }
}

function ConvertFrom-ScanLine([string]$Line, [string]$Mode) {
    $def = $script:ScanModes[$Mode]
    if (-not $def) { return $null }
    $m = [regex]::Match($Line, $def.Regex)
    if (-not $m.Success) { return $null }
    $o = @{
        LBA   = [long]$m.Groups[1].Value
        Speed = [double]::Parse($m.Groups[2].Value, [Globalization.CultureInfo]::InvariantCulture)
        KBs   = [int]$m.Groups[3].Value
    }
    for ($i = 0; $i -lt $def.Fields.Count; $i++) {
        $o[$def.Fields[$i]] = [double]::Parse($m.Groups[4 + $i].Value, [Globalization.CultureInfo]::InvariantCulture)
    }
    return $o
}

function Get-Numbers([string]$s) {
    $r = @()
    foreach ($m in [regex]::Matches($s, '-?\d+(?:\.\d+)?')) {
        $r += [double]::Parse($m.Value, [Globalization.CultureInfo]::InvariantCulture)
    }
    return ,$r
}

function ConvertFrom-ScanSummary([string]$Text, [string]$Mode) {
    $def = $script:ScanModes[$Mode]
    $res = [ordered]@{ Total = [ordered]@{}; Max = [ordered]@{}; Avg = [ordered]@{}; AvgSpeed = $null; TestTime = $null; Sectors = $null }
    $inSummary = $false
    foreach ($line in ($Text -split "`n")) {
        $l = $line.Trim()
        if ($l -match '^Test summary') { $inSummary = $true; continue }
        if ($l -match '^Test time:\s*([\d.]+)s') { $res.TestTime = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture) }
        if ($l -match '^avg speed:\s*([\d.]+)\s*X') { $res.AvgSpeed = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture) }
        if ($l -match '^(\d+) sectors tested') { $res.Sectors = [long]$Matches[1] }
        if (-not $inSummary) { continue }
        foreach ($kind in @(@('tot','Total'), @('max','Max'), @('avg','Avg'))) {
            if ($l -match ('^' + $kind[0] + '\s*:\s*(.*)$')) {
                $nums = Get-Numbers $Matches[1]
                for ($i = 0; $i -lt [Math]::Min($nums.Count, $def.Summary.Count); $i++) {
                    $res[$kind[1]][$def.Summary[$i]] = $nums[$i]
                }
            }
        }
    }
    return $res
}

function Get-ScanVerdict($Summary, [string]$Mode) {
    $t = $Summary.Total; $x = $Summary.Max
    switch ($Mode) {
        'dvd' {
            if (($t['POF'] -gt 0) -or ($t['UNCR'] -gt 0)) { return @('FAIL', 'Uncorrectable blocks found (POF or UNCR above 0). Players may freeze or skip.') }
            $notes = @()
            if ($x['PI8'] -gt 280) { $notes += "PI8 max $($x['PI8']) is over the 280 limit" }
            if ($x['PIF'] -gt 4)   { $notes += "PIF max $($x['PIF']) is over 4" }
            if ($notes.Count) { return @('MARGINAL', ('Readable everywhere, but ' + ($notes -join ' and ') + '.')) }
            return @('PASS', 'Clean burn. POF 0, PI8 and PIF within limits.')
        }
        'cd' {
            if (($t['E32'] -gt 0) -or ($t['UNCR'] -gt 0)) { return @('FAIL', 'Uncorrectable C2 errors (E32 or UNCR above 0).') }
            $notes = @()
            if ($x['BLER'] -gt 220) { $notes += "BLER max $($x['BLER']) is over the 220 limit" }
            if ($t['E22'] -gt 0)    { $notes += "E22 total $($t['E22']) is above 0" }
            if ($notes.Count) { return @('MARGINAL', ('Readable, but ' + ($notes -join ' and ') + '.')) }
            return @('PASS', 'Clean burn. No C2 errors and BLER within limits.')
        }
        'bd' {
            if ($t['UNCR'] -gt 0) { return @('FAIL', 'Uncorrectable blocks found (UNCR above 0).') }
            return @('PASS', 'No uncorrectable blocks.')
        }
        default { return @('INFO', 'No pass or fail rule for this test. Compare the graph between discs.') }
    }
}

function ConvertTo-SafeName([string]$s) {
    $s = ($s -replace '[\\/:\*\?"<>\|]', ' ').Trim()
    if (-not $s) { $s = 'Disc' }
    if ($s.Length -gt 60) { $s = $s.Substring(0, 60).Trim() }
    return $s
}

if ($NoGui) { return }

# ---------------------------------------------------------------------------------------------
#  Elevation (qscan and cdvdcontrol need administrator rights to talk to the drive)
# ---------------------------------------------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-StudioLog 'Not running as administrator, asking Windows to relaunch elevated.'
    $env:QPX_STUDIO_ROOT = $script:AppRoot
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$PSCommandPath`"")
    return
}

Write-StudioLog 'Running as administrator.'

# Programs running as administrator do not see the user's mapped network drives (U: etc).
# Reconnect every mapped drive from the user's profile so ISOs on U: and the LiteLayer script work.
try {
    foreach ($k in (Get-ChildItem 'HKCU:\Network' -ErrorAction SilentlyContinue)) {
        $letter = $k.PSChildName.ToUpper()
        $remote = (Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue).RemotePath
        if ($remote -and -not (Test-Path "$($letter):\")) {
            $o = cmd.exe /c "net use $($letter): `"$remote`" /persistent:no 2>&1"
            Write-StudioLog ("Reconnected {0}: to {1}: {2}" -f $letter, $remote, (($o | Out-String).Trim() -replace '\s+', ' '))
        }
    }
} catch { Write-StudioLog ('Drive reconnect failed: ' + $_.Exception.Message) }

# LiteLayer functions (prepare DVDStyler projects, check ISO layer breaks) for the DVD Pipeline tab
$script:LiteLayerPath = 'U:\4k\LiteLayer\LiteLayer.ps1'
$script:LiteLayerLoaded = $false
if (Test-Path -LiteralPath $script:LiteLayerPath) {
    try { . $script:LiteLayerPath -SelfTest; $script:LiteLayerLoaded = $true; Write-StudioLog 'LiteLayer functions loaded.' }
    catch { Write-StudioLog ('LiteLayer load failed: ' + $_.Exception.Message) }
} else { Write-StudioLog "LiteLayer not found at $($script:LiteLayerPath)" }
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms.DataVisualization
[System.Windows.Forms.Application]::EnableVisualStyles()

foreach ($exe in @('cdvdcontrol.exe', 'qscan.exe')) {
    if (-not (Test-Path (Join-Path $script:Root $exe))) {
        [System.Windows.Forms.MessageBox]::Show("$exe was not found next to QPxStudio.ps1.`nKeep this script in your QPxTool folder.", $script:AppName, 'OK', 'Error') | Out-Null
        return
    }
}
if (-not (Test-Path $script:ScansDir)) { New-Item -ItemType Directory -Path $script:ScansDir | Out-Null }

# ---------------------------------------------------------------------------------------------
#  Theme
# ---------------------------------------------------------------------------------------------
$C = @{
    Bg      = [Drawing.ColorTranslator]::FromHtml('#0d1117')
    Panel   = [Drawing.ColorTranslator]::FromHtml('#161b22')
    Panel2  = [Drawing.ColorTranslator]::FromHtml('#1f2630')
    Border  = [Drawing.ColorTranslator]::FromHtml('#30363d')
    Text    = [Drawing.ColorTranslator]::FromHtml('#e6edf3')
    Dim     = [Drawing.ColorTranslator]::FromHtml('#8b949e')
    Accent  = [Drawing.ColorTranslator]::FromHtml('#58a6ff')
    Good    = [Drawing.ColorTranslator]::FromHtml('#3fb950')
    Warn    = [Drawing.ColorTranslator]::FromHtml('#d29922')
    Bad     = [Drawing.ColorTranslator]::FromHtml('#f85149')
}
$FontUI    = New-Object Drawing.Font('Segoe UI', 9.5)
$FontBold  = New-Object Drawing.Font('Segoe UI Semibold', 10)
$FontBig   = New-Object Drawing.Font('Segoe UI Semibold', 16)
$FontHuge  = New-Object Drawing.Font('Segoe UI', 26, [Drawing.FontStyle]::Bold)
$FontMono  = New-Object Drawing.Font('Consolas', 9.5)

function New-Btn([string]$Text, [int]$W = 120, [string]$Kind = 'normal') {
    $b = New-Object Windows.Forms.Button
    $b.Text = $Text; $b.Width = $W; $b.Height = 32
    $b.FlatStyle = 'Flat'; $b.Font = $FontUI; $b.Cursor = 'Hand'
    $b.ForeColor = $C.Text
    switch ($Kind) {
        'primary' { $b.BackColor = [Drawing.ColorTranslator]::FromHtml('#238636'); $b.FlatAppearance.BorderColor = $C.Good }
        'danger'  { $b.BackColor = [Drawing.ColorTranslator]::FromHtml('#6e1b1b'); $b.FlatAppearance.BorderColor = $C.Bad }
        default   { $b.BackColor = $C.Panel2; $b.FlatAppearance.BorderColor = $C.Border }
    }
    $b.Margin = New-Object Windows.Forms.Padding(4)
    return $b
}
function New-Lbl([string]$Text, $Font = $null, $Color = $null) {
    $l = New-Object Windows.Forms.Label
    $l.Text = $Text; $l.AutoSize = $true
    $l.Font = $(if ($Font) { $Font } else { $FontUI })
    $l.ForeColor = $(if ($Color) { $Color } else { $C.Text })
    $l.Margin = New-Object Windows.Forms.Padding(4, 8, 4, 4)
    return $l
}
function New-Combo([string[]]$Items, [int]$W = 140) {
    $cb = New-Object Windows.Forms.ComboBox
    $cb.DropDownStyle = 'DropDownList'; $cb.Width = $W; $cb.Font = $FontUI
    $cb.BackColor = $C.Panel2; $cb.ForeColor = $C.Text; $cb.FlatStyle = 'Flat'
    foreach ($i in $Items) { [void]$cb.Items.Add($i) }
    if ($cb.Items.Count) { $cb.SelectedIndex = 0 }
    $cb.Margin = New-Object Windows.Forms.Padding(4)
    return $cb
}
function New-Text([int]$W = 200) {
    $t = New-Object Windows.Forms.TextBox
    $t.Width = $W; $t.Font = $FontUI; $t.BackColor = $C.Panel2; $t.ForeColor = $C.Text; $t.BorderStyle = 'FixedSingle'
    $t.Margin = New-Object Windows.Forms.Padding(4)
    return $t
}
function New-Flow {
    $f = New-Object Windows.Forms.FlowLayoutPanel
    $f.Dock = 'Top'; $f.AutoSize = $true; $f.WrapContents = $true; $f.BackColor = $C.Panel
    $f.Padding = New-Object Windows.Forms.Padding(8)
    return $f
}
function New-Mono {
    $t = New-Object Windows.Forms.TextBox
    $t.Multiline = $true; $t.ReadOnly = $true; $t.ScrollBars = 'Both'; $t.WordWrap = $false
    $t.Font = $FontMono; $t.BackColor = $C.Bg; $t.ForeColor = $C.Text; $t.BorderStyle = 'None'
    $t.Dock = 'Fill'
    return $t
}

# ---------------------------------------------------------------------------------------------
#  Running the QPxTool programs
# ---------------------------------------------------------------------------------------------
function Invoke-Qpx([string]$Exe, [string[]]$ArgList, [int]$TimeoutSec = 90) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $script:Root $Exe
    $psi.Arguments = (($ArgList | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' ')
    $psi.WorkingDirectory = $script:Root
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync()
    $e = $p.StandardError.ReadToEndAsync()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not $p.HasExited) {
        [Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 40
        if ($sw.Elapsed.TotalSeconds -gt $TimeoutSec) { try { $p.Kill() } catch {} ; break }
    }
    $p.WaitForExit()
    $text = $o.Result + $e.Result
    return ($text -replace "`r`n", "`n" -replace "`r", "`n")
}

function Set-Status([string]$Text, $Color = $null) {
    $script:StatusLabel.Text = $Text
    $script:StatusLabel.ForeColor = $(if ($Color) { $Color } else { $C.Dim })
    [Windows.Forms.Application]::DoEvents()
}

function Get-SelectedDrive {
    if ($script:DriveCombo.SelectedIndex -lt 0) { return $null }
    return $script:Drives[$script:DriveCombo.SelectedIndex]
}

function Send-Notify([string]$Title, [string]$Text, [string]$Kind = 'info') {
    try {
        if ($script:NotifySound.Checked) {
            switch ($Kind) { 'bad' { [Media.SystemSounds]::Hand.Play() } 'warn' { [Media.SystemSounds]::Exclamation.Play() } default { [Media.SystemSounds]::Asterisk.Play() } }
        }
        if ($script:NotifyToast.Checked -and $script:Tray) {
            $icon = switch ($Kind) { 'bad' { 'Error' } 'warn' { 'Warning' } default { 'Info' } }
            $script:Tray.ShowBalloonTip(15000, $Title, $Text, $icon)
        }
    } catch { Write-StudioLog ("Notify failed: " + $_.Exception.Message) }
}

function Get-VerdictKind([string]$v) { switch ($v) { 'PASS' { 'info' } 'MARGINAL' { 'warn' } 'FAIL' { 'bad' } 'ERROR' { 'bad' } default { 'info' } } }

# ---------------------------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------------------------
$form = New-Object Windows.Forms.Form
$form.Text = "$($script:AppName) $($script:AppVersion)  |  QPxTool front end"
$form.Size = New-Object Drawing.Size(1280, 860)
$form.MinimumSize = New-Object Drawing.Size(1050, 700)
$form.StartPosition = 'CenterScreen'
$form.BackColor = $C.Bg
$form.ForeColor = $C.Text
$form.Font = $FontUI

# Header
$header = New-Object Windows.Forms.FlowLayoutPanel
$header.Dock = 'Top'; $header.Height = 56; $header.BackColor = $C.Panel; $header.WrapContents = $false
$header.Padding = New-Object Windows.Forms.Padding(10, 10, 10, 6)
$title = New-Lbl 'QPx Studio' $FontBig $C.Accent
$title.Margin = New-Object Windows.Forms.Padding(0, 2, 18, 0)
$script:DriveCombo = New-Combo @() 380
$btnRefresh = New-Btn 'Rescan drives' 120
$btnEject = New-Btn 'Eject' 80
$btnLoad = New-Btn 'Close tray' 95
$script:NotifyToast = New-Object Windows.Forms.CheckBox
$script:NotifyToast.Text = 'Notify'; $script:NotifyToast.Checked = $true; $script:NotifyToast.AutoSize = $true; $script:NotifyToast.ForeColor = $C.Text
$script:NotifyToast.Margin = New-Object Windows.Forms.Padding(18, 9, 4, 4)
$script:NotifySound = New-Object Windows.Forms.CheckBox
$script:NotifySound.Text = 'Sound'; $script:NotifySound.Checked = $true; $script:NotifySound.AutoSize = $true; $script:NotifySound.ForeColor = $C.Text
$script:NotifySound.Margin = New-Object Windows.Forms.Padding(4, 9, 4, 4)
$header.Controls.AddRange(@($title, (New-Lbl 'Drive'), $script:DriveCombo, $btnRefresh, $btnEject, $btnLoad, $script:NotifyToast, $script:NotifySound))
$script:Tray = New-Object Windows.Forms.NotifyIcon
$script:Tray.Icon = [Drawing.SystemIcons]::Information
$script:Tray.Text = 'QPx Studio'
$script:Tray.Visible = $true

# Status bar
$statusStrip = New-Object Windows.Forms.StatusStrip
$statusStrip.BackColor = $C.Panel
$script:StatusLabel = New-Object Windows.Forms.ToolStripStatusLabel
$script:StatusLabel.ForeColor = $C.Dim
$statusStrip.Items.Add($script:StatusLabel) | Out-Null

# Tabs
$tabs = New-Object Windows.Forms.TabControl
$tabs.Size = New-Object Drawing.Size(1260, 760)
$tabs.Dock = 'Fill'; $tabs.Font = $FontBold; $tabs.Padding = New-Object Drawing.Point(18, 6)
function New-Tab([string]$Name) {
    $t = New-Object Windows.Forms.TabPage
    $t.Text = $Name; $t.BackColor = $C.Bg; $t.ForeColor = $C.Text; $t.Font = $FontUI
    $t.Padding = New-Object Windows.Forms.Padding(8)
    $tabs.TabPages.Add($t) | Out-Null
    return $t
}
$tabDrive = New-Tab 'Drive'
$tabSettings = New-Tab 'Settings'
$tabScan = New-Tab 'Scan'
$tabHistory = New-Tab 'History'
$tabBurn = New-Tab 'Burn'
$tabPipe = New-Tab 'DVD Pipeline'
$tabLibrary = New-Tab 'Library'
$tabRip = New-Tab 'Rip'

$form.Controls.Add($tabs)
$form.Controls.Add($header)
$form.Controls.Add($statusStrip)

# ---------------------------------------------------------------------------------------------
#  DRIVE tab
# ---------------------------------------------------------------------------------------------
$driveTop = New-Object Windows.Forms.TableLayoutPanel
$driveTop.Dock = 'Top'; $driveTop.Height = 150; $driveTop.BackColor = $C.Panel
$driveTop.ColumnCount = 4; $driveTop.RowCount = 1
for ($i = 0; $i -lt 4; $i++) { [void]$driveTop.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 25))) }
$script:DriveCards = @{}
foreach ($card in @(@('model', 'Drive'), @('fw', 'Firmware'), @('life', 'Discs loaded'), @('time', 'Hours used'))) {
    $p = New-Object Windows.Forms.Panel
    $p.Dock = 'Fill'; $p.Margin = New-Object Windows.Forms.Padding(10); $p.BackColor = $C.Panel2
    $cap = New-Lbl $card[1] $FontUI $C.Dim; $cap.Location = New-Object Drawing.Point(12, 10)
    $val = New-Lbl '...' $FontBig $C.Text; $val.Location = New-Object Drawing.Point(12, 40)
    $sub = New-Lbl '' $FontUI $C.Dim; $sub.Location = New-Object Drawing.Point(12, 84)
    $p.Controls.AddRange(@($cap, $val, $sub))
    $driveTop.Controls.Add($p)
    $script:DriveCards[$card[0]] = @{ Value = $val; Sub = $sub }
}
$driveBtns = New-Flow
$btnDriveInfo = New-Btn 'Read drive info' 140 'primary'
$btnFeatures = New-Btn 'Supported features' 150
$btnMedia = New-Btn 'Inserted disc info' 150
$btnSpeeds = New-Btn 'Disc speeds' 120
$driveBtns.Controls.AddRange(@($btnDriveInfo, $btnFeatures, $btnMedia, $btnSpeeds))
$script:DriveOut = New-Mono
$tabDrive.Controls.Add($script:DriveOut)
$tabDrive.Controls.Add($driveBtns)
$tabDrive.Controls.Add($driveTop)

function Update-DriveInfo {
    $d = Get-SelectedDrive
    if (-not $d) { return }
    Set-Status "Reading $($d.Model) on $($d.Path)..."
    $sup = Invoke-Qpx 'cdvdcontrol.exe' @('-d', $d.Path, '-s')
    $script:DriveOut.Text = ($sup -replace "`n", "`r`n")
    $script:DriveCards.model.Value.Text = $d.Model
    $script:DriveCards.model.Sub.Text = "$($d.Vendor)  on  $($d.Path)"
    $script:DriveCards.fw.Value.Text = $d.Firmware
    $tla = [regex]::Match($sup, 'TLA#(\d+)')
    $script:DriveCards.fw.Sub.Text = $(if ($tla.Success) { "TLA# $($tla.Groups[1].Value)" } else { '' })
    $dl = [regex]::Match($sup, 'Discs loaded:\s*(\d+)')
    $script:DriveCards.life.Value.Text = $(if ($dl.Success) { $dl.Groups[1].Value } else { 'n/a' })
    $times = [ordered]@{}
    foreach ($k in @('CD Rd', 'CD Wr', 'DVD Rd', 'DVD Wr')) {
        $m = [regex]::Match($sup, [regex]::Escape($k) + '\s*:\s*(\d+):(\d+):(\d+)')
        if ($m.Success) { $times[$k] = [int]$m.Groups[1].Value + ([int]$m.Groups[2].Value / 60.0) }
    }
    if ($times.Count) {
        $sum = ($times.Values | Measure-Object -Sum).Sum
        $script:DriveCards.time.Value.Text = ('{0:N1} h' -f $sum)
        $script:DriveCards.time.Sub.Text = (($times.Keys | ForEach-Object { '{0} {1:N1}h' -f $_, $times[$_] }) -join '   ')
    } else {
        $script:DriveCards.time.Value.Text = 'n/a'
        $script:DriveCards.time.Sub.Text = 'Not reported by this drive'
    }
    $script:IsPlextor = ($d.Vendor -match 'PLEXTOR')
    Set-Status "Ready. $($d.Vendor) $($d.Model) firmware $($d.Firmware)" $C.Good
}

$btnDriveInfo.Add_Click({ Update-DriveInfo })
$btnFeatures.Add_Click({
    $d = Get-SelectedDrive; if (-not $d) { return }
    Set-Status 'Reading drive features...'
    $script:DriveOut.Text = ((Invoke-Qpx 'qscan.exe' @('-d', $d.Path, '-i')) -replace "`n", "`r`n")
    Set-Status 'Done.'
})
$btnMedia.Add_Click({
    $d = Get-SelectedDrive; if (-not $d) { return }
    Set-Status 'Reading inserted disc...'
    $script:DriveOut.Text = ((Invoke-Qpx 'qscan.exe' @('-d', $d.Path, '-m')) -replace "`n", "`r`n")
    Set-Status 'Done.'
})
$btnSpeeds.Add_Click({
    $d = Get-SelectedDrive; if (-not $d) { return }
    Set-Status 'Detecting read and write speeds for the inserted disc...'
    $script:DriveOut.Text = ((Invoke-Qpx 'qscan.exe' @('-d', $d.Path, '-S')) -replace "`n", "`r`n")
    Set-Status 'Done.'
})

# ---------------------------------------------------------------------------------------------
#  SETTINGS tab
# ---------------------------------------------------------------------------------------------
$setGrid = New-Object Windows.Forms.TableLayoutPanel
$setGrid.Dock = 'Top'; $setGrid.AutoSize = $true; $setGrid.BackColor = $C.Panel
$setGrid.Padding = New-Object Windows.Forms.Padding(14)
$setGrid.ColumnCount = 3
[void]$setGrid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 230)))
[void]$setGrid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 170)))
[void]$setGrid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))

# Key = label in "cdvdcontrol -c" output, Arg = cdvdcontrol option, Choices = values
$script:SettingDefs = @(
    @{ Key = 'PoweRec state';        Label = 'PoweRec';               Arg = '--powerec';        Choices = @('ON', 'OFF');  Help = 'Checks burn quality and lowers speed if the disc cannot keep up. Keep ON.' },
    @{ Key = 'AutoStrategy mode';    Label = 'AutoStrategy';          Arg = '--as-mode';        Choices = @('AUTO', 'ON', 'FORCED', 'OFF'); Help = 'Picks write settings per blank disc brand. AUTO uses the built in database first.' },
    @{ Key = 'DVD+R bitsetting';     Label = 'DVD+R bitsetting';      Arg = '--bitset+r';       Choices = @('ON', 'OFF');  Help = 'Marks single layer DVD+R burns as DVD-ROM so more players accept them.' },
    @{ Key = 'DVD+R DL bitsetting';  Label = 'DVD+R DL bitsetting';   Arg = '--bitset+rdl';     Choices = @('ON', 'OFF');  Help = 'Same for dual layer DVD+R.' },
    @{ Key = 'SpeedRead state';      Label = 'SpeedRead';             Arg = '--spdread';        Choices = @('OFF', 'ON');  Help = 'Removes the video DVD read speed cap. Faster ripping, louder drive.' },
    @{ Key = 'GigaRec state';        Label = 'GigaRec (CD)';          Arg = '--gigarec';        Choices = @('OFF', '0.6', '0.7', '0.8', '0.9', '1.1', '1.2', '1.3', '1.4'); Help = 'Changes CD capacity. Other drives often cannot read GigaRec discs. Keep OFF.' },
    @{ Key = 'VariRec CD state';     Label = 'VariRec (CD laser power)'; Arg = '--varirec-cd';  Choices = @('OFF', '+4', '+3', '+2', '+1', '0', '-1', '-2', '-3', '-4'); Help = 'Tweaks laser power on audio CD burns. Keep OFF unless experimenting.' },
    @{ Key = 'Hide-CDR state';       Label = 'Hide CD-R';             Arg = '--hcdr';           Choices = @('OFF', 'ON');  Help = 'Makes CD-R look like pressed CDs to fussy software.' },
    @{ Key = 'SingleSession state';  Label = 'Single session';        Arg = '--sss';            Choices = @('OFF', 'ON');  Help = 'Shows only the first session of multisession discs.' },
    @{ Key = 'DVD+R(W) testwrite';   Label = 'DVD+R testwrite';       Arg = '--dvd+testwrite';  Choices = @('OFF', 'ON');  Help = 'Allows simulated burns on DVD+R and +RW.' }
)
$script:SettingCombos = @{}
$script:SettingCurrent = @{}
$script:SettingAvail = @{}
foreach ($s in $script:SettingDefs) {
    $lbl = New-Lbl $s.Label $FontBold
    $cb = New-Combo $s.Choices 150
    $help = New-Lbl $s.Help $FontUI $C.Dim
    $setGrid.Controls.AddRange(@($lbl, $cb, $help))
    $script:SettingCombos[$s.Key] = $cb
}
$silLbl = New-Lbl 'Silent mode' $FontBold
$script:SilentValue = New-Lbl 'locked OFF' $FontBold $C.Good
$silHelp = New-Lbl 'Known to be buggy on these drives and can lock CD reading at 8x for good. Studio never turns it on.' $FontUI $C.Warn
$setGrid.Controls.AddRange(@($silLbl, $script:SilentValue, $silHelp))

$setBtns = New-Flow
$btnReadSet = New-Btn 'Read current settings' 170 'primary'
$btnApplySet = New-Btn 'Apply changes' 130 'primary'
$btnPresetMike = New-Btn "Preset: Mike's DVD burning" 210
$btnPresetRip = New-Btn 'Preset: ripping' 130
$btnPresetFactory = New-Btn 'Preset: factory' 130
$btnSilentOff = New-Btn 'Force silent mode OFF' 170 'danger'
$setBtns.Controls.AddRange(@($btnReadSet, $btnApplySet, $btnPresetMike, $btnPresetRip, $btnPresetFactory, $btnSilentOff))

$asBtns = New-Flow
$asBtns.Controls.Add((New-Lbl 'AutoStrategy database:' $FontBold))
$btnAsList = New-Btn 'List strategies' 130
$btnAsQuick = New-Btn 'Create for this disc (quick)' 210
$btnAsFull = New-Btn 'Create for this disc (full)' 200
$btnMqck = New-Btn 'Media Quality Check' 170
$asBtns.Controls.AddRange(@($btnAsList, $btnAsQuick, $btnAsFull, $btnMqck))

$script:SetOut = New-Mono
$tabSettings.Controls.Add($script:SetOut)
$tabSettings.Controls.Add($asBtns)
$tabSettings.Controls.Add($setBtns)
$tabSettings.Controls.Add($setGrid)
$script:SetBanner = New-Object Windows.Forms.Label
$script:SetBanner.Dock = 'Top'; $script:SetBanner.Height = 34; $script:SetBanner.TextAlign = 'MiddleLeft'
$script:SetBanner.BackColor = [Drawing.ColorTranslator]::FromHtml('#3d2e00'); $script:SetBanner.ForeColor = [Drawing.ColorTranslator]::FromHtml('#f2cc60')
$script:SetBanner.Font = $FontBold; $script:SetBanner.Padding = New-Object Windows.Forms.Padding(10, 0, 0, 0); $script:SetBanner.Visible = $false
$tabSettings.Controls.Add($script:SetBanner)

function Read-PlextorSettings {
    $d = Get-SelectedDrive; if (-not $d) { return }
    Set-Status 'Reading current Plextor settings...'
    $txt = Invoke-Qpx 'cdvdcontrol.exe' @('-d', $d.Path, '-c')
    $script:SetOut.Text = ($txt -replace "`n", "`r`n")
    $kv = ConvertFrom-ColonLines $txt
    foreach ($s in $script:SettingDefs) {
        $cb = $script:SettingCombos[$s.Key]
        $raw = $kv[$s.Key]
        if ($null -eq $raw) { $script:SettingAvail[$s.Key] = $false; continue }
        $script:SettingAvail[$s.Key] = $true
        $val = ($raw -split '\s')[0].ToUpper()
        $idx = $cb.Items.IndexOf($val)
        if ($idx -lt 0 -and $val -match '^\d') { $idx = $cb.Items.IndexOf($val) }
        if ($idx -ge 0) { $cb.SelectedIndex = $idx }
        $script:SettingCurrent[$s.Key] = $cb.SelectedItem
    }
    $sil = $kv['Silent mode']
    if ($sil -and $sil -match 'ON') {
        $script:SilentValue.Text = 'ON (turn it off!)'; $script:SilentValue.ForeColor = $C.Bad
    } else {
        $script:SilentValue.Text = 'OFF (locked)'; $script:SilentValue.ForeColor = $C.Good
    }
    Set-Status 'Settings loaded.' $C.Good
}

function Set-Preset([hashtable]$Values) {
    foreach ($k in $Values.Keys) {
        $cb = $script:SettingCombos[$k]
        if ($cb -and $script:SettingAvail[$k] -ne $false) { $i = $cb.Items.IndexOf($Values[$k]); if ($i -ge 0) { $cb.SelectedIndex = $i } }
    }
    Set-Status 'Preset loaded into the form. Click Apply changes to send it to the drive.' $C.Warn
}

$btnReadSet.Add_Click({ Read-PlextorSettings })
$btnApplySet.Add_Click({
    $d = Get-SelectedDrive; if (-not $d) { return }
    $argList = @('-d', $d.Path)
    $changes = @()
    foreach ($s in $script:SettingDefs) {
        $cb = $script:SettingCombos[$s.Key]
        if ($script:SettingAvail[$s.Key] -eq $false) { continue }
        $new = [string]$cb.SelectedItem
        if ($script:SettingCurrent[$s.Key] -ne $new) {
            $argList += $s.Arg
            $argList += $new.ToLower()
            $changes += "$($s.Label) = $new"
        }
    }
    if (-not $changes.Count) { Set-Status 'Nothing changed.'; return }
    Set-Status ('Applying: ' + ($changes -join ', '))
    $out = Invoke-Qpx 'cdvdcontrol.exe' $argList
    $script:SetOut.Text = ($out -replace "`n", "`r`n")
    Read-PlextorSettings
})
$btnPresetMike.Add_Click({ Set-Preset @{ 'PoweRec state' = 'ON'; 'AutoStrategy mode' = 'AUTO'; 'DVD+R bitsetting' = 'ON'; 'DVD+R DL bitsetting' = 'ON'; 'SpeedRead state' = 'OFF'; 'GigaRec state' = 'OFF'; 'VariRec CD state' = 'OFF'; 'Hide-CDR state' = 'OFF'; 'SingleSession state' = 'OFF'; 'DVD+R(W) testwrite' = 'OFF' } })
$btnPresetRip.Add_Click({ Set-Preset @{ 'SpeedRead state' = 'ON'; 'Hide-CDR state' = 'OFF'; 'SingleSession state' = 'OFF' } })
$btnPresetFactory.Add_Click({ Set-Preset @{ 'PoweRec state' = 'ON'; 'AutoStrategy mode' = 'AUTO'; 'DVD+R bitsetting' = 'OFF'; 'DVD+R DL bitsetting' = 'OFF'; 'SpeedRead state' = 'OFF'; 'GigaRec state' = 'OFF'; 'VariRec CD state' = 'OFF'; 'Hide-CDR state' = 'OFF'; 'SingleSession state' = 'OFF'; 'DVD+R(W) testwrite' = 'OFF' } })
$btnSilentOff.Add_Click({
    $d = Get-SelectedDrive; if (-not $d) { return }
    $script:SetOut.Text = ((Invoke-Qpx 'cdvdcontrol.exe' @('-d', $d.Path, '--silent', 'off')) -replace "`n", "`r`n")
    Read-PlextorSettings
})
$btnAsList.Add_Click({
    $d = Get-SelectedDrive; if (-not $d) { return }
    $script:SetOut.Text = ((Invoke-Qpx 'cdvdcontrol.exe' @('-d', $d.Path, '--as-list')) -replace "`n", "`r`n")
})
$btnAsQuick.Tag = 'q'
$btnAsFull.Tag = 'f'
foreach ($asBtn in @($btnAsQuick, $btnAsFull)) {
    $asBtn.Add_Click({
        param($sender, $e)
        $mode = [string]$sender.Tag
        $d = Get-SelectedDrive; if (-not $d) { return }
        $r = [Windows.Forms.MessageBox]::Show("Create a new AutoStrategy for the blank disc in the drive?`nThe drive test writes to the disc's calibration area. A full run takes a few minutes.", $script:AppName, 'YesNo', 'Question')
        if ($r -ne 'Yes') { return }
        Set-Status 'Creating AutoStrategy... the drive will be busy for a while.'
        $script:SetOut.Text = ((Invoke-Qpx 'cdvdcontrol.exe' @('-d', $d.Path, '--as-create', $mode, 'a') 900) -replace "`n", "`r`n")
        Set-Status 'AutoStrategy finished.' $C.Good
    })
}
$btnMqck.Add_Click({
    $d = Get-SelectedDrive; if (-not $d) { return }
    Set-Status 'Running Media Quality Check on the inserted blank disc...'
    $script:SetOut.Text = ((Invoke-Qpx 'cdvdcontrol.exe' @('-d', $d.Path, '--mqck', 'quick') 600) -replace "`n", "`r`n")
    Set-Status 'Media Quality Check finished.' $C.Good
})

# ---------------------------------------------------------------------------------------------
#  SCAN tab
# ---------------------------------------------------------------------------------------------
$scanTop = New-Flow
$script:ScanTest = New-Combo @('Error scan (PI/PO, C1/C2, LDC/BIS)', 'Jitter and asymmetry', 'Focus and tracking', 'Read transfer rate', 'Time Analyser (pit and land timing)') 270
$script:ScanSpeed = New-Combo @('8', '4', '6', '12', '16', '2', 'Max') 70
$script:ScanLabel = New-Text 260
$script:ScanBurnSpeed = New-Combo @('unknown', '2.4x', '4x', '6x', '8x', '10x', '12x', '16x', '24x', '48x') 90
$btnScanStart = New-Btn 'Start scan' 120 'primary'
$btnScanStop = New-Btn 'Stop' 80 'danger'
$btnScanStop.Enabled = $false
$btnCross = New-Btn 'Cross check on both drives' 200
$scanTop.Controls.AddRange(@((New-Lbl 'Test'), $script:ScanTest, (New-Lbl 'Scan speed'), $script:ScanSpeed, (New-Lbl 'Disc name'), $script:ScanLabel, (New-Lbl 'Burned at'), $script:ScanBurnSpeed, $btnScanStart, $btnScanStop, $btnCross))

$scanInfo = New-Object Windows.Forms.TableLayoutPanel
$scanInfo.Dock = 'Right'; $scanInfo.Width = 300; $scanInfo.BackColor = $C.Panel
$scanInfo.Padding = New-Object Windows.Forms.Padding(12)
$scanInfo.ColumnCount = 1; $scanInfo.RowCount = 4
$script:VerdictLabel = New-Lbl 'READY' $FontHuge $C.Dim
$script:VerdictText = New-Lbl 'Insert a burned disc and press Start scan.' $FontUI $C.Dim
$script:VerdictText.MaximumSize = New-Object Drawing.Size(270, 0)
$script:ScanStats = New-Lbl '' $FontMono $C.Text
$script:ScanDisc = New-Lbl '' $FontUI $C.Dim
$script:ScanDisc.MaximumSize = New-Object Drawing.Size(270, 0)
$script:ScanProgress = New-Object Windows.Forms.ProgressBar
$script:ScanProgress.Width = 270; $script:ScanProgress.Height = 14
$scanInfo.Controls.AddRange(@($script:VerdictLabel, $script:VerdictText, $script:ScanProgress, $script:ScanDisc, $script:ScanStats))

function New-ScanChart {
    $ch = New-Object Windows.Forms.DataVisualization.Charting.Chart
    $ch.Size = New-Object Drawing.Size(900, 500)
    $ch.MinimumSize = New-Object Drawing.Size(200, 150)
    $ch.Dock = 'Fill'; $ch.BackColor = $C.Bg
    foreach ($n in @('Top', 'Bottom')) {
        $a = New-Object Windows.Forms.DataVisualization.Charting.ChartArea($n)
        $a.BackColor = $C.Panel
        foreach ($ax in @($a.AxisX, $a.AxisY, $a.AxisY2)) {
            $ax.LabelStyle.ForeColor = $C.Dim
            $ax.LineColor = $C.Border
            $ax.MajorGrid.LineColor = $C.Border
            $ax.TitleForeColor = $C.Dim
        }
        $a.AxisY2.MajorGrid.Enabled = $false
        $a.AxisX.Title = 'Position (GB)'
        $a.AxisX.Minimum = 0
        $a.AxisX.LabelStyle.Format = '0.0'
        $ch.ChartAreas.Add($a)
    }
    $lg = New-Object Windows.Forms.DataVisualization.Charting.Legend
    $lg.BackColor = $C.Bg; $lg.ForeColor = $C.Text; $lg.Docking = 'Top'
    $ch.Legends.Add($lg)
    return $ch
}
$script:ScanChart = New-ScanChart
$scanLog = New-Mono
$scanLog.Dock = 'Bottom'; $scanLog.Height = 90
$script:ScanLog = $scanLog

$tabScan.Controls.Add($script:ScanChart)
$tabScan.Controls.Add($scanLog)
$tabScan.Controls.Add($scanInfo)
$tabScan.Controls.Add($scanTop)

$script:Scan = $null
$script:LineQueue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$script:ScanTimer = New-Object Windows.Forms.Timer
$script:ScanTimer.Interval = 250

function Add-ScanLog([string]$t) {
    $script:ScanLog.AppendText($t + "`r`n")
}

function Initialize-ScanChart([string]$Mode, [long]$TotalSectors) {
    $def = $script:ScanModes[$Mode]
    $ch = $script:ScanChart
    $ch.Series.Clear()
    $bins = 1200
    $binSize = [Math]::Max(16, [Math]::Ceiling($TotalSectors / $bins))
    $bins = [int][Math]::Ceiling($TotalSectors / $binSize)
    $script:Scan.BinSize = $binSize
    $script:Scan.Bins = $bins
    $script:Scan.BinData = @{}
    $gbPerBin = $binSize * 2048 / 1e9
    $maxGb = $TotalSectors * 2048 / 1e9
    foreach ($a in $ch.ChartAreas) { $a.AxisX.Maximum = [Math]::Ceiling($maxGb * 10) / 10; $a.AxisY.Minimum = 0; $a.AxisY2.Minimum = 0 }
    foreach ($p in $def.Plot) {
        $s = New-Object Windows.Forms.DataVisualization.Charting.Series($p.Name)
        $s.ChartArea = $p.Area
        $s.ChartType = $p.Type
        $s.Color = [Drawing.ColorTranslator]::FromHtml($p.Color)
        $s.YAxisType = $p.Axis
        if ($p.Type -eq 'Line') { $s.BorderWidth = 2 }
        if ($p.Type -eq 'Column') { $s['PointWidth'] = '1' }
        $arr = New-Object 'double[]' $bins
        for ($i = 0; $i -lt $bins; $i++) {
            $arr[$i] = [double]::NaN
            $pt = New-Object Windows.Forms.DataVisualization.Charting.DataPoint(($i * $gbPerBin), 0)
            $pt.IsEmpty = $true
            [void]$s.Points.Add($pt)
        }
        $script:Scan.BinData[$p.Name] = $arr
        $ch.Series.Add($s)
    }
    $ch.ChartAreas['Top'].AxisY.Title = (($def.Plot | Where-Object { $_.Area -eq 'Top' -and $_.Axis -eq 'Primary' }).Name)
    $ch.ChartAreas['Bottom'].AxisY.Title = (($def.Plot | Where-Object { $_.Area -eq 'Bottom' -and $_.Axis -eq 'Primary' }).Name)
    $ch.ChartAreas['Bottom'].AxisY2.Title = 'Read speed (x)'
    $ch.Titles.Clear()
    $t = $ch.Titles.Add($def.Title)
    $t.ForeColor = $C.Text; $t.Font = $FontBold
}

function Update-ScanPoint($pt) {
    $s = $script:Scan
    $bin = [int][Math]::Min($s.Bins - 1, [Math]::Floor($pt.LBA / $s.BinSize))
    foreach ($p in $script:ScanModes[$s.Mode].Plot) {
        $v = $pt[$p.Name]
        if ($p.Name -eq 'Speed') { $v = $pt.Speed }
        if ($null -eq $v -or $v -lt 0) { continue }
        $arr = $s.BinData[$p.Name]
        if ([double]::IsNaN($arr[$bin]) -or $v -gt $arr[$bin]) { $arr[$bin] = $v }
        $s.Dirty[$p.Name + ':' + $bin] = $true
    }
    $s.LastLBA = $pt.LBA
    foreach ($k in $script:ScanModes[$s.Mode].Headline) {
        $v = $pt[$k]
        if ($null -ne $v -and $v -ge 0) {
            if (-not $s.LiveMax.ContainsKey($k) -or $v -gt $s.LiveMax[$k]) { $s.LiveMax[$k] = $v }
        }
    }
    $s.Writer.WriteLine(($pt.LBA, $pt.Speed.ToString([Globalization.CultureInfo]::InvariantCulture), (($script:ScanModes[$s.Mode].Fields | ForEach-Object { $pt[$_] }) -join ',')) -join ',')
}

function Flush-ScanChart {
    $s = $script:Scan
    if (-not $s -or -not $s.Dirty.Count) { return }
    $ch = $script:ScanChart
    foreach ($key in @($s.Dirty.Keys)) {
        $parts = $key.Split(':'); $name = $parts[0]; $bin = [int]$parts[1]
        try {
            $pt = $ch.Series[$name].Points[$bin]
            $pt.YValues = [double[]]@($s.BinData[$name][$bin])
            $pt.IsEmpty = $false
        } catch { }
    }
    $s.Dirty.Clear()
    # The chart rescales itself when it paints. Forcing it here threw "minimum and maximum axis values
    # have not been specified" while the series were still empty, so it is not called during a live scan.
    try { $ch.Invalidate() } catch { }
}

function Start-QpxScan([hashtable]$Options) {
    if (-not $Options) { $Options = @{} }
    $d = $(if ($Options.Drive) { $Options.Drive } else { Get-SelectedDrive })
    if (-not $d) { [Windows.Forms.MessageBox]::Show('Pick a drive first.', $script:AppName) | Out-Null; return }
    if ($script:Scan) { return }
    $script:ScanLog.Clear()
    $script:VerdictLabel.Text = 'SCANNING'; $script:VerdictLabel.ForeColor = $C.Accent
    $script:VerdictText.Text = 'Reading disc information...'
    $script:ScanProgress.Value = 0

    $media = Invoke-Qpx 'qscan.exe' @('-d', $d.Path, '-M')
    $mk = ConvertFrom-ColonLines $media
    $class = "$($mk['Media class'])"
    $mtype = "$($mk['Media type'])"
    if (-not $class -or $mtype -match 'No media') {
        $script:VerdictLabel.Text = 'NO DISC'; $script:VerdictLabel.ForeColor = $C.Warn
        $script:VerdictText.Text = 'Insert a disc and try again.'
        if ($Options.OnDone) { & $Options.OnDone 'NO DISC' $null }
        return
    }
    $test = $(if ($Options.Test) { $Options.Test } else { @('errc', 'jb', 'ft', 'rt', 'ta')[$script:ScanTest.SelectedIndex] })
    $mode = switch ($test) { 'errc' { switch -Regex ($class) { 'CD' { 'cd' } 'BD' { 'bd' } default { 'dvd' } } } 'jb' { 'jb' } 'ft' { 'ft' } 'rt' { 'rt' } 'ta' { 'ta' } }
    $label = $(if ($Options.Label) { [string]$Options.Label } else { $script:ScanLabel.Text.Trim() })
    if (-not $label) { $label = $(if ($mk['Label']) { $mk['Label'] } else { "$mtype disc" }) }
    $stamp = Get-Date -Format 'yyyy-MM-dd_HHmmss'
    $dir = Join-Path $script:ScansDir ("$stamp $(ConvertTo-SafeName $label)")
    New-Item -ItemType Directory -Path $dir | Out-Null

    $capm = [regex]::Match($media, 'Total capacity:\s*(\d+)\s*sectors')
    $total = $(if ($capm.Success) { [long]$capm.Groups[1].Value } else { 0 })

    $script:Scan = @{
        Mode = $mode; Test = $test; Dir = $dir; Label = $label; Drive = $d
        MediaType = $mtype; MediaClass = $class; MID = "$($mk['Media ID'])"; Layers = "$($mk['Layers'])"
        BurnSpeed = $(if ($Options.BurnSpeed) { [string]$Options.BurnSpeed } else { [string]$script:ScanBurnSpeed.SelectedItem }); ScanSpeed = [string]$script:ScanSpeed.SelectedItem
        TA = @{}; TAPass = -1
        Total = $total; Bins = 0; BinSize = 1; BinData = @{}; Dirty = @{}; LiveMax = @{}; LastLBA = 0
        Output = New-Object Text.StringBuilder; Started = Get-Date; Ended = $false
        Writer = New-Object IO.StreamWriter((Join-Path $dir 'points.csv'), $false, [Text.Encoding]::UTF8)
        StopFile = Join-Path $env:TEMP ("qscan_stop_" + [guid]::NewGuid().ToString('N') + '.flag')
        OnDone = $Options.OnDone; Silent = [bool]$Options.Silent
        TALayers = [int]$(if ($mk['Layers']) { $mk['Layers'] } else { 1 })
    }
    $script:Scan.Writer.WriteLine((@('LBA', 'Speed') + $script:ScanModes[$mode].Fields) -join ',')
    $script:ScanDisc.Text = "$mtype   $($mk['Media ID'])`n$label"
    if ($mode -eq 'ta') { Initialize-TAChart ([int]$(if ($mk['Layers']) { $mk['Layers'] } else { 1 })) }
    elseif ($total -gt 0) { Initialize-ScanChart $mode $total }

    $argList = @('-d', $d.Path, '-t', $test)
    if ($script:Scan.ScanSpeed -ne 'Max') { $argList += @('-s', $script:Scan.ScanSpeed) }
    Add-ScanLog ('qscan ' + ($argList -join ' '))

    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path $script:Root 'qscan.exe'
    $psi.Arguments = ($argList -join ' ')
    $psi.WorkingDirectory = $script:Root
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $psi.EnvironmentVariables['QPX_STOPFILE'] = $script:Scan.StopFile
    $proc = [Diagnostics.Process]::Start($psi)
    $script:Scan.Proc = $proc
    $script:Scan.ErrTask = $proc.StandardError.ReadToEndAsync()

    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript({
        param($reader, $queue)
        $buf = New-Object 'char[]' 8192
        $carry = ''
        while (($n = $reader.Read($buf, 0, $buf.Length)) -gt 0) {
            $text = $carry + (New-Object string($buf, 0, $n))
            $parts = [regex]::Split($text, '[\r\n]+')
            for ($i = 0; $i -lt $parts.Length - 1; $i++) { if ($parts[$i].Length) { $queue.Enqueue($parts[$i]) } }
            $carry = $parts[$parts.Length - 1]
        }
        if ($carry.Length) { $queue.Enqueue($carry) }
        $queue.Enqueue('__EOF__')
    }).AddArgument($proc.StandardOutput).AddArgument($script:LineQueue)
    $script:Scan.PS = $ps
    $script:Scan.Handle = $ps.BeginInvoke()

    $btnScanStart.Enabled = $false; $btnScanStop.Enabled = $true
    $script:VerdictText.Text = 'Scan running. Leave the drive alone until it finishes.'
    Set-Status "Scanning $label at $($script:Scan.ScanSpeed)x..." $C.Accent
    $script:ScanTimer.Start()
}

$script:ScanTimer.Add_Tick({
    $s = $script:Scan
    if (-not $s) { $script:ScanTimer.Stop(); return }
    $line = $null; $count = 0
    while ($count -lt 4000 -and $script:LineQueue.TryDequeue([ref]$line)) {
        $count++
        if ($line -eq '__EOF__') { $s.Ended = $true; break }
        if ($s.Mode -eq 'ta') {
            if ($line -match '^\s*idx\s+pits\s+lands') { $s.TAPass++; $s.TA[$s.TAPass] = @{}; $s.LastLBA = $s.TAPass; continue }
            $tm = [regex]::Match($line, $script:ScanModes.ta.Regex)
            if ($tm.Success -and $s.TAPass -ge 0) { $s.TA[$s.TAPass][[int]$tm.Groups[1].Value] = @([int]$tm.Groups[2].Value, [int]$tm.Groups[3].Value); continue }
        }
        if ($line -match '^Reading blocks:\s*(\d+)\s*-\s*(\d+)') {
            $s.Total = [long]$Matches[2] + 1
            if ($s.Bins -eq 0) { Initialize-ScanChart $s.Mode $s.Total }
        }
        $pt = ConvertFrom-ScanLine $line $s.Mode
        if ($pt) {
            if ($s.Bins -eq 0 -and $s.Total -gt 0) { Initialize-ScanChart $s.Mode $s.Total }
            if ($s.Bins -gt 0) { Update-ScanPoint $pt }
            continue
        }
        [void]$s.Output.AppendLine($line)
        if ($line -match '^Testing (\d+) sectors') {
            $s.Total = [long]$Matches[1]
            if ($s.Bins -eq 0) { Initialize-ScanChart $s.Mode $s.Total }
        }
        Add-ScanLog $line
    }
    Flush-ScanChart
    if ($s.Mode -eq 'ta') {
        $passes = [Math]::Max(1, 3 * $s.TALayers)
        $script:ScanProgress.Value = [int][Math]::Min(100, [Math]::Max(0, 100 * ($s.TAPass + 1) / $passes))
        $script:ScanStats.Text = "Zone $([Math]::Max(0, $s.TAPass + 1)) of $passes"
    }
    elseif ($s.Total -gt 0) {
        $pct = [int][Math]::Min(100, [Math]::Floor(100.0 * $s.LastLBA / $s.Total))
        $script:ScanProgress.Value = $pct
        $el = (Get-Date) - $s.Started
        $live = ($script:ScanModes[$s.Mode].Headline | ForEach-Object { '{0,-5} max {1}' -f $_, $(if ($s.LiveMax.ContainsKey($_)) { $s.LiveMax[$_] } else { '-' }) }) -join "`n"
        $script:ScanStats.Text = ("{0}% done   {1:mm\:ss} elapsed`n`n{2}" -f $pct, $el, $live)
    }
    if ($s.Ended) { Complete-QpxScan }
})

function Initialize-TAChart([int]$Layers) {
    $ch = $script:ScanChart
    $ch.Series.Clear(); $ch.Titles.Clear()
    foreach ($a in $ch.ChartAreas) { $a.AxisX.Minimum = 0; $a.AxisX.Maximum = [double]::NaN; $a.AxisX.Title = 'Timing (T units)'; $a.AxisX.LabelStyle.Format = '0' }
    $ch.ChartAreas['Top'].AxisY.Title = 'Pits'
    $ch.ChartAreas['Bottom'].AxisY.Title = 'Lands'
    $t = $ch.Titles.Add('Time Analyser: runs once per zone, graph appears when finished')
    $t.ForeColor = $C.Text; $t.Font = $FontBold
}

function Complete-TAChart($s) {
    $ch = $script:ScanChart
    $ch.Series.Clear()
    $palette = @('#3fb950', '#58a6ff', '#f0883e', '#bc8cff', '#e3b341', '#39c5cf')
    $zones = @('inner', 'middle', 'outer')
    $csv = New-Object Text.StringBuilder
    [void]$csv.AppendLine('Pass,Layer,Zone,Index,Pits,Lands')
    foreach ($pass in ($s.TA.Keys | Sort-Object)) {
        $layer = [Math]::Floor($pass / 3); $zone = $zones[$pass % 3]
        $name = "L$layer $zone"
        foreach ($kind in @(@('Pits', 0, 'Top'), @('Lands', 1, 'Bottom'))) {
            $ser = New-Object Windows.Forms.DataVisualization.Charting.Series("$name $($kind[0])")
            $ser.ChartType = 'Line'; $ser.BorderWidth = 2; $ser.ChartArea = $kind[2]
            $ser.Color = [Drawing.ColorTranslator]::FromHtml($palette[$pass % $palette.Count])
            foreach ($idx in ($s.TA[$pass].Keys | Sort-Object)) { [void]$ser.Points.AddXY($idx, $s.TA[$pass][$idx][$kind[1]]) }
            $ch.Series.Add($ser)
        }
        foreach ($idx in ($s.TA[$pass].Keys | Sort-Object)) { [void]$csv.AppendLine("$pass,$layer,$zone,$idx,$($s.TA[$pass][$idx][0]),$($s.TA[$pass][$idx][1])") }
    }
    Set-Content -LiteralPath (Join-Path $s.Dir 'ta.csv') -Value $csv.ToString() -Encoding UTF8
    $ch.Titles.Clear()
    $t = $ch.Titles.Add('Time Analyser: pit and land timing per zone')
    $t.ForeColor = $C.Text; $t.Font = $FontBold
    foreach ($a in $ch.ChartAreas) { try { $a.RecalculateAxesScale() } catch { } }
}

function Start-CrossCheck {
    if ($script:Drives.Count -lt 2) { [Windows.Forms.MessageBox]::Show('Cross check needs two drives connected.', $script:AppName) | Out-Null; return }
    $first = Get-SelectedDrive
    $script:CrossSecond = $script:Drives | Where-Object { $_.Path -ne $first.Path } | Select-Object -First 1
    $script:CrossLabel = $(if ($script:ScanLabel.Text.Trim()) { $script:ScanLabel.Text.Trim() } else { 'Cross check ' + (Get-Date -Format 'yyyy-MM-dd HHmm') })
    $script:CrossTest = @('errc', 'jb', 'ft', 'rt', 'ta')[$script:ScanTest.SelectedIndex]
    $script:CrossDirs = @()
    $r = [Windows.Forms.MessageBox]::Show("Cross check scans the same disc on both drives and overlays the results.`n`nStep 1: put the disc in $($first.Path) ($($first.Vendor) $($first.Model)) and click OK.", $script:AppName, 'OKCancel', 'Information')
    if ($r -ne 'OK') { return }
    Start-QpxScan @{ Drive = $first; Label = "$($script:CrossLabel) [$($first.Model)]"; Test = $script:CrossTest; Silent = $true; OnDone = {
        param($v, $dir)
        if ($v -eq 'NO DISC') { return }
        if ($dir) { $script:CrossDirs += $dir }
        $d2 = $script:CrossSecond
        $r2 = [Windows.Forms.MessageBox]::Show("Step 2: move the disc to $($d2.Path) ($($d2.Vendor) $($d2.Model)) and click OK.", $script:AppName, 'OKCancel', 'Information')
        if ($r2 -ne 'OK') { return }
        Start-QpxScan @{ Drive = $d2; Label = "$($script:CrossLabel) [$($d2.Model)]"; Test = $script:CrossTest; Silent = $true; OnDone = {
            param($v2, $dir2)
            if ($dir2) { $script:CrossDirs += $dir2 }
            $recs = @($script:HistRecords | Where-Object { $script:CrossDirs -contains $_.Dir })
            Show-Compare $recs
            $tabs.SelectedTab = $tabHistory
            Send-Notify 'Cross check finished' "$($script:CrossLabel): both drives scanned. Results are overlaid in History." 'info'
        } }
    } }
}

function Complete-QpxScan {
    $s = $script:Scan
    $script:ScanTimer.Stop()
    try { $s.Proc.WaitForExit(5000) | Out-Null } catch {}
    try { $s.PS.EndInvoke($s.Handle) | Out-Null; $s.PS.Runspace.Close(); $s.PS.Dispose() } catch {}
    try { [void]$s.Output.Append($s.ErrTask.Result) } catch {}
    $s.Writer.Close()
    Remove-Item -LiteralPath $s.StopFile -ErrorAction SilentlyContinue
    $text = $s.Output.ToString()
    Set-Content -LiteralPath (Join-Path $s.Dir 'qscan_output.txt') -Value $text -Encoding UTF8

    $sum = ConvertFrom-ScanSummary $text $s.Mode
    $verdict = Get-ScanVerdict $sum $s.Mode
    $stopped = ($text -match 'Stop requested by stop file')
    if ($stopped) { $verdict = @('STOPPED', 'Scan was stopped early. Numbers cover only the part that was read.') }
    if (-not $sum.Total.Count -and -not $stopped -and $s.Test -eq 'errc') { $verdict = @('ERROR', 'qscan did not report a summary. This drive may not support error scans. See the log below.') }
    if ($s.Mode -eq 'rt' -and -not $stopped) { $verdict = @('INFO', $(if ($sum.AvgSpeed) { 'Average read speed {0:N2}x. A smooth curve with no dips means the disc reads cleanly.' -f $sum.AvgSpeed } else { 'Read test finished. Check the curve for dips.' })) }
    if ($s.Mode -eq 'ta') {
        Complete-TAChart $s
        $verdict = @('INFO', 'Pit and land timing per zone. Tall, narrow, evenly spaced peaks mean a precise burn.')
    }

    $color = switch ($verdict[0]) { 'PASS' { $C.Good } 'MARGINAL' { $C.Warn } 'FAIL' { $C.Bad } 'ERROR' { $C.Bad } default { $C.Dim } }
    $script:VerdictLabel.Text = $verdict[0]; $script:VerdictLabel.ForeColor = $color
    $script:VerdictText.Text = $verdict[1]
    $lines = @()
    foreach ($k in $script:ScanModes[$s.Mode].Summary) {
        $lines += ('{0,-6} max {1,8}  total {2,10}' -f $k, $sum.Max[$k], $sum.Total[$k])
    }
    if ($sum.AvgSpeed) { $lines += ''; $lines += ('Avg speed {0:N2}x   time {1:N0}s' -f $sum.AvgSpeed, $sum.TestTime) }
    $script:ScanStats.Text = $lines -join "`n"
    $script:ScanProgress.Value = $(if ($stopped) { $script:ScanProgress.Value } else { 100 })

    # bins for history overlays
    $binCsv = New-Object Text.StringBuilder
    $names = @($script:ScanModes[$s.Mode].Plot | ForEach-Object { $_.Name })
    [void]$binCsv.AppendLine((@('GB') + $names) -join ',')
    for ($i = 0; $i -lt $s.Bins; $i++) {
        $row = @(($i * $s.BinSize * 2048 / 1e9).ToString('0.0000', [Globalization.CultureInfo]::InvariantCulture))
        foreach ($n in $names) { $v = $s.BinData[$n][$i]; $row += $(if ([double]::IsNaN($v)) { '' } else { $v.ToString([Globalization.CultureInfo]::InvariantCulture) }) }
        [void]$binCsv.AppendLine($row -join ',')
    }
    Set-Content -LiteralPath (Join-Path $s.Dir 'bins.csv') -Value $binCsv.ToString() -Encoding UTF8
    try { $script:ScanChart.SaveImage((Join-Path $s.Dir 'chart.png'), 'Png') } catch {}

    $record = [ordered]@{
        Date = $s.Started.ToString('yyyy-MM-dd HH:mm'); Label = $s.Label
        Drive = "$($s.Drive.Vendor) $($s.Drive.Model) $($s.Drive.Firmware)"
        MediaType = $s.MediaType; MID = $s.MID; Layers = $s.Layers
        BurnSpeed = $s.BurnSpeed; ScanSpeed = $s.ScanSpeed; Test = $s.Test; Mode = $s.Mode
        Total = $sum.Total; Max = $sum.Max; Avg = $sum.Avg; AvgSpeed = $sum.AvgSpeed; TestTime = $sum.TestTime
        Verdict = $verdict[0]; VerdictText = $verdict[1]; Imported = $false
    }
    ($record | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath (Join-Path $s.Dir 'summary.json') -Encoding UTF8
    try { [void](Export-ScanReport $s.Dir) } catch { Write-StudioLog ("Report failed: " + $_.Exception.Message) }
    if (-not $s.Silent) { Send-Notify "Scan finished: $($verdict[0])" "$($s.Label)`n$($verdict[1])" (Get-VerdictKind $verdict[0]) }

    $btnScanStart.Enabled = $true; $btnScanStop.Enabled = $false
    Set-Status "Scan finished: $($verdict[0]). Saved to $($s.Dir)" $color
    $onDone = $s.OnDone
    $doneDir = $s.Dir
    $script:Scan = $null
    Update-History
    if ($onDone) { & $onDone $verdict[0] $doneDir }
}

$btnScanStart.Add_Click({ Start-QpxScan @{} })
$btnCross.Add_Click({ Start-CrossCheck })
$btnScanStop.Add_Click({
    if ($script:Scan) {
        Set-Content -LiteralPath $script:Scan.StopFile -Value 'stop'
        Set-Status 'Stopping after the current block...' $C.Warn
        $btnScanStop.Enabled = $false
    }
})

# ---------------------------------------------------------------------------------------------
#  HISTORY tab
# ---------------------------------------------------------------------------------------------
$histBtns = New-Flow
$btnHistRefresh = New-Btn 'Refresh' 100
$btnHistCompare = New-Btn 'Compare selected' 150 'primary'
$btnHistOpen = New-Btn 'Open folder' 120
$btnHistDelete = New-Btn 'Delete' 90 'danger'
$btnHistReport = New-Btn 'Open report' 120
$histBtns.Controls.AddRange(@($btnHistRefresh, $btnHistCompare, $btnHistReport, $btnHistOpen, $btnHistDelete, (New-Lbl 'Tip: Ctrl+click rows to compare burns, for example 4x vs 6x vs 8x.' $FontUI $C.Dim)))

$script:HistGrid = New-Object Windows.Forms.DataGridView
$g = $script:HistGrid
$g.Dock = 'Top'; $g.Height = 290
$g.ReadOnly = $true; $g.AllowUserToAddRows = $false; $g.AllowUserToDeleteRows = $false
$g.SelectionMode = 'FullRowSelect'; $g.MultiSelect = $true; $g.RowHeadersVisible = $false
$g.AutoSizeColumnsMode = 'Fill'
$g.BackgroundColor = $C.Bg; $g.GridColor = $C.Border; $g.BorderStyle = 'None'
$g.EnableHeadersVisualStyles = $false
$g.ColumnHeadersDefaultCellStyle.BackColor = $C.Panel2
$g.ColumnHeadersDefaultCellStyle.ForeColor = $C.Text
$g.ColumnHeadersDefaultCellStyle.Font = $FontBold
$g.DefaultCellStyle.BackColor = $C.Panel
$g.DefaultCellStyle.ForeColor = $C.Text
$g.DefaultCellStyle.SelectionBackColor = [Drawing.ColorTranslator]::FromHtml('#1f6feb')
$g.DefaultCellStyle.SelectionForeColor = $C.Text
foreach ($col in @('Date', 'Disc', 'Media', 'MID', 'Burned', 'Scanned', 'PI8 / BLER max', 'PIF / E22 max', 'PIF / E22 total', 'POF / E32 total', 'UNCR', 'Verdict')) {
    [void]$g.Columns.Add(($col -replace '[^A-Za-z0-9]', ''), $col)
}
$script:HistChart = New-ScanChart
$script:HistChart.ChartAreas.Remove($script:HistChart.ChartAreas['Bottom'])
$tabHistory.Controls.Add($script:HistChart)
$tabHistory.Controls.Add($g)
$tabHistory.Controls.Add($histBtns)
$script:HistRecords = @()

function Update-History {
    $script:HistRecords = @()
    $g = $script:HistGrid
    $g.Rows.Clear()
    $files = Get-ChildItem -LiteralPath $script:ScansDir -Filter 'summary.json' -Recurse -ErrorAction SilentlyContinue | Sort-Object { $_.Directory.Name } -Descending
    foreach ($f in $files) {
        try { $r = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { continue }
        $r | Add-Member -NotePropertyName Dir -NotePropertyValue $f.DirectoryName -Force
        $script:HistRecords += $r
        $k = switch ($r.Mode) { 'cd' { @('BLER', 'E22', 'E22', 'E32') } 'bd' { @('LDC', 'BIS', 'BIS', 'UNCR') } default { @('PI8', 'PIF', 'PIF', 'POF') } }
        $idx = $g.Rows.Add($r.Date, $r.Label, $r.MediaType, $r.MID, $r.BurnSpeed, "$($r.ScanSpeed)x", $r.Max.($k[0]), $r.Max.($k[1]), $r.Total.($k[2]), $r.Total.($k[3]), $r.Total.UNCR, $r.Verdict)
        $cell = $g.Rows[$idx].Cells['Verdict']
        $cell.Style.ForeColor = switch ($r.Verdict) { 'PASS' { $C.Good } 'MARGINAL' { $C.Warn } 'FAIL' { $C.Bad } default { $C.Dim } }
        $cell.Style.Font = $FontBold
    }
    if (Get-Command Update-Library -ErrorAction SilentlyContinue) { Update-Library }
}

$btnHistRefresh.Add_Click({ Update-History })
$btnHistOpen.Add_Click({
    if ($script:HistGrid.SelectedRows.Count) { Start-Process explorer.exe $script:HistRecords[$script:HistGrid.SelectedRows[0].Index].Dir }
    else { Start-Process explorer.exe $script:ScansDir }
})
$btnHistDelete.Add_Click({
    $sel = @($script:HistGrid.SelectedRows | ForEach-Object { $script:HistRecords[$_.Index] })
    if (-not $sel.Count) { return }
    $r = [Windows.Forms.MessageBox]::Show("Delete $($sel.Count) saved scan(s)? They go to the Recycle Bin.", $script:AppName, 'YesNo', 'Warning')
    if ($r -ne 'Yes') { return }
    Add-Type -AssemblyName Microsoft.VisualBasic
    foreach ($rec in $sel) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($rec.Dir, 'OnlyErrorDialogs', 'SendToRecycleBin') }
    Update-History
})
$btnHistCompare.Add_Click({
    $sel = @($script:HistGrid.SelectedRows | Sort-Object Index | ForEach-Object { $script:HistRecords[$_.Index] })
    Show-Compare $sel
})
$btnHistReport.Add_Click({
    if (-not $script:HistGrid.SelectedRows.Count) { return }
    $rec = $script:HistRecords[$script:HistGrid.SelectedRows[0].Index]
    $path = Export-ScanReport $rec.Dir
    Start-Process $path
})

function Show-Compare([object[]]$Records) {
    $sel = $Records
    $ch = $script:HistChart
    $ch.Series.Clear(); $ch.Titles.Clear()
    $palette = @('#3fb950', '#58a6ff', '#f0883e', '#f85149', '#bc8cff', '#e3b341', '#39c5cf')
    $i = 0; $missing = @()
    foreach ($r in $sel) {
        $bins = Join-Path $r.Dir 'bins.csv'
        if (-not (Test-Path -LiteralPath $bins)) { $missing += $r.Label; continue }
        $metric = switch ($r.Mode) { 'cd' { 'BLER' } 'bd' { 'LDC' } 'jb' { 'Jitter' } 'ft' { 'FE' } 'rt' { 'Speed' } default { 'PI8' } }
        $s = New-Object Windows.Forms.DataVisualization.Charting.Series("$($r.Label)  [$($r.BurnSpeed)]  $metric")
        $s.ChartType = 'Line'; $s.BorderWidth = 2; $s.ChartArea = 'Top'
        $s.Color = [Drawing.ColorTranslator]::FromHtml($palette[$i % $palette.Count])
        foreach ($row in (Import-Csv -LiteralPath $bins)) {
            if ($row.$metric -ne '') {
                [void]$s.Points.AddXY([double]::Parse($row.GB, [Globalization.CultureInfo]::InvariantCulture), [double]::Parse($row.$metric, [Globalization.CultureInfo]::InvariantCulture))
            }
        }
        $ch.Series.Add($s); $i++
    }
    $t = $ch.Titles.Add($(if ($missing.Count) { 'No graph saved for: ' + ($missing -join ', ') + '  (numbers are in the table)' } else { 'Burn comparison' }))
    $t.ForeColor = $C.Text; $t.Font = $FontBold
    $ch.ChartAreas['Top'].AxisX.Maximum = [double]::NaN
    try { $ch.ChartAreas['Top'].RecalculateAxesScale() } catch { }
    # select the compared rows in the grid
    $script:HistGrid.ClearSelection()
    for ($ri = 0; $ri -lt $script:HistRecords.Count; $ri++) { if ($sel.Dir -contains $script:HistRecords[$ri].Dir) { $script:HistGrid.Rows[$ri].Selected = $true } }
}

# ---------------------------------------------------------------------------------------------
#  HTML reports
# ---------------------------------------------------------------------------------------------
function Export-ScanReport([string]$Dir) {
    $r = Get-Content -LiteralPath (Join-Path $Dir 'summary.json') -Raw | ConvertFrom-Json
    $enc = { param($x) [Net.WebUtility]::HtmlEncode([string]$x) }
    $img = Join-Path $Dir 'chart.png'
    $imgTag = $(if (Test-Path -LiteralPath $img) { '<img src="data:image/png;base64,' + [Convert]::ToBase64String([IO.File]::ReadAllBytes($img)) + '">' } else { '<p class="dim">No graph was saved for this scan.</p>' })
    $vcol = switch ($r.Verdict) { 'PASS' { '#3fb950' } 'MARGINAL' { '#d29922' } 'FAIL' { '#f85149' } 'ERROR' { '#f85149' } default { '#8b949e' } }
    $rows = ''
    if ($r.Max) {
        foreach ($p in $r.Max.PSObject.Properties) {
            $tot = $(if ($r.Total) { $r.Total.($p.Name) } else { '' })
            $avg = $(if ($r.Avg) { $r.Avg.($p.Name) } else { '' })
            $rows += "<tr><td>$(& $enc $p.Name)</td><td>$(& $enc $p.Value)</td><td>$(& $enc $tot)</td><td>$(& $enc $avg)</td></tr>"
        }
    }
    $facts = @(
        @('Disc', $r.Label), @('Media', "$($r.MediaType)  $($r.MID)"), @('Layers', $r.Layers), @('Burned at', $r.BurnSpeed),
        @('Scanned at', "$($r.ScanSpeed)x"), @('Test', $r.Test), @('Drive', $r.Drive), @('Date', $r.Date),
        @('Average speed', $(if ($r.AvgSpeed) { '{0:N2}x' -f $r.AvgSpeed } else { '' })), @('Test time', $(if ($r.TestTime) { '{0:N0} s' -f $r.TestTime } else { '' }))
    ) | ForEach-Object { "<tr><th>$(& $enc $_[0])</th><td>$(& $enc $_[1])</td></tr>" }
    $html = @"
<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>$(& $enc $r.Label) scan report</title>
<style>
body{background:#0d1117;color:#e6edf3;font-family:Segoe UI,Arial,sans-serif;margin:32px;max-width:1100px}
h1{margin:0 0 4px 0;font-size:26px} .dim{color:#8b949e}
.verdict{font-size:40px;font-weight:700;color:$vcol;margin:18px 0 4px 0}
table{border-collapse:collapse;margin:14px 0} th,td{padding:6px 14px;border-bottom:1px solid #30363d;text-align:left}
th{color:#8b949e;font-weight:600} img{max-width:100%;border:1px solid #30363d;margin-top:16px}
.cols{display:flex;gap:40px;flex-wrap:wrap}
@media print{body{background:#fff;color:#000} th{color:#444} .dim{color:#555}}
</style></head><body>
<h1>$(& $enc $r.Label)</h1>
<div class="dim">QPx Studio scan report, $(& $enc $r.Date)</div>
<div class="verdict">$(& $enc $r.Verdict)</div>
<div>$(& $enc $r.VerdictText)</div>
<div class="cols">
<table>$($facts -join '')</table>
<table><tr><th>Metric</th><th>Max</th><th>Total</th><th>Average</th></tr>$rows</table>
</div>
$imgTag
<p class="dim">DVD rules: FAIL if POF or UNCR is above 0, MARGINAL if PI8 max is over 280 or PIF max over 4. CD rules: FAIL if E32 or UNCR is above 0, MARGINAL if BLER max is over 220 or E22 above 0.</p>
</body></html>
"@
    $out = Join-Path $Dir 'report.html'
    Set-Content -LiteralPath $out -Value $html -Encoding UTF8
    return $out
}

# ---------------------------------------------------------------------------------------------
#  BURN tab (queue)
# ---------------------------------------------------------------------------------------------
function Find-ImgBurn {
    foreach ($p in @("${env:ProgramFiles(x86)}\ImgBurn\ImgBurn.exe", "$env:ProgramFiles\ImgBurn\ImgBurn.exe")) { if ($p -and (Test-Path $p)) { return $p } }
    return $null
}

$burnBtns = New-Flow
$btnQAdd = New-Btn 'Add ISOs' 100 'primary'
$btnQRemove = New-Btn 'Remove' 90
$btnQUp = New-Btn 'Move up' 90
$btnQDown = New-Btn 'Move down' 100
$btnQClear = New-Btn 'Clear finished' 120
$script:QSpeed = New-Combo @('auto', '2.4x', '4x', '6x', '8x', '10x', '12x', '16x') 80
$btnQSpeed = New-Btn 'Set speed for selected' 170
$burnBtns.Controls.AddRange(@($btnQAdd, $btnQRemove, $btnQUp, $btnQDown, $btnQClear, (New-Lbl 'Speed'), $script:QSpeed, $btnQSpeed))

$burnOpts = New-Flow
$script:BurnVerify = New-Object Windows.Forms.CheckBox; $script:BurnVerify.Text = 'Verify after burning'; $script:BurnVerify.Checked = $true; $script:BurnVerify.AutoSize = $true; $script:BurnVerify.ForeColor = $C.Text; $script:BurnVerify.Margin = New-Object Windows.Forms.Padding(6, 10, 12, 4)
$script:BurnScan = New-Object Windows.Forms.CheckBox; $script:BurnScan.Text = 'Quality scan at 8x after each good burn'; $script:BurnScan.Checked = $true; $script:BurnScan.AutoSize = $true; $script:BurnScan.ForeColor = $C.Text; $script:BurnScan.Margin = New-Object Windows.Forms.Padding(6, 10, 12, 4)
$script:BurnEject = New-Object Windows.Forms.CheckBox; $script:BurnEject.Text = 'Eject when each disc is done'; $script:BurnEject.Checked = $true; $script:BurnEject.AutoSize = $true; $script:BurnEject.ForeColor = $C.Text; $script:BurnEject.Margin = New-Object Windows.Forms.Padding(6, 10, 12, 4)
$btnBurn = New-Btn 'Start queue' 130 'primary'
$btnBurnStop = New-Btn 'Stop after this disc' 160 'danger'
$btnBurnStop.Enabled = $false
$burnOpts.Controls.AddRange(@($script:BurnVerify, $script:BurnScan, $script:BurnEject, $btnBurn, $btnBurnStop))

$script:Queue = New-Object Windows.Forms.ListView
$q = $script:Queue
$q.View = 'Details'; $q.FullRowSelect = $true; $q.MultiSelect = $true; $q.HideSelection = $false
$q.Dock = 'Top'; $q.Height = 230; $q.BackColor = $C.Panel; $q.ForeColor = $C.Text; $q.Font = $FontUI; $q.BorderStyle = 'None'
foreach ($col in @(@('ISO', 430), @('Size', 90), @('Type', 120), @('Speed', 70), @('Status', 330))) { [void]$q.Columns.Add($col[0], $col[1]) }

$script:BurnImgPath = New-Lbl '' $FontUI $C.Dim
$script:BurnLog = New-Mono
$tabBurn.Controls.Add($script:BurnLog)
$tabBurn.Controls.Add($script:BurnImgPath)
$script:BurnImgPath.Dock = 'Top'
$tabBurn.Controls.Add($burnOpts)
$tabBurn.Controls.Add($q)
$tabBurn.Controls.Add($burnBtns)

function Add-BurnLog([string]$t) { $script:BurnLog.AppendText(('[{0:HH:mm:ss}] ' -f (Get-Date)) + $t + "`r`n") }

function Get-IsoKind([long]$Len) {
    if ($Len -gt 8547991552) { return 'too big' }
    if ($Len -gt 4700372992) { return 'DL' }
    return 'SL'
}
function Add-QueueItem([string]$Path) {
    $len = (Get-Item -LiteralPath $Path).Length
    $kind = Get-IsoKind $len
    $speed = switch ($kind) { 'DL' { '6x' } 'SL' { '8x' } default { '' } }
    $it = New-Object Windows.Forms.ListViewItem([IO.Path]::GetFileName($Path))
    [void]$it.SubItems.Add(('{0:N2} GB' -f ($len / 1e9)))
    [void]$it.SubItems.Add($(switch ($kind) { 'DL' { 'dual layer' } 'SL' { 'single layer' } default { 'TOO BIG' } }))
    [void]$it.SubItems.Add($speed)
    [void]$it.SubItems.Add($(if ($kind -eq 'too big') { 'Will be skipped' } else { 'Waiting' }))
    $it.Tag = @{ Path = $Path; Kind = $kind }
    if ($kind -eq 'too big') { $it.ForeColor = $C.Bad }
    [void]$script:Queue.Items.Add($it)
}
function Set-QueueStatus($Item, [string]$Text, $Color = $null) {
    $Item.SubItems[4].Text = $Text
    if ($Color) { $Item.ForeColor = $Color }
}

$btnQAdd.Add_Click({
    $dlg = New-Object Windows.Forms.OpenFileDialog
    $dlg.Filter = 'Disc images (*.iso;*.mds;*.img)|*.iso;*.mds;*.img|All files|*.*'
    $dlg.Multiselect = $true
    if (Test-Path 'U:\4k') { $dlg.InitialDirectory = 'U:\4k' }
    if ($dlg.ShowDialog() -eq 'OK') { foreach ($f in $dlg.FileNames) { Add-QueueItem $f } }
})
$btnQRemove.Add_Click({ foreach ($it in @($script:Queue.SelectedItems)) { if ($it.SubItems[4].Text -notmatch '^(Burning|Scanning)') { $script:Queue.Items.Remove($it) } } })
$btnQClear.Add_Click({ foreach ($it in @($script:Queue.Items)) { if ($it.SubItems[4].Text -match '^(Done|Failed|Verify failed|Skipped)') { $script:Queue.Items.Remove($it) } } })
$btnQUp.Add_Click({
    if ($script:Queue.SelectedItems.Count -ne 1) { return }
    $it = $script:Queue.SelectedItems[0]; $i = $it.Index
    if ($i -gt 0) { $script:Queue.Items.RemoveAt($i); $script:Queue.Items.Insert($i - 1, $it); $it.Selected = $true }
})
$btnQDown.Add_Click({
    if ($script:Queue.SelectedItems.Count -ne 1) { return }
    $it = $script:Queue.SelectedItems[0]; $i = $it.Index
    if ($i -lt $script:Queue.Items.Count - 1) { $script:Queue.Items.RemoveAt($i); $script:Queue.Items.Insert($i + 1, $it); $it.Selected = $true }
})
$btnQSpeed.Add_Click({
    foreach ($it in @($script:Queue.SelectedItems)) {
        $sp = [string]$script:QSpeed.SelectedItem
        if ($sp -eq 'auto') { $sp = $(switch ($it.Tag.Kind) { 'DL' { '6x' } 'SL' { '8x' } default { '' } }) }
        $it.SubItems[3].Text = $sp
    }
})

$script:BurnTimer = New-Object Windows.Forms.Timer
$script:BurnTimer.Interval = 1000
$script:BurnJob = $null
$script:QueueRunning = $false
$script:QueueStopReq = $false

function Start-NextBurn {
    if ($script:QueueStopReq) { Stop-Queue 'Queue stopped.'; return }
    $next = $null
    foreach ($it in $script:Queue.Items) { if ($it.SubItems[4].Text -eq 'Waiting') { $next = $it; break } }
    if (-not $next) { Stop-Queue 'Queue finished.'; Send-Notify 'Burn queue finished' 'All discs in the queue are done.' 'info'; return }
    $d = Get-SelectedDrive
    $kindText = $(if ($next.Tag.Kind -eq 'DL') { 'a blank DVD+R DL' } else { 'a blank single layer DVD' })
    Send-Notify 'Next disc' "Insert $kindText for $($next.Text)" 'warn'
    $r = [Windows.Forms.MessageBox]::Show("Insert $kindText into $($d.Path) for:`n`n$($next.Text)`n`nClick OK when the disc is in. Cancel stops the queue.", $script:AppName, 'OKCancel', 'Information')
    if ($r -ne 'OK') { Stop-Queue 'Queue stopped.'; return }
    $img = Find-ImgBurn
    $speed = $next.SubItems[3].Text
    $logFile = Join-Path $env:TEMP ('imgburn_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.log')
    $argList = @('/MODE', 'WRITE', '/SRC', "`"$($next.Tag.Path)`"", '/DEST', $d.Path, '/SPEED', $speed, '/VERIFY', $(if ($script:BurnVerify.Checked) { 'YES' } else { 'NO' }), '/EJECT', 'NO', '/LOG', "`"$logFile`"", '/START', '/CLOSE')
    Add-BurnLog "Burning $($next.Text) to $($d.Path) at $speed"
    if ($next.Tag.Kind -eq 'DL') { Add-BurnLog 'Dual layer: ImgBurn will show the layer break window. Pick the top starred entry and click OK.' }
    $p = Start-Process -FilePath $img -ArgumentList ($argList -join ' ') -PassThru
    $script:BurnJob = @{ Proc = $p; Item = $next; Speed = $speed; Log = $logFile; Started = Get-Date }
    Set-QueueStatus $next "Burning at $speed..." $C.Accent
    $script:BurnTimer.Start()
}

function Stop-Queue([string]$Msg) {
    $script:QueueRunning = $false; $script:QueueStopReq = $false
    $btnBurn.Enabled = $true; $btnBurnStop.Enabled = $false
    Add-BurnLog $Msg
    Set-Status $Msg $C.Dim
}

function Complete-QueueItem($Item) {
    $d = Get-SelectedDrive
    if ($script:BurnEject.Checked -and $d) { Invoke-Qpx 'cdvdcontrol.exe' @('-d', $d.Path, '--eject') | Out-Null }
    Start-NextBurn
}

$btnBurn.Add_Click({
    $d = Get-SelectedDrive
    if (-not $d) { [Windows.Forms.MessageBox]::Show('Pick the burner in the Drive list first.', $script:AppName) | Out-Null; return }
    if (-not (Find-ImgBurn)) { [Windows.Forms.MessageBox]::Show("ImgBurn was not found.`nInstall it with: winget install LIGHTNINGUK.ImgBurn", $script:AppName) | Out-Null; return }
    if (-not @($script:Queue.Items | Where-Object { $_.SubItems[4].Text -eq 'Waiting' }).Count) { [Windows.Forms.MessageBox]::Show('Add some ISOs to the queue first.', $script:AppName) | Out-Null; return }
    if ($script:Scan) { [Windows.Forms.MessageBox]::Show('A scan is running. Wait for it to finish.', $script:AppName) | Out-Null; return }
    $px = Get-Process -Name 'ptpxl', 'PlexTools*' -ErrorAction SilentlyContinue
    if ($px) {
        $r = [Windows.Forms.MessageBox]::Show("PlexTools is running and can access the drive mid burn.`nClose it before burning?", $script:AppName, 'YesNoCancel', 'Warning')
        if ($r -eq 'Cancel') { return }
        if ($r -eq 'Yes') { $px | Stop-Process -Force; Start-Sleep -Seconds 1 }
    }
    $script:QueueRunning = $true; $script:QueueStopReq = $false
    $btnBurn.Enabled = $false; $btnBurnStop.Enabled = $true
    Start-NextBurn
})
$btnBurnStop.Add_Click({ $script:QueueStopReq = $true; $btnBurnStop.Enabled = $false; Add-BurnLog 'The queue will stop after the current disc.' })

$script:BurnTimer.Add_Tick({
    $j = $script:BurnJob
    if (-not $j) { $script:BurnTimer.Stop(); return }
    if (-not $j.Proc.HasExited) {
        $el = (Get-Date) - $j.Started
        Set-QueueStatus $j.Item ("Burning at {0}... {1:hh\:mm\:ss}" -f $j.Speed, $el)
        Set-Status ("Burning $($j.Item.Text) at {0}... {1:hh\:mm\:ss} elapsed" -f $j.Speed, $el) $C.Accent
        return
    }
    $script:BurnTimer.Stop()
    $code = $j.Proc.ExitCode
    $script:BurnJob = $null
    $msg = switch ($code) { 0 { 'Burned and verified.' } 1 { 'ImgBurn could not start (drive not ready or no blank disc).' } 2 { 'Burn FAILED.' } 3 { 'VERIFY FAILED. The disc has unreadable areas.' } default { "ImgBurn exited with code $code." } }
    Add-BurnLog "$($j.Item.Text): $msg"
    if (Test-Path -LiteralPath $j.Log) {
        Add-BurnLog '--- ImgBurn log ---'
        $script:BurnLog.AppendText(((Get-Content -LiteralPath $j.Log -Raw) -replace "(?<!`r)`n", "`r`n"))
    }
    if ($code -ne 0) {
        Set-QueueStatus $j.Item $(if ($code -eq 3) { 'Verify failed' } else { "Failed: $msg" }) $C.Bad
        Send-Notify 'Burn problem' "$($j.Item.Text): $msg" 'bad'
        Complete-QueueItem $j.Item
        return
    }
    Send-Notify 'Burn finished' "$($j.Item.Text): $msg" 'info'
    if (-not $script:BurnScan.Checked) { Set-QueueStatus $j.Item 'Done' $C.Good; Complete-QueueItem $j.Item; return }
    Set-QueueStatus $j.Item 'Scanning...' $C.Accent
    $script:QueueScanItem = $j.Item
    $script:ScanSpeed.SelectedItem = '8'
    $tabs.SelectedTab = $tabScan
    Add-BurnLog 'Quality scan starts in 10 seconds...'
    $script:QueueScanSpeed = $j.Speed
    $t = New-Object Windows.Forms.Timer; $t.Interval = 10000
    $t.Add_Tick({
        param($sender, $e)
        $sender.Stop(); $sender.Dispose()
        $it = $script:QueueScanItem
        Start-QpxScan @{ Label = [IO.Path]::GetFileNameWithoutExtension($it.Tag.Path); BurnSpeed = $script:QueueScanSpeed; Test = 'errc'; OnDone = {
            param($v, $dir)
            $it2 = $script:QueueScanItem
            $col = switch ($v) { 'PASS' { $C.Good } 'MARGINAL' { $C.Warn } default { $C.Bad } }
            Set-QueueStatus $it2 "Done, scan $v" $col
            $tabs.SelectedTab = $tabBurn
            Complete-QueueItem $it2
        } }
    })
    $t.Start()
})

# ---------------------------------------------------------------------------------------------
#  LIBRARY tab
# ---------------------------------------------------------------------------------------------
$script:LibFile = Join-Path $script:Root 'Library.json'
function Get-LibMeta {
    if (Test-Path -LiteralPath $script:LibFile) {
        try { $o = Get-Content -LiteralPath $script:LibFile -Raw | ConvertFrom-Json; $h = @{}; foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value }; return $h } catch {}
    }
    return @{}
}
function Save-LibMeta($h) { ($h | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $script:LibFile -Encoding UTF8 }

$libBtns = New-Flow
$btnLibEdit = New-Btn 'Edit location and notes' 190 'primary'
$btnLibRescan = New-Btn 'Rescan this disc' 150
$btnLibShow = New-Btn 'Show its scans' 130
$btnLibReport = New-Btn 'Latest report' 120
$script:LibDays = New-Combo @('180', '90', '365', '30') 70
$libBtns.Controls.AddRange(@($btnLibEdit, $btnLibRescan, $btnLibShow, $btnLibReport, (New-Lbl 'Rescan reminder after (days)'), $script:LibDays))

$script:LibGrid = New-Object Windows.Forms.DataGridView
$lg = $script:LibGrid
$lg.Dock = 'Fill'; $lg.ReadOnly = $true; $lg.AllowUserToAddRows = $false; $lg.AllowUserToDeleteRows = $false
$lg.SelectionMode = 'FullRowSelect'; $lg.MultiSelect = $false; $lg.RowHeadersVisible = $false; $lg.AutoSizeColumnsMode = 'Fill'
$lg.BackgroundColor = $C.Bg; $lg.GridColor = $C.Border; $lg.BorderStyle = 'None'; $lg.EnableHeadersVisualStyles = $false
$lg.ColumnHeadersDefaultCellStyle.BackColor = $C.Panel2; $lg.ColumnHeadersDefaultCellStyle.ForeColor = $C.Text; $lg.ColumnHeadersDefaultCellStyle.Font = $FontBold
$lg.DefaultCellStyle.BackColor = $C.Panel; $lg.DefaultCellStyle.ForeColor = $C.Text
$lg.DefaultCellStyle.SelectionBackColor = [Drawing.ColorTranslator]::FromHtml('#1f6feb'); $lg.DefaultCellStyle.SelectionForeColor = $C.Text
foreach ($col in @('Disc', 'Media', 'MID', 'Burned at', 'Scans', 'First scan', 'Last scan', 'Latest', 'Health', 'Location', 'Notes')) { [void]$lg.Columns.Add(($col -replace '[^A-Za-z0-9]', ''), $col) }
$tabLibrary.Controls.Add($lg)
$tabLibrary.Controls.Add($libBtns)
$script:LibDiscs = @()

function Get-MainMax($rec) {
    $k = switch ($rec.Mode) { 'cd' { 'BLER' } 'bd' { 'LDC' } default { 'PI8' } }
    if ($rec.Max -and $null -ne $rec.Max.$k) { return [double]$rec.Max.$k }
    return $null
}

function Update-Library {
    $meta = Get-LibMeta
    $script:LibDiscs = @()
    $lg = $script:LibGrid
    $lg.Rows.Clear()
    $groups = $script:HistRecords | Where-Object { $_.Test -eq 'errc' -or -not $_.Test } | Group-Object -Property Label
    foreach ($grp in ($groups | Sort-Object Name)) {
        $recs = @($grp.Group | Sort-Object Date)
        $first = $recs[0]; $last = $recs[-1]
        $health = 'Good'
        $hcol = $C.Good
        $fm = Get-MainMax $first; $lm = Get-MainMax $last
        $rank = @{ 'PASS' = 0; 'MARGINAL' = 1; 'FAIL' = 2; 'ERROR' = 2 }
        if ($recs.Count -gt 1 -and $fm -and $lm -and ($lm -gt [Math]::Max($fm * 1.5, $fm + 50))) { $health = 'Degrading'; $hcol = $C.Bad }
        elseif ($recs.Count -gt 1 -and $rank[$last.Verdict] -gt $rank[$first.Verdict]) { $health = 'Degrading'; $hcol = $C.Bad }
        elseif ($last.Verdict -eq 'FAIL') { $health = 'Bad burn'; $hcol = $C.Bad }
        elseif ($last.Verdict -eq 'MARGINAL') { $health = 'Watch'; $hcol = $C.Warn }
        $days = [int]$script:LibDays.SelectedItem
        try { $lastDate = [datetime]::ParseExact($last.Date, 'yyyy-MM-dd HH:mm', $null) } catch { $lastDate = Get-Date }
        if (((Get-Date) - $lastDate).TotalDays -gt $days) { $health += ', rescan due'; if ($hcol -eq $C.Good) { $hcol = $C.Warn } }
        $m = $meta[$grp.Name]
        $loc = $(if ($m) { $m.Location } else { '' }); $notes = $(if ($m) { $m.Notes } else { '' })
        $burned = (@($recs | ForEach-Object { $_.BurnSpeed } | Where-Object { $_ -and $_ -ne 'unknown' } | Select-Object -Unique) -join ', ')
        $idx = $lg.Rows.Add($grp.Name, $last.MediaType, $last.MID, $burned, $recs.Count, $first.Date, $last.Date, $last.Verdict, $health, $loc, $notes)
        $lg.Rows[$idx].Cells['Health'].Style.ForeColor = $hcol
        $lg.Rows[$idx].Cells['Health'].Style.Font = $FontBold
        $script:LibDiscs += [pscustomobject]@{ Label = $grp.Name; Records = $recs; Last = $last }
    }
}
$script:LibDays.Add_SelectedIndexChanged({ Update-Library })
function Get-SelectedLibDisc { if ($script:LibGrid.SelectedRows.Count) { return $script:LibDiscs[$script:LibGrid.SelectedRows[0].Index] } return $null }
$btnLibEdit.Add_Click({
    $disc = Get-SelectedLibDisc; if (-not $disc) { return }
    Add-Type -AssemblyName Microsoft.VisualBasic
    $meta = Get-LibMeta
    $cur = $meta[$disc.Label]
    $loc = [Microsoft.VisualBasic.Interaction]::InputBox("Where is this disc kept? (shelf, binder, box)", "$($script:AppName): $($disc.Label)", $(if ($cur) { $cur.Location } else { '' }))
    $notes = [Microsoft.VisualBasic.Interaction]::InputBox('Notes for this disc', "$($script:AppName): $($disc.Label)", $(if ($cur) { $cur.Notes } else { '' }))
    $meta[$disc.Label] = @{ Location = $loc; Notes = $notes }
    Save-LibMeta $meta
    Update-Library
})
$btnLibRescan.Add_Click({
    $disc = Get-SelectedLibDisc; if (-not $disc) { return }
    $script:ScanLabel.Text = $disc.Label
    $i = $script:ScanBurnSpeed.Items.IndexOf([string]$disc.Last.BurnSpeed); if ($i -ge 0) { $script:ScanBurnSpeed.SelectedIndex = $i }
    $script:ScanTest.SelectedIndex = 0; $script:ScanSpeed.SelectedItem = '8'
    $tabs.SelectedTab = $tabScan
    Set-Status "Insert $($disc.Label) and press Start scan. The new scan is compared with the old ones in Library." $C.Accent
})
$btnLibShow.Add_Click({
    $disc = Get-SelectedLibDisc; if (-not $disc) { return }
    $tabs.SelectedTab = $tabHistory
    Show-Compare @($disc.Records)
})
$btnLibReport.Add_Click({
    $disc = Get-SelectedLibDisc; if (-not $disc) { return }
    Start-Process (Export-ScanReport $disc.Last.Dir)
})

# ---------------------------------------------------------------------------------------------
#  RIP tab
# ---------------------------------------------------------------------------------------------
$ripPanel = New-Object Windows.Forms.TableLayoutPanel
$ripPanel.Dock = 'Top'; $ripPanel.AutoSize = $true; $ripPanel.BackColor = $C.Panel
$ripPanel.Padding = New-Object Windows.Forms.Padding(14); $ripPanel.ColumnCount = 2
[void]$ripPanel.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 190)))
[void]$ripPanel.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))
$ripFolderRow = New-Object Windows.Forms.FlowLayoutPanel; $ripFolderRow.AutoSize = $true; $ripFolderRow.WrapContents = $false
$script:RipFolder = New-Text 560
$script:RipFolder.Text = $(if (Test-Path 'U:\xx') { 'U:\xx' } else { [Environment]::GetFolderPath('MyDocuments') })
$btnRipFolder = New-Btn 'Browse' 90
$ripFolderRow.Controls.AddRange(@($script:RipFolder, $btnRipFolder))
$ripNameRow = New-Object Windows.Forms.FlowLayoutPanel; $ripNameRow.AutoSize = $true; $ripNameRow.WrapContents = $false
$script:RipName = New-Text 460
$btnRipLabel = New-Btn 'Use disc label' 130
$ripNameRow.Controls.AddRange(@($script:RipName, $btnRipLabel))
$script:RipSpeedRead = New-Object Windows.Forms.CheckBox; $script:RipSpeedRead.Text = 'Turn on SpeedRead while ripping, then turn it back off (Plextor)'; $script:RipSpeedRead.Checked = $true; $script:RipSpeedRead.AutoSize = $true; $script:RipSpeedRead.ForeColor = $C.Text
$script:RipVerify = New-Object Windows.Forms.CheckBox; $script:RipVerify.Text = 'Verify the ISO against the disc after reading'; $script:RipVerify.Checked = $true; $script:RipVerify.AutoSize = $true; $script:RipVerify.ForeColor = $C.Text
$btnRip = New-Btn 'Rip to ISO' 130 'primary'
$script:RipNote = New-Lbl 'Uses ImgBurn read mode. Weak sectors are retried using ImgBurn''s read retry settings, and any unreadable sectors are listed below when it finishes.' $FontUI $C.Dim
foreach ($row in @(@('Save to folder', $ripFolderRow), @('File name', $ripNameRow), @('', $script:RipSpeedRead), @('', $script:RipVerify), @('', $btnRip), @('', $script:RipNote))) {
    $ripPanel.Controls.Add((New-Lbl $row[0] $FontBold)); $ripPanel.Controls.Add($row[1])
}
$script:RipLog = New-Mono
$tabRip.Controls.Add($script:RipLog)
$tabRip.Controls.Add($ripPanel)
function Add-RipLog([string]$t) { $script:RipLog.AppendText(('[{0:HH:mm:ss}] ' -f (Get-Date)) + $t + "`r`n") }

$btnRipFolder.Add_Click({
    $dlg = New-Object Windows.Forms.FolderBrowserDialog
    $dlg.SelectedPath = $script:RipFolder.Text
    if ($dlg.ShowDialog() -eq 'OK') { $script:RipFolder.Text = $dlg.SelectedPath }
})
$btnRipLabel.Add_Click({
    $d = Get-SelectedDrive; if (-not $d) { return }
    try { $lbl = ([IO.DriveInfo]::new($d.Path)).VolumeLabel } catch { $lbl = '' }
    if ($lbl) { $script:RipName.Text = (ConvertTo-SafeName $lbl) } else { Set-Status 'No disc label found. Type a name.' $C.Warn }
})

$script:RipTimer = New-Object Windows.Forms.Timer
$script:RipTimer.Interval = 1000
$script:RipJob = $null
$btnRip.Add_Click({
    $d = Get-SelectedDrive
    $img = Find-ImgBurn
    if (-not $d -or -not $img) { [Windows.Forms.MessageBox]::Show("Pick a drive, and make sure ImgBurn is installed (winget install LIGHTNINGUK.ImgBurn).", $script:AppName) | Out-Null; return }
    if (-not $script:RipName.Text.Trim()) {
        try { $lbl = ([IO.DriveInfo]::new($d.Path)).VolumeLabel } catch { $lbl = '' }
        $script:RipName.Text = $(if ($lbl) { ConvertTo-SafeName $lbl } else { 'Disc ' + (Get-Date -Format 'yyyy-MM-dd HHmm') })
    }
    $name = ConvertTo-SafeName $script:RipName.Text
    $dest = Join-Path $script:RipFolder.Text "$name.iso"
    if (Test-Path -LiteralPath $dest) {
        $r = [Windows.Forms.MessageBox]::Show("$dest already exists. Replace it?", $script:AppName, 'YesNo', 'Warning')
        if ($r -ne 'Yes') { return }
    }
    $script:RipSpeedReadOn = $false
    if ($script:RipSpeedRead.Checked -and $d.Vendor -match 'PLEXTOR') {
        Invoke-Qpx 'cdvdcontrol.exe' @('-d', $d.Path, '--spdread', 'on') | Out-Null
        $script:RipSpeedReadOn = $true
        Add-RipLog 'SpeedRead turned on.'
    }
    $logFile = Join-Path $env:TEMP ('imgburn_read_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.log')
    $argList = @('/MODE', 'READ', '/SRC', $d.Path, '/DEST', "`"$dest`"", '/VERIFY', $(if ($script:RipVerify.Checked) { 'YES' } else { 'NO' }), '/OVERWRITE', 'YES', '/EJECT', 'NO', '/LOG', "`"$logFile`"", '/START', '/CLOSE')
    Add-RipLog "Ripping $($d.Path) to $dest"
    $p = Start-Process -FilePath $img -ArgumentList ($argList -join ' ') -PassThru
    $script:RipJob = @{ Proc = $p; Dest = $dest; Log = $logFile; Started = Get-Date; Drive = $d }
    $btnRip.Enabled = $false
    $script:RipTimer.Start()
})
$script:RipTimer.Add_Tick({
    $j = $script:RipJob
    if (-not $j) { $script:RipTimer.Stop(); return }
    if (-not $j.Proc.HasExited) { Set-Status ("Ripping... {0:hh\:mm\:ss} elapsed" -f ((Get-Date) - $j.Started)) $C.Accent; return }
    $script:RipTimer.Stop()
    $code = $j.Proc.ExitCode
    $script:RipJob = $null
    $btnRip.Enabled = $true
    if ($script:RipSpeedReadOn) { Invoke-Qpx 'cdvdcontrol.exe' @('-d', $j.Drive.Path, '--spdread', 'off') | Out-Null; Add-RipLog 'SpeedRead turned back off.' }
    $logText = $(if (Test-Path -LiteralPath $j.Log) { Get-Content -LiteralPath $j.Log -Raw } else { '' })
    $bad = @([regex]::Matches($logText, '(?im)^.*(Failed to Read Sector|Unreadable|L-EC Uncorrectable).*$') | ForEach-Object { $_.Value.Trim() })
    $msg = switch ($code) { 0 { 'Rip finished successfully.' } 1 { 'ImgBurn could not start (no disc or drive not ready).' } 2 { 'Rip FAILED.' } 3 { 'Rip finished but VERIFY FAILED.' } default { "ImgBurn exited with code $code." } }
    Add-RipLog $msg
    if ($bad.Count) { Add-RipLog "$($bad.Count) read problem line(s) in the log:"; foreach ($b in ($bad | Select-Object -First 50)) { Add-RipLog "   $b" } }
    elseif ($code -eq 0) { Add-RipLog 'No unreadable sectors reported.' }
    if ($logText) { Add-RipLog '--- ImgBurn log ---'; $script:RipLog.AppendText(($logText -replace "(?<!`r)`n", "`r`n")) }
    $kind = $(if ($code -eq 0 -and -not $bad.Count) { 'info' } elseif ($code -eq 0) { 'warn' } else { 'bad' })
    Send-Notify 'Rip finished' "$([IO.Path]::GetFileName($j.Dest)): $msg" $kind
    Set-Status $msg $(if ($kind -eq 'info') { $C.Good } elseif ($kind -eq 'warn') { $C.Warn } else { $C.Bad })
})

# ---------------------------------------------------------------------------------------------
#  DVD PIPELINE tab (LiteLayer + DVDStyler + check + burn queue)
# ---------------------------------------------------------------------------------------------
function Find-DVDStyler {
    foreach ($p in @("$env:ProgramFiles\DVDStyler\bin\DVDStyler.exe", "${env:ProgramFiles(x86)}\DVDStyler\bin\DVDStyler.exe")) { if ($p -and (Test-Path $p)) { return $p } }
    return $null
}
$pipePanel = New-Object Windows.Forms.TableLayoutPanel
$pipePanel.Dock = 'Top'; $pipePanel.AutoSize = $true; $pipePanel.BackColor = $C.Panel
$pipePanel.Padding = New-Object Windows.Forms.Padding(14); $pipePanel.ColumnCount = 2
[void]$pipePanel.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 170)))
[void]$pipePanel.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))
function New-Row { $f = New-Object Windows.Forms.FlowLayoutPanel; $f.AutoSize = $true; $f.WrapContents = $false; return $f }

$rowProj = New-Row
$script:PipeProj = New-Text 640
$btnPipeProj = New-Btn 'Browse' 90
$rowProj.Controls.AddRange(@($script:PipeProj, $btnPipeProj))

$rowTitle = New-Row
$script:PipeTitle = New-Combo @() 330
$script:PipeRuntime = New-Text 90
$btnPipeDetect = New-Btn 'Detect runtime' 130
$rowTitle.Controls.AddRange(@($script:PipeTitle, (New-Lbl 'Runtime (h:mm:ss)'), $script:PipeRuntime, $btnPipeDetect))

$rowDisc = New-Row
$script:PipeTarget = New-Combo @('DVD9 (dual layer)', 'DVD5 (single layer)') 170
$script:PipeBitrate = New-Combo @('7000', 'Auto (fill the disc)', '4000', '5000', '6000', '6500', '7500', '8000') 160
$rowDisc.Controls.AddRange(@($script:PipeTarget, (New-Lbl 'Video kbps'), $script:PipeBitrate, (New-Lbl '7000 plus AC3 448 is your safe setting for the DV29.' $FontUI $C.Dim)))

$rowIso = New-Row
$script:PipeIso = New-Text 640
$btnPipeIso = New-Btn 'Browse' 90
$rowIso.Controls.AddRange(@($script:PipeIso, $btnPipeIso))

$rowSteps = New-Row
$btnStep1 = New-Btn '1  Prepare project' 150
$btnStep2 = New-Btn '2  Build ISO' 120
$btnStep3 = New-Btn '3  Check ISO' 120
$btnStep4 = New-Btn '4  Burn and scan' 140
$btnPipeAll = New-Btn 'Run all steps' 140 'primary'
$rowSteps.Controls.AddRange(@($btnStep1, $btnStep2, $btnStep3, $btnStep4, $btnPipeAll))

$script:PipeNote = New-Lbl 'In DVDStyler: keep 2 pass encoding on, and set its burn dialog to "Create ISO image" with the path above. Studio starts the build; close DVDStyler when it says the ISO is done and the pipeline carries on.' $FontUI $C.Warn
$script:PipeNote.MaximumSize = New-Object Drawing.Size(900, 0)
$script:PipeLL = New-Lbl '' $FontUI $C.Dim

foreach ($row in @(@('DVDStyler project', $rowProj), @('Title', $rowTitle), @('Disc', $rowDisc), @('ISO file', $rowIso), @('Steps', $rowSteps), @('', $script:PipeNote), @('LiteLayer', $script:PipeLL))) {
    $pipePanel.Controls.Add((New-Lbl $row[0] $FontBold)); $pipePanel.Controls.Add($row[1])
}
$script:PipeLog = New-Mono
$tabPipe.Controls.Add($script:PipeLog)
$tabPipe.Controls.Add($pipePanel)
function Add-PipeLog([string]$t) { $script:PipeLog.AppendText(('[{0:HH:mm:ss}] ' -f (Get-Date)) + $t + "`r`n") }
$script:Pipe = @{ RunAll = $false; Attempt = 0; Doc = $null; Titles = @(); Proc = $null; Start = $null }

function Get-PipeTarget { if ($script:PipeTarget.SelectedIndex -eq 0) { 'DVD9' } else { 'DVD5' } }
function Update-PipeIsoDefault {
    $p = $script:PipeProj.Text.Trim('"', ' ')
    if (-not $p) { return }
    $name = [IO.Path]::GetFileNameWithoutExtension($p)
    $script:PipeIso.Text = Join-Path ([IO.Path]::GetDirectoryName($p)) ("$name $(Get-PipeTarget).iso")
}
function Open-PipeProject([string]$Path) {
    if (-not $script:LiteLayerLoaded) { Add-PipeLog 'LiteLayer is not loaded, so projects cannot be prepared. See the LiteLayer line above.'; return }
    try {
        $script:Pipe.Doc = Read-DvdsProject $Path
        $script:Pipe.Titles = @(Get-ProjectTitles $script:Pipe.Doc)
        $script:PipeTitle.Items.Clear()
        foreach ($t in $script:Pipe.Titles) { [void]$script:PipeTitle.Items.Add("Title $($t.Index): $([IO.Path]::GetFileName($t.File))") }
        if ($script:PipeTitle.Items.Count) { $script:PipeTitle.SelectedIndex = 0 }
        $vb = $script:Pipe.Doc.DocumentElement.GetAttribute('videoBitrate')
        if ($vb) { $i = $script:PipeBitrate.Items.IndexOf($vb); if ($i -ge 0) { $script:PipeBitrate.SelectedIndex = $i } }
        $script:PipeTarget.SelectedIndex = $(if ($script:Pipe.Doc.DocumentElement.GetAttribute('capacity') -eq '1') { 0 } else { 0 })
        Update-PipeIsoDefault
        Add-PipeLog "Opened $Path with $($script:Pipe.Titles.Count) title(s)."
    } catch { Add-PipeLog ('Could not open the project: ' + $_.Exception.Message) }
}
function Get-PipeRuntimeSec {
    $t = $script:PipeRuntime.Text.Trim()
    if (-not $t) { return 0 }
    try { return (ConvertTo-Seconds $t) } catch { return 0 }
}
function Invoke-PipeDetect {
    $i = $script:PipeTitle.SelectedIndex
    if ($i -lt 0) { return $false }
    try {
        $f = Resolve-VideoPath $script:PipeProj.Text.Trim('"', ' ') $script:Pipe.Titles[$i].File
        Add-PipeLog "Reading the runtime of $f ..."
        $sec = Get-MediaRuntime $f
        $script:PipeRuntime.Text = (Format-Runtime $sec)
        Add-PipeLog "Runtime $($script:PipeRuntime.Text)"
        return $true
    } catch { Add-PipeLog $_.Exception.Message; return $false }
}

function Invoke-PipeStep1([double]$StartPct = 50.5, [double]$EndPct = 60, [double]$Interval = 5) {
    $proj = $script:PipeProj.Text.Trim('"', ' ')
    if (-not $script:Pipe.Doc) { Add-PipeLog 'Open a project first.'; return $false }
    $i = $script:PipeTitle.SelectedIndex
    $target = Get-PipeTarget
    $rt = Get-PipeRuntimeSec
    if ($target -eq 'DVD9' -and $rt -le 0) { if (-not (Invoke-PipeDetect)) { Add-PipeLog 'Type the runtime, it is needed to place the layer break cells.'; return $false }; $rt = Get-PipeRuntimeSec }
    $sel = [string]$script:PipeBitrate.SelectedItem
    $kbps = $(if ($sel -like 'Auto*') { 0 } else { [int]$sel })
    try {
        $backup = $proj + '.' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.bak'
        Copy-Item -LiteralPath $proj -Destination $backup
        $r = Set-ProjectLayout -Doc $script:Pipe.Doc -Vob $script:Pipe.Titles[$i].Node -Target $target -VideoKbps $kbps -RuntimeSec $rt -StartPct $StartPct -EndPct $EndPct -IntervalSec $Interval -RemoveOldCells $true
        Save-DvdsProject $script:Pipe.Doc $proj
        Add-PipeLog ("Step 1 done: saved for {0} at {1}. Chapters kept {2}, layer break cells added {3} ({4}% to {5}% every {6}s). Backup: {7}" -f $target, $sel, $r.Chapters, $r.Added, $StartPct, $EndPct, $Interval, [IO.Path]::GetFileName($backup))
        $script:Pipe.Doc = Read-DvdsProject $proj
        $script:Pipe.Titles = @(Get-ProjectTitles $script:Pipe.Doc)
        return $true
    } catch { Add-PipeLog ('Step 1 failed: ' + $_.Exception.Message); return $false }
}

$script:PipeTimer = New-Object Windows.Forms.Timer
$script:PipeTimer.Interval = 2000
function Invoke-PipeStep2 {
    $dvds = Find-DVDStyler
    $proj = $script:PipeProj.Text.Trim('"', ' ')
    if (-not $dvds) { Add-PipeLog 'DVDStyler was not found. Install it with: winget install AlexThuering.DVDStyler'; return }
    if (-not (Test-Path -LiteralPath $proj)) { Add-PipeLog 'Pick the project first.'; return }
    Add-PipeLog "Step 2: starting DVDStyler build of $([IO.Path]::GetFileName($proj))."
    Add-PipeLog 'When DVDStyler reports the ISO is finished, close DVDStyler. The pipeline then continues.'
    $script:Pipe.Start = Get-Date
    $script:Pipe.Proc = Start-Process -FilePath $dvds -ArgumentList @('-s', "`"$proj`"") -PassThru
    $script:PipeTimer.Start()
}
$script:PipeTimer.Add_Tick({
    $p = $script:Pipe.Proc
    if (-not $p) { $script:PipeTimer.Stop(); return }
    if (-not $p.HasExited) { Set-Status ("DVDStyler building... {0:hh\:mm\:ss}" -f ((Get-Date) - $script:Pipe.Start)) $C.Accent; return }
    $script:PipeTimer.Stop()
    $script:Pipe.Proc = $null
    $iso = $script:PipeIso.Text.Trim('"', ' ')
    $ok = (Test-Path -LiteralPath $iso) -and ((Get-Item -LiteralPath $iso).LastWriteTime -gt $script:Pipe.Start)
    if (-not $ok) {
        $dir = [IO.Path]::GetDirectoryName($script:PipeProj.Text.Trim('"', ' '))
        $new = Get-ChildItem -LiteralPath $dir -Filter '*.iso' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $script:Pipe.Start } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($new) { $script:PipeIso.Text = $new.FullName; $ok = $true; Add-PipeLog "Found the new ISO: $($new.Name)" }
    }
    if (-not $ok) { Add-PipeLog 'DVDStyler closed but no new ISO was found. Check that its burn dialog is set to create an ISO image, then run step 2 again.'; $script:Pipe.RunAll = $false; Send-Notify 'Pipeline stopped' 'DVDStyler closed without a new ISO.' 'bad'; return }
    Add-PipeLog 'Step 2 done: ISO built.'
    Send-Notify 'ISO built' ([IO.Path]::GetFileName($script:PipeIso.Text)) 'info'
    if ($script:Pipe.RunAll) { Invoke-PipeStep3 }
})

function Invoke-PipeStep3 {
    $iso = $script:PipeIso.Text.Trim('"', ' ')
    if (-not (Test-Path -LiteralPath $iso)) { Add-PipeLog 'The ISO file was not found.'; $script:Pipe.RunAll = $false; return $false }
    if (-not $script:LiteLayerLoaded) { Add-PipeLog 'LiteLayer is not loaded, so the ISO cannot be checked.'; $script:Pipe.RunAll = $false; return $false }
    Add-PipeLog "Step 3: checking $([IO.Path]::GetFileName($iso)) ..."
    try { $r = Get-IsoLayerBreakReport $iso } catch { Add-PipeLog ('Could not read the ISO: ' + $_.Exception.Message); $script:Pipe.RunAll = $false; return $false }
    Add-PipeLog ("{0}  ({1} GB, {2:N0} sectors)" -f $r.Verdict, $r.SizeGB, $r.TotalSectors)
    if ($r.Best) { Add-PipeLog ("Best layer break: sector {0:N0} (VTS {1}, cell {2}). In ImgBurn's layer break window, pick the entry at this sector." -f $r.Best.Lba, $r.Best.Vts, $r.Best.CellId); $script:Pipe.BestLba = $r.Best.Lba }
    if ($r.Status -ne 'ok') {
        if ($r.TotalSectors -gt $script:Dvd9Sectors) { Add-PipeLog 'Too big for DVD9. Lower the video bitrate in step 1 and rebuild.'; $script:Pipe.RunAll = $false; Send-Notify 'Pipeline stopped' 'ISO is too big for a dual layer DVD.' 'bad'; return $false }
        if ($script:Pipe.RunAll -and $script:Pipe.Attempt -lt 1) {
            $script:Pipe.Attempt++
            Add-PipeLog 'No valid layer break. Fixing the image first: widening the break window to 50.5% to 70% every 3 seconds, then rebuilding.'
            if (Invoke-PipeStep1 50.5 70 3) { Invoke-PipeStep2 }
            return $false
        }
        Add-PipeLog 'Not ready to burn. Fix the project (step 1 with a wider window) and rebuild.'
        $script:Pipe.RunAll = $false
        Send-Notify 'Pipeline stopped' 'No valid layer break in the ISO.' 'bad'
        return $false
    }
    if ($script:Pipe.RunAll) { Invoke-PipeStep4 }
    return $true
}

function Invoke-PipeStep4 {
    $iso = $script:PipeIso.Text.Trim('"', ' ')
    if (-not (Test-Path -LiteralPath $iso)) { Add-PipeLog 'The ISO file was not found.'; return }
    Add-QueueItem $iso
    Add-PipeLog "Step 4: added $([IO.Path]::GetFileName($iso)) to the burn queue and starting it."
    $script:Pipe.RunAll = $false
    $tabs.SelectedTab = $tabBurn
    if (-not $script:QueueRunning) { $btnBurn.PerformClick() }
}

$btnPipeProj.Add_Click({
    $dlg = New-Object Windows.Forms.OpenFileDialog
    $dlg.Filter = 'DVDStyler projects (*.dvds)|*.dvds'
    if (Test-Path 'U:\4k') { $dlg.InitialDirectory = 'U:\4k' }
    if ($dlg.ShowDialog() -eq 'OK') { $script:PipeProj.Text = $dlg.FileName; Open-PipeProject $dlg.FileName }
})
$btnPipeIso.Add_Click({
    $dlg = New-Object Windows.Forms.SaveFileDialog
    $dlg.Filter = 'ISO image (*.iso)|*.iso'; $dlg.OverwritePrompt = $false
    if ($script:PipeIso.Text) { $dlg.FileName = $script:PipeIso.Text }
    if ($dlg.ShowDialog() -eq 'OK') { $script:PipeIso.Text = $dlg.FileName }
})
$script:PipeTarget.Add_SelectedIndexChanged({ Update-PipeIsoDefault })
$btnPipeDetect.Add_Click({ [void](Invoke-PipeDetect) })
$btnStep1.Add_Click({ [void](Invoke-PipeStep1) })
$btnStep2.Add_Click({ $script:Pipe.RunAll = $false; Invoke-PipeStep2 })
$btnStep3.Add_Click({ $script:Pipe.RunAll = $false; [void](Invoke-PipeStep3) })
$btnStep4.Add_Click({ Invoke-PipeStep4 })
$btnPipeAll.Add_Click({
    if (-not $script:Pipe.Doc) { Add-PipeLog 'Open a project first.'; return }
    $script:Pipe.RunAll = $true; $script:Pipe.Attempt = 0
    Add-PipeLog 'Running all steps: prepare, build, check, burn and scan.'
    if (Invoke-PipeStep1) { Invoke-PipeStep2 } else { $script:Pipe.RunAll = $false }
})
$script:PipeLL.Text = $(if ($script:LiteLayerLoaded) { "Loaded from $($script:LiteLayerPath)" } else { "Not found at $($script:LiteLayerPath). Steps 1 and 3 need it." })
$script:PipeLL.ForeColor = $(if ($script:LiteLayerLoaded) { $C.Good } else { $C.Bad })

# ---------------------------------------------------------------------------------------------
#  Header actions and startup
# ---------------------------------------------------------------------------------------------
function Update-DriveList {
    Set-Status 'Scanning for drives...'
    $txt = Invoke-Qpx 'cdvdcontrol.exe' @('-l')
    $script:Drives = ConvertFrom-DriveList $txt
    $script:DriveCombo.Items.Clear()
    foreach ($d in $script:Drives) { [void]$script:DriveCombo.Items.Add("$($d.Path)   $($d.Vendor) $($d.Model)   fw $($d.Firmware)") }
    if (-not $script:Drives.Count) { Set-Status 'No drives found. Check cables and power, then click Rescan drives.' $C.Warn; return }
    $px = 0
    for ($i = 0; $i -lt $script:Drives.Count; $i++) { if ($script:Drives[$i].Vendor -match 'PLEXTOR') { $px = $i; break } }
    $script:DriveCombo.SelectedIndex = $px
}
$script:DriveCombo.Add_SelectedIndexChanged({
    Update-DriveInfo
    $isPx = ((Get-SelectedDrive).Vendor -match 'PLEXTOR')
    foreach ($ctl in @($setBtns.Controls) + @($asBtns.Controls)) { if ($ctl -is [Windows.Forms.Button]) { $ctl.Enabled = $isPx } }
    foreach ($cb in $script:SettingCombos.Values) { $cb.Enabled = $true }
    if ($isPx) {
        $script:SetBanner.Visible = $false
        Read-PlextorSettings
    } else {
        $script:SetBanner.Text = "The selected drive ($((Get-SelectedDrive).Vendor) $((Get-SelectedDrive).Model)) is not a Plextor. Pick the PX-760A in the Drive list at the top to change these settings."
        $script:SetBanner.Visible = $true
        $script:SetOut.Text = 'Plextor settings are only available for Plextor drives.'
    }
})
$btnRefresh.Add_Click({ Update-DriveList })
$btnEject.Add_Click({ $d = Get-SelectedDrive; if ($d) { Invoke-Qpx 'cdvdcontrol.exe' @('-d', $d.Path, '--eject') | Out-Null } })
$btnLoad.Add_Click({ $d = Get-SelectedDrive; if ($d) { Invoke-Qpx 'cdvdcontrol.exe' @('-d', $d.Path, '--load') | Out-Null } })

$script:BurnImgPath.Text = $(if (Find-ImgBurn) { Find-ImgBurn } else { 'Not found. Install with: winget install LIGHTNINGUK.ImgBurn' })

$form.Add_Shown({
    Update-History
    Update-DriveList
})
$form.Add_FormClosed({ try { $script:Tray.Visible = $false; $script:Tray.Dispose() } catch {} })
$form.Add_FormClosing({
    param($sender, $e)
    if ($script:Scan) {
        $r = [Windows.Forms.MessageBox]::Show('A scan is still running. Stop it and close?', $script:AppName, 'YesNo', 'Warning')
        if ($r -ne 'Yes') { $e.Cancel = $true; return }
        Set-Content -LiteralPath $script:Scan.StopFile -Value 'stop'
        try { $script:Scan.Proc.WaitForExit(15000) | Out-Null } catch {}
    }
})

Write-StudioLog 'Showing main window.'
[void]$form.ShowDialog()
Write-StudioLog 'Main window closed.'
