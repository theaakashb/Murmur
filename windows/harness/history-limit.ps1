# The History limits in the real app. 50 MB: under 30 days the oldest entries go, at launch and once a minute; under Forever nothing goes and Settings warns.
# Time: an entry older than 30 days goes within a minute, and choosing a shorter time in Settings asks before it deletes.
# Dictation audio kept for retry goes after 24 hours, also by the minute timer.
# Throwaway data folders with invented text only; needs a desktop session. Runs in the Windows port workflow: pwsh history-limit.ps1 -Exe <Murmur.exe>
param([Parameter(Mandatory)][string]$Exe, [string]$Screenshot)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
$root = Join-Path ([IO.Path]::GetTempPath()) "murmur-history-limit-$([guid]::NewGuid().ToString('N'))"
$env:MURMUR_TEST_EVENTS = '1'
$started = @()
$text = 'a' * 1000000

function Wait-For([string]$what, [scriptblock]$test, [int]$seconds = 30) {
    $end = (Get-Date).AddSeconds($seconds)
    while (!(& $test)) { if ((Get-Date) -gt $end) { throw "timed out: $what" }; Start-Sleep -Milliseconds 200 }
}
function Assert($ok, [string]$what) { if (!$ok) { throw "FAIL: $what" }; Write-Host "ok: $what" }
# One entry of about 1 MB; dates count in seconds from 2001. The bulk is not in rawText: Settings compares its words, and one 1 MB word takes about a second.
function Add-Entry([string]$name, [int]$hoursAgo, [string]$bulk = $text) {
    $id = [guid]::NewGuid().ToString().ToUpperInvariant()
    $at = [long]([DateTime]::UtcNow.AddHours(-$hoursAgo) - [DateTime]::new(2001, 1, 1)).TotalSeconds
    [IO.File]::WriteAllText("$root\$name\history\$id.json", "{`"id`":`"$id`",`"recordedAt`":$at,`"rawText`":`"synthetic entry`",`"finalText`":`"Synthetic entry`",`"insertionStatus`":`"verified`",`"cleanupRejectedOutput`":`"$bulk`"}")
    $id
}
# 55 entries, oldest first, and a diagnostic recording that must not count.
function New-Data([string]$name, [string]$retention) {
    $null = New-Item -ItemType Directory -Force "$root\$name\history\recordings"
    [IO.File]::WriteAllText("$root\$name\settings.json", "{`"retention`":`"$retention`"}")
    [IO.File]::WriteAllBytes("$root\$name\history\recordings\a.wav", [byte[]]::new(20MB))
    55..1 | ForEach-Object { Add-Entry $name $_ }
}
function Test-Entry([string]$name, [string]$id) { Test-Path "$root\$name\history\$id.json" }
function Start-Murmur([string]$name, [string[]]$arguments) {
    $env:MURMUR_DATA_DIR = "$root\$name"
    $p = if ($arguments) { Start-Process $Exe $arguments -PassThru } else { Start-Process $Exe -PassThru }
    $script:started += $p
    Wait-For "$name ready" { (Test-Path "$root\$name\diagnostics\events.jsonl") -and (Select-String -Path "$root\$name\diagnostics\events.jsonl" -Pattern '"event":"ready"' -Quiet) } 60
    $p
}
# A meeting 40 days old; the date counts as in Add-Entry. Returns its file.
function Add-OldMeeting([string]$name) {
    $null = New-Item -ItemType Directory -Force "$root\$name\history\meetings"
    $id = [guid]::NewGuid().ToString()
    $at = [long]([DateTime]::UtcNow.AddDays(-40) - [DateTime]::new(2001, 1, 1)).TotalSeconds
    $meeting = @{ id = $id; recordedAt = $at; source = @{ name = 'Zoom'; bundleID = 'zoom'; allApps = $false; micOnly = $false }; seconds = 5; lines = @(); myNotes = ''; gaps = @(); finished = $true }
    [IO.File]::WriteAllText("$root\$name\history\meetings\$id.json", (ConvertTo-Json $meeting -Depth 6 -Compress))
    "$root\$name\history\meetings\$id.json"
}
# Invented dictation audio kept for retry. Returns its file.
function Add-Audio([string]$name, [int]$hoursAgo) {
    $path = "$root\$name\retry-audio\$([guid]::NewGuid().ToString().ToUpperInvariant()).wav"
    [IO.File]::WriteAllBytes($path, [byte[]]::new(1000))
    [IO.File]::SetLastWriteTimeUtc($path, [DateTime]::UtcNow.AddHours(-$hoursAgo))
    $path
}
function Get-Named([string]$name) {
    @([Windows.Automation.AutomationElement]::RootElement.FindAll('Children', $byProcess) | ForEach-Object { $_.FindAll('Descendants', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $name)) } | ForEach-Object { $_ })
}
# The first element with this name that can do this: a label may have the same name as its control.
function Get-Control([string]$name, $pattern) {
    Wait-For "`"$name`" is shown" { $script:control = $null; foreach ($e in Get-Named $name) { $found = $null; if ($e.TryGetCurrentPattern($pattern, [ref]$found)) { $script:control = $found; break } }; $control }
    $control
}
function Select-Retention([string]$label) {
    (Get-Control 'Keep transcripts for' ([Windows.Automation.ExpandCollapsePattern]::Pattern)).Expand()
    (Get-Control $label ([Windows.Automation.SelectionItemPattern]::Pattern)).Select()
}
function Save-Screen([string]$path) {
    Start-Sleep 1
    $size = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $image = [Drawing.Bitmap]::new($size.Width, $size.Height)
    [Drawing.Graphics]::FromImage($image).CopyFromScreen(0, 0, 0, 0, $size.Size)
    $image.Save([IO.Path]::GetFullPath($path, $PWD.Path))
}
function Find-Element($from, [string]$name) {
    $from.FindFirst('Descendants', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $name))
}

try {
    # Started first, so its minute timer has run too when the last check looks.
    $kept = New-Data 'forever' 'forever'
    $oldEntry = Add-Entry 'forever' (40 * 24) 'x'
    $oldMeeting = Add-OldMeeting 'forever'
    $p = Start-Murmur 'forever' @('--settings')
    $byProcess = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty, $p.Id)
    Wait-For 'the Privacy & Storage pane is listed' { $script:item = [Windows.Automation.AutomationElement]::RootElement.FindAll('Children', $byProcess) | ForEach-Object { Find-Element $_ 'Privacy & Storage' } | Select-Object -First 1; $script:item }
    $item.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    $warning = 'History uses 52.5 MB, above the 50.0 MB limit. With Forever retention, Murmur does not remove old entries. Delete entries or choose a shorter retention period.'
    Wait-For 'Settings shows the warning' { [Windows.Automation.AutomationElement]::RootElement.FindAll('Children', $byProcess) | Where-Object { Find-Element $_ $warning } }
    Assert $true "Forever: Settings says `"$warning`""
    if ($Screenshot) { Save-Screen $Screenshot }

    $ids = New-Data 'finite' '30-days'
    $null = Start-Murmur 'finite'
    $gone = @($ids | Where-Object { !(Test-Entry 'finite' $_) })
    Assert (($gone -join ' ') -eq ($ids[0..2] -join ' ')) '30 days: at launch the three oldest of 55 entries go, and no other'
    Assert (Test-Path "$root\finite\history\recordings\a.wav") 'the diagnostic recording stays'
    # Far below 50 MB, so only the time limit can remove anything here.
    $null = New-Item -ItemType Directory -Force "$root\small\history"
    [IO.File]::WriteAllText("$root\small\settings.json", '{"retention":"30-days"}')
    $recent = Add-Entry 'small' (29 * 24) 'x'
    $null = Start-Murmur 'small'
    $expired = Add-Entry 'small' (31 * 24) 'x'
    $oldAudio = Add-Audio 'small' 25
    $recentAudio = Add-Audio 'small' 23
    $older = Add-Entry 'finite' 90
    Wait-For 'the minute timer removes an entry over the limit' { !(Test-Entry 'finite' $older) } 75
    Assert ((Get-ChildItem "$root\finite\history\*.json").Count -eq 52) '30 days: the minute timer removes only the oldest entry once History is over the limit again'
    Wait-For 'the minute timer removes an entry older than 30 days' { !(Test-Entry 'small' $expired) } 75
    Assert (Test-Entry 'small' $recent) '30 days: the minute timer removes an entry of 31 days and keeps one of 29'
    Wait-For 'the minute timer removes retry audio older than 24 hours' { !(Test-Path $oldAudio) } 75
    Assert (Test-Path $recentAudio) 'the minute timer removes retry audio of 25 hours and keeps that of 23'
    Assert (!(@($kept) + $oldEntry | Where-Object { !(Test-Entry 'forever' $_) }) -and (Test-Path $oldMeeting)) 'Forever: nothing is deleted, at launch or by the minute timer'

    # A shorter time asks first. Cancel puts the choice back, or choosing it again would not ask again.
    $question = 'Delete 1 expired transcript and 1 meeting?'
    Select-Retention '30 days'
    Wait-For 'Settings asks before it deletes' { (Get-Named $question).Count -gt 0 }
    if ($Screenshot) { Save-Screen ($Screenshot -replace '\.png$', '-question.png') }
    (Get-Control 'Cancel' ([Windows.Automation.InvokePattern]::Pattern)).Invoke()
    Wait-For 'the question closes' { (Get-Named $question).Count -eq 0 }
    Start-Sleep 1
    Assert ((Test-Entry 'forever' $oldEntry) -and (Test-Path $oldMeeting) -and (Get-Content "$root\forever\settings.json" -Raw) -match '"retention":\s*"forever"') 'Cancel deletes nothing and keeps Forever'
    Select-Retention '30 days'
    Wait-For 'Settings asks again' { (Get-Named $question).Count -gt 0 }
    (Get-Control 'Apply and Delete' ([Windows.Automation.InvokePattern]::Pattern)).Invoke()
    Wait-For 'the expired dictation and meeting go' { !(Test-Entry 'forever' $oldEntry) -and !(Test-Path $oldMeeting) } 10
    Assert (Test-Entry 'forever' $kept[-1]) 'Apply and Delete removes the expired dictation and meeting, and the newest entry stays'
} finally {
    $started | Where-Object { !$_.HasExited } | Stop-Process -Force
    Remove-Item Env:MURMUR_DATA_DIR, Env:MURMUR_TEST_EVENTS
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
