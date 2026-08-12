# TMC2 Mechanic - hands-on GUI.
# Portable WPF front end over the investigation engine. Read-only diagnostics;
# see CLAUDE.md and README.txt at the tool root.

param()

# WPF needs an STA thread; relaunch ourselves if the host isn't one.
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    Start-Process powershell.exe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-STA','-File', ('"{0}"' -f $PSCommandPath))
    exit
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

# --- Bootstrapping ----------------------------------------------------------
$Global:MechAppRoot = Split-Path -Parent $PSCommandPath
$Global:MechLogMemory = New-Object System.Collections.Generic.List[string]
$Global:MechLedger = New-Object System.Collections.Generic.List[string]

. (Join-Path $Global:MechAppRoot 'Modules\Common.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Network.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Printers.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\OfficeInstall.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Updates.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Power.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Performance.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\Disk.ps1')
. (Join-Path $Global:MechAppRoot 'Modules\BlueScreen.ps1')
. (Join-Path $Global:MechAppRoot 'Engine\AppProfiles.ps1')
. (Join-Path $Global:MechAppRoot 'Engine\Scrubber.ps1')
. (Join-Path $Global:MechAppRoot 'Engine\AiEscalation.ps1')
. (Join-Path $Global:MechAppRoot 'Engine\Engine.ps1')

$Global:MechDataFolder = Get-MechDataFolder
if ($Global:MechDataFolder) {
    $Global:MechLogFile = Join-Path (Join-Path $Global:MechDataFolder 'Logs') ("Mechanic_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
}
Write-MechLog ("TMC2 Mechanic v{0} GUI starting on {1}" -f $Global:MechVersion, $env:COMPUTERNAME)

class MechFinding {
    [string]$Severity
    [string]$Area
    [string]$Title
    [string]$Detail
    [string]$Fix
    [string]$Color
}

# --- Theme (follows the machine) -------------------------------------------
$dark = Test-MechDarkMode
if ($dark) {
    $T = @{ Bg='#1E1F22'; Panel='#2B2D31'; Fg='#E8EAED'; SubFg='#9AA0A6'; Border='#3C4043'; InputBg='#232529'; Accent='#3E6FB8'; ConsoleBg='#17181A'; ConsoleFg='#8AB4F8' }
} else {
    $T = @{ Bg='#F2F3F4'; Panel='#FFFFFF'; Fg='#1B2631'; SubFg='#5D6D7E'; Border='#D5D8DC'; InputBg='#FFFFFF'; Accent='#2E5E9E'; ConsoleBg='#1B2631'; ConsoleFg='#7FB3D5' }
}
$sevColors = @{ Problem = '#E74C3C'; Warning = '#E59866'; OK = '#58D68D'; Info = $T.SubFg }
if (-not $dark) { $sevColors = @{ Problem = '#C0392B'; Warning = '#B9770E'; OK = '#1E8449'; Info = '#5D6D7E' } }

$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="TMC2 Mechanic  -  Diagnose Only, Never Fixes"
        Width="1060" Height="820" WindowStartupLocation="CenterScreen"
        Background="$($T.Bg)" FontFamily="Segoe UI" FontSize="13">
  <Grid Margin="14">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="110"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="120"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <DockPanel Grid.Row="0" Margin="0,0,0,10">
      <TextBlock Text="TMC2 Mechanic" FontSize="22" FontWeight="Bold" Foreground="$($T.Fg)"/>
      <TextBlock x:Name="AdminBadge" Text="" FontSize="12" Foreground="$($T.SubFg)" Margin="12,10,0,0"/>
      <Button x:Name="SettingsButton" Content="Settings" Width="80" Height="26" HorizontalAlignment="Right" DockPanel.Dock="Right"/>
    </DockPanel>

    <StackPanel Grid.Row="1">
      <TextBlock Text="What's wrong? Describe it like the customer did:" Foreground="$($T.Fg)" Margin="0,0,0,4"/>
      <TextBox x:Name="ComplaintBox" Height="52" TextWrapping="Wrap" AcceptsReturn="True" VerticalScrollBarVisibility="Auto"
               Background="$($T.InputBg)" Foreground="$($T.Fg)" BorderBrush="$($T.Border)" Padding="6"/>
      <TextBlock x:Name="SharpenText" Text="" Foreground="$($T.Accent)" FontStyle="Italic" Margin="0,4,0,0" Visibility="Collapsed" TextWrapping="Wrap"/>
    </StackPanel>

    <StackPanel Grid.Row="2" Orientation="Horizontal" Margin="0,8,0,4">
      <Button x:Name="SuggestButton" Content="Match Symptoms" Width="130" Height="30"/>
      <Button x:Name="EverythingButton" Content="Check Everything" Width="130" Height="30" Margin="8,0,0,0"/>
      <TextBlock Text="How far back:" Foreground="$($T.Fg)" Margin="20,7,6,0"/>
      <ComboBox x:Name="LookbackCombo" Width="110" Height="28" SelectedIndex="0">
        <ComboBoxItem Content="7 days"/>
        <ComboBoxItem Content="30 days"/>
        <ComboBoxItem Content="All time"/>
      </ComboBox>
    </StackPanel>

    <WrapPanel Grid.Row="3" x:Name="AreaPanel" Margin="0,4,0,8"/>

    <DockPanel Grid.Row="4" Margin="0,0,0,8">
      <Button x:Name="RunButton" Content="INVESTIGATE" Width="170" Height="38" FontWeight="Bold" FontSize="14"
              Background="$($T.Accent)" Foreground="#FFFFFF" BorderBrush="$($T.Accent)"/>
      <Button x:Name="AskAiButton" Content="Ask Claude (AI Second Opinion)" Width="220" Height="38" Margin="10,0,0,0" IsEnabled="False"/>
      <ProgressBar x:Name="Progress" Height="16" Margin="14,10,0,10"/>
    </DockPanel>

    <Border Grid.Row="5" x:Name="VerdictBorder" Background="$($T.Panel)" BorderBrush="$($T.Border)" BorderThickness="1" CornerRadius="4" Padding="10" Margin="0,0,0,8">
      <TextBlock x:Name="VerdictText" Text="Verdict will appear here after an investigation." Foreground="$($T.SubFg)" FontSize="15" FontWeight="SemiBold" TextWrapping="Wrap"/>
    </Border>

    <Border Grid.Row="6" Background="$($T.ConsoleBg)" CornerRadius="4" Padding="4" Margin="0,0,0,8">
      <ListBox x:Name="ConsoleList" Background="Transparent" Foreground="$($T.ConsoleFg)" BorderThickness="0" FontFamily="Consolas" FontSize="12"/>
    </Border>

    <ListView Grid.Row="7" x:Name="FindingsList" Background="$($T.Panel)" Foreground="$($T.Fg)" BorderBrush="$($T.Border)">
      <ListView.ItemContainerStyle>
        <Style TargetType="ListViewItem">
          <Setter Property="Foreground" Value="{Binding Color}"/>
        </Style>
      </ListView.ItemContainerStyle>
      <ListView.View>
        <GridView>
          <GridViewColumn Header="Severity" Width="80" DisplayMemberBinding="{Binding Severity}"/>
          <GridViewColumn Header="Area" Width="150" DisplayMemberBinding="{Binding Area}"/>
          <GridViewColumn Header="Finding" Width="760" DisplayMemberBinding="{Binding Title}"/>
        </GridView>
      </ListView.View>
    </ListView>

    <TextBox Grid.Row="8" x:Name="DetailBox" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
             Background="$($T.InputBg)" Foreground="$($T.Fg)" BorderBrush="$($T.Border)" Margin="0,8,0,0"
             Text="Click a finding to see the evidence behind it." FontFamily="Consolas" FontSize="12"/>

    <DockPanel Grid.Row="9" Margin="0,10,0,0">
      <Button x:Name="OpenReportButton" Content="Open Report" Width="110" Height="28" IsEnabled="False"/>
      <Button x:Name="LedgerButton" Content="Everywhere I Looked" Width="150" Height="28" Margin="8,0,0,0" IsEnabled="False"/>
      <TextBlock Text="Read-only diagnostics. This tool never changes the computer and never touches customer documents or personal files."
                 Foreground="$($T.SubFg)" FontSize="11" Margin="16,7,0,0" TextWrapping="Wrap"/>
    </DockPanel>
  </Grid>
</Window>
"@

$Window = [Windows.Markup.XamlReader]::Parse($xaml)
foreach ($name in @('AdminBadge','SettingsButton','ComplaintBox','SharpenText','SuggestButton','EverythingButton','LookbackCombo','AreaPanel','RunButton','AskAiButton','Progress','VerdictBorder','VerdictText','ConsoleList','FindingsList','DetailBox','OpenReportButton','LedgerButton')) {
    Set-Variable -Name $name -Value $Window.FindName($name)
}

$isAdmin = Test-MechIsAdmin
if ($isAdmin) { $AdminBadge.Text = 'running with admin rights (full checks)' }
else { $AdminBadge.Text = 'NOT elevated - some checks will be limited' }

# Area checkboxes
$areaChecks = @{}
foreach ($key in $Global:MechAreas.Keys) {
    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.Content = $Global:MechAreas[$key].Name
    $cb.Margin = '0,2,18,2'
    $cb.Foreground = $T.Fg
    [void]$AreaPanel.Children.Add($cb)
    $areaChecks[$key] = $cb
}

# --- Small helpers ----------------------------------------------------------
function Update-UI {
    param([string]$Status)
    if ($Status) {
        [void]$ConsoleList.Items.Add(("{0:HH:mm:ss}  {1}" -f (Get-Date), $Status))
        $ConsoleList.ScrollIntoView($ConsoleList.Items[$ConsoleList.Items.Count - 1])
    }
    $Window.Dispatcher.Invoke([action]{}, [Windows.Threading.DispatcherPriority]::Background)
}

function Get-SelectedLookback {
    switch ($LookbackCombo.SelectedIndex) {
        0 { return 7 }
        1 { return 30 }
        default { return 0 }
    }
}

function Show-TextWindow {
    param([string]$Title, [string]$Text, [scriptblock]$OnApprove = $null, [string]$ApproveLabel = 'Approve and Send')
    $w = New-Object System.Windows.Window
    $w.Title = $Title; $w.Width = 760; $w.Height = 560
    $w.WindowStartupLocation = 'CenterOwner'; $w.Owner = $Window
    $w.Background = $T.Bg
    $grid = New-Object System.Windows.Controls.Grid
    $r1 = New-Object System.Windows.Controls.RowDefinition; $r1.Height = '*'
    $r2 = New-Object System.Windows.Controls.RowDefinition; $r2.Height = 'Auto'
    [void]$grid.RowDefinitions.Add($r1); [void]$grid.RowDefinitions.Add($r2)
    $tb = New-Object System.Windows.Controls.TextBox
    $tb.Text = $Text; $tb.IsReadOnly = $true; $tb.TextWrapping = 'Wrap'
    $tb.VerticalScrollBarVisibility = 'Auto'; $tb.FontFamily = 'Consolas'; $tb.FontSize = 12
    $tb.Background = $T.InputBg; $tb.Foreground = $T.Fg; $tb.Margin = '10'
    [System.Windows.Controls.Grid]::SetRow($tb, 0)
    [void]$grid.Children.Add($tb)
    $panel = New-Object System.Windows.Controls.StackPanel
    $panel.Orientation = 'Horizontal'; $panel.HorizontalAlignment = 'Right'; $panel.Margin = '10,0,10,10'
    [System.Windows.Controls.Grid]::SetRow($panel, 1)
    if ($OnApprove) {
        $ok = New-Object System.Windows.Controls.Button
        $ok.Content = $ApproveLabel; $ok.Width = 160; $ok.Height = 30; $ok.Margin = '0,0,8,0'
        $ok.Add_Click({ $w.Tag = 'approved'; $w.Close() }.GetNewClosure())
        [void]$panel.Children.Add($ok)
    }
    $close = New-Object System.Windows.Controls.Button
    $close.Content = 'Close'; $close.Width = 90; $close.Height = 30
    $close.Add_Click({ $w.Close() }.GetNewClosure())
    [void]$panel.Children.Add($close)
    [void]$grid.Children.Add($panel)
    $w.Content = $grid
    [void]$w.ShowDialog()
    if ($OnApprove -and $w.Tag -eq 'approved') { & $OnApprove }
}

function Show-SettingsWindow {
    $settings = Get-MechSettings
    $current = Unprotect-MechSecret $settings.AnthropicApiKeyObfuscated
    $w = New-Object System.Windows.Window
    $w.Title = 'Settings'; $w.Width = 560; $w.Height = 220
    $w.WindowStartupLocation = 'CenterOwner'; $w.Owner = $Window; $w.Background = $T.Bg
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = '14'
    $lbl = New-Object System.Windows.Controls.TextBlock
    $lbl.Text = 'Anthropic API key (for the AI second opinion). Stored disguised, not encrypted.'
    $lbl.Foreground = $T.Fg; $lbl.TextWrapping = 'Wrap'; $lbl.Margin = '0,0,0,6'
    [void]$sp.Children.Add($lbl)
    $keyBox = New-Object System.Windows.Controls.TextBox
    $keyBox.Text = $current; $keyBox.Height = 26
    $keyBox.Background = $T.InputBg; $keyBox.Foreground = $T.Fg
    [void]$sp.Children.Add($keyBox)
    $status = New-Object System.Windows.Controls.TextBlock
    $status.Text = ''; $status.Foreground = $T.SubFg; $status.Margin = '0,8,0,0'
    $save = New-Object System.Windows.Controls.Button
    $save.Content = 'Save'; $save.Width = 90; $save.Height = 28; $save.Margin = '0,12,0,0'; $save.HorizontalAlignment = 'Left'
    $save.Add_Click({
        $settings.AnthropicApiKeyObfuscated = Protect-MechSecret ($keyBox.Text.Trim())
        if (Save-MechSettings -Settings $settings) { $status.Text = 'Saved.' } else { $status.Text = 'Could not save (drive write-protected?). See the log.' }
    }.GetNewClosure())
    [void]$sp.Children.Add($save)
    [void]$sp.Children.Add($status)
    $w.Content = $sp
    [void]$w.ShowDialog()
}

# --- State ------------------------------------------------------------------
$script:LastInvestigation = $null
$script:LastReportPath = $null

function Update-FindingsView {
    param($Investigation)
    $FindingsList.Items.Clear()
    $order = @{ Problem = 0; Warning = 1; Info = 2; OK = 3 }
    foreach ($fi in ($Investigation.Findings | Sort-Object { $order[$_.Severity] })) {
        $item = [MechFinding]::new()
        $item.Severity = $fi.Severity; $item.Area = $fi.Area; $item.Title = $fi.Title
        $item.Detail = $fi.Detail; $item.Color = $sevColors[$fi.Severity]
        if ($fi.PSObject.Properties['Fix'] -and $fi.Fix) { $item.Fix = $fi.Fix }
        [void]$FindingsList.Items.Add($item)
    }
}

function Write-ReportAndRefresh {
    if (-not $script:LastInvestigation) { return }
    $reportFolder = Join-Path $Global:MechDataFolder 'Reports'
    $script:LastReportPath = New-MechReport -Investigation $script:LastInvestigation -ReportFolder $reportFolder
    if ($script:LastReportPath) {
        $OpenReportButton.IsEnabled = $true
        Update-UI ("Report saved: {0}" -f $script:LastReportPath)
    } else {
        Update-UI 'Could not save the report (see log).'
    }
}

# --- Wire up ----------------------------------------------------------------
$SettingsButton.Add_Click({ Show-SettingsWindow })

$SuggestButton.Add_Click({
    $complaint = $ComplaintBox.Text
    if ([string]::IsNullOrWhiteSpace($complaint)) {
        $SharpenText.Text = 'Type what the customer reported first, then hit Match Symptoms.'
        $SharpenText.Visibility = 'Visible'
        return
    }
    $suggestion = Get-SuggestedAreas -Complaint $complaint
    foreach ($key in $areaChecks.Keys) { $areaChecks[$key].IsChecked = ($suggestion.Areas -contains $key) }
    $apps = Get-DetectedApps -Complaint $complaint
    if ($suggestion.Areas.Count -eq 0 -and $apps.Count -eq 0) {
        $SharpenText.Text = "I didn't recognize anything in that. Try rephrasing with the symptom (e.g. 'no internet', 'printer offline', 'QuickBooks loses connection')."
        $SharpenText.Visibility = 'Visible'
        return
    }
    $msg = 'Suggested: ' + (($suggestion.Areas | ForEach-Object { $Global:MechAreas[$_].Name }) -join ', ')
    if ($apps.Count -gt 0) { $msg += '  +  app specialist: ' + (($apps | ForEach-Object { $_.Name }) -join ', ') }
    $sharpen = Get-SharpeningQuestion -Complaint $complaint -AreaKeys $suggestion.Areas
    if ($sharpen) { $msg += "`nQuick question (add the answer to the description if useful): " + $sharpen }
    $SharpenText.Text = $msg
    $SharpenText.Visibility = 'Visible'
})

$EverythingButton.Add_Click({
    foreach ($key in $areaChecks.Keys) { $areaChecks[$key].IsChecked = $true }
    $SharpenText.Text = 'Full workup selected: every area will be checked.'
    $SharpenText.Visibility = 'Visible'
})

$RunButton.Add_Click({
    $selected = @($areaChecks.Keys | Where-Object { $areaChecks[$_].IsChecked })
    $complaint = $ComplaintBox.Text
    if ($selected.Count -eq 0) {
        if (-not [string]::IsNullOrWhiteSpace($complaint)) {
            $suggestion = Get-SuggestedAreas -Complaint $complaint
            $selected = $suggestion.Areas
            foreach ($key in $areaChecks.Keys) { $areaChecks[$key].IsChecked = ($selected -contains $key) }
        }
        if ($selected.Count -eq 0) {
            $SharpenText.Text = 'Nothing to check yet: describe the problem or tick some areas (or use Check Everything).'
            $SharpenText.Visibility = 'Visible'
            return
        }
    }
    $RunButton.IsEnabled = $false; $AskAiButton.IsEnabled = $false
    $ConsoleList.Items.Clear(); $FindingsList.Items.Clear()
    $DetailBox.Text = ''; $Progress.Value = 0
    $VerdictText.Text = 'Investigating...'; $VerdictText.Foreground = $T.SubFg
    Update-UI 'Investigation starting.'
    try {
        $inv = Invoke-Investigation -Complaint $complaint -AreaKeys $selected -LookbackDays (Get-SelectedLookback) `
            -OnStatus { param($m) Update-UI $m } `
            -OnProgress { param($p) $Progress.Value = $p; $Window.Dispatcher.Invoke([action]{}, [Windows.Threading.DispatcherPriority]::Background) }
        # Guard against callback output polluting the return value
        $inv = @($inv) | Select-Object -Last 1
        $script:LastInvestigation = $inv
        Update-FindingsView -Investigation $inv
        $VerdictText.Text = $inv.Verdict
        if ($inv.VerdictSeverity -eq 'Problem') { $VerdictText.Foreground = $sevColors['Problem'] }
        elseif ($inv.VerdictSeverity -eq 'Warning') { $VerdictText.Foreground = $sevColors['Warning'] }
        else { $VerdictText.Foreground = $T.Fg }
        $LedgerButton.IsEnabled = $true
        $AskAiButton.IsEnabled = $true
        Write-ReportAndRefresh
        if ($inv.VerdictSeverity -eq 'Inconclusive') {
            Update-UI 'Local checks came up empty. The Ask Claude button will send scrubbed evidence for a smarter opinion (you approve first).'
        }
        Update-UI 'Done.'
    } catch {
        Write-MechLog ("Investigation crashed: " + $_.Exception.ToString())
        Update-UI ("Something went wrong: " + $_.Exception.Message)
    } finally {
        $RunButton.IsEnabled = $true
    }
})

$FindingsList.Add_SelectionChanged({
    $sel = $FindingsList.SelectedItem
    if ($sel) {
        $text = $sel.Title
        if (-not [string]::IsNullOrWhiteSpace($sel.Detail)) { $text += "`r`n" + ('-' * 60) + "`r`n" + $sel.Detail }
        if (-not [string]::IsNullOrWhiteSpace($sel.Fix)) { $text += "`r`n`r`nTRY THIS (suggestion only, nothing was changed):`r`n" + $sel.Fix }
        $DetailBox.Text = $text
    }
})

$OpenReportButton.Add_Click({
    if ($script:LastReportPath -and (Test-Path $script:LastReportPath)) { Start-Process $script:LastReportPath }
})

$LedgerButton.Add_Click({
    if ($script:LastInvestigation) {
        $text = "Everything this run read (and nothing else):`r`n`r`n" + (($script:LastInvestigation.Ledger | ForEach-Object { ' - ' + $_ }) -join "`r`n")
        $text += "`r`n`r`nNever touched: documents, email content, browser history, photos, downloads, or any other customer files."
        Show-TextWindow -Title 'Everywhere I Looked' -Text $text
    }
})

$AskAiButton.Add_Click({
    if (-not $script:LastInvestigation) { return }
    $settings = Get-MechSettings
    $apiKey = Unprotect-MechSecret $settings.AnthropicApiKeyObfuscated
    if ([string]::IsNullOrWhiteSpace($apiKey)) {
        Update-UI 'No API key saved yet. Opening Settings.'
        Show-SettingsWindow
        $settings = Get-MechSettings
        $apiKey = Unprotect-MechSecret $settings.AnthropicApiKeyObfuscated
        if ([string]::IsNullOrWhiteSpace($apiKey)) { return }
    }
    Update-UI 'Preparing scrubbed evidence for Claude...'
    $scrubMap = Get-ScrubMap
    $payload = Build-AiPayloadText -Complaint $script:LastInvestigation.Complaint -Findings $script:LastInvestigation.Findings -Timeline $script:LastInvestigation.Timeline -ScrubMap $scrubMap
    $header = "REVIEW BEFORE SENDING`r`nThis exact text (and nothing else) will be sent to Claude over the internet.`r`nUsernames, machine name, domain, and email addresses have been scrubbed.`r`n" + ('=' * 70) + "`r`n`r`n"
    Show-TextWindow -Title 'Approve AI Escalation' -Text ($header + $payload) -ApproveLabel 'Approve and Send' -OnApprove {
        Update-UI 'Sending to Claude... (this can take a minute or two)'
        $ai = Invoke-AiEscalation -ScrubbedPayload $payload -ApiKey $apiKey -Model $settings.Model -MaxTokens $settings.MaxAiTokens
        if ($ai -and $ai.Success) {
            $script:LastInvestigation.AiResult = $ai
            $VerdictText.Text = 'AI: ' + $ai.Verdict
            $VerdictText.Foreground = $T.Fg
            $item = [MechFinding]::new()
            $item.Severity = 'Info'; $item.Area = 'AI Opinion'; $item.Title = $ai.Verdict
            $item.Detail = $ai.Explanation + "`r`n`r`nLikely causes:`r`n - " + ($ai.LikelyCauses -join "`r`n - ") + "`r`n`r`nNext steps:`r`n 1. " + ($ai.NextSteps -join "`r`n 2. ")
            $item.Color = $T.Accent
            $FindingsList.Items.Insert(0, $item)
            Update-UI ("Claude answered (confidence: {0}). Report updated." -f $ai.Confidence)
            Write-ReportAndRefresh
        } else {
            $err = 'unknown error'
            if ($ai -and $ai.Error) { $err = $ai.Error }
            Update-UI ("AI escalation failed: {0}" -f $err)
        }
    }
})

Update-UI ("Ready. Reports and history live in: {0}" -f $Global:MechDataFolder)
[void]$Window.ShowDialog()
Write-MechLog 'GUI closed.'
