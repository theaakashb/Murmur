# The 50 MB History limit in the real app: under 30 days the oldest entries go, at launch and once a minute; under Forever nothing goes and Settings warns.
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
function Add-Entry([string]$name, [int]$hoursAgo) {
    $id = [guid]::NewGuid().ToString().ToUpperInvariant()
    $at = [long]([DateTime]::UtcNow.AddHours(-$hoursAgo) - [DateTime]::new(2001, 1, 1)).TotalSeconds
    [IO.File]::WriteAllText("$root\$name\history\$id.json", "{`"id`":`"$id`",`"recordedAt`":$at,`"rawText`":`"synthetic entry`",`"finalText`":`"Synthetic entry`",`"insertionStatus`":`"verified`",`"cleanupRejectedOutput`":`"$text`"}")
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
function Find-Element($from, [string]$name) {
    $from.FindFirst('Descendants', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $name))
}

try {
    # Started first, so its minute timer has run too when the last check looks.
    $kept = New-Data 'forever' 'forever'
    $p = Start-Murmur 'forever' @('--settings')
    $byProcess = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty, $p.Id)
    Wait-For 'the Privacy & Storage pane is listed' { $script:item = [Windows.Automation.AutomationElement]::RootElement.FindAll('Children', $byProcess) | ForEach-Object { Find-Element $_ 'Privacy & Storage' } | Select-Object -First 1; $script:item }
    $item.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    $warning = 'History uses 52.5 MB, above the 50.0 MB limit. With Forever retention, Murmur does not remove old entries. Delete entries or choose a shorter retention period.'
    Wait-For 'Settings shows the warning' { [Windows.Automation.AutomationElement]::RootElement.FindAll('Children', $byProcess) | Where-Object { Find-Element $_ $warning } }
    Assert $true "Forever: Settings says `"$warning`""
    if ($Screenshot) {
        Start-Sleep 1
        $size = [Windows.Forms.Screen]::PrimaryScreen.Bounds
        $image = [Drawing.Bitmap]::new($size.Width, $size.Height)
        [Drawing.Graphics]::FromImage($image).CopyFromScreen(0, 0, 0, 0, $size.Size)
        $image.Save([IO.Path]::GetFullPath($Screenshot, $PWD.Path))
    }

    $ids = New-Data 'finite' '30-days'
    $null = Start-Murmur 'finite'
    $gone = @($ids | Where-Object { !(Test-Entry 'finite' $_) })
    Assert (($gone -join ' ') -eq ($ids[0..2] -join ' ')) '30 days: at launch the three oldest of 55 entries go, and no other'
    Assert (Test-Path "$root\finite\history\recordings\a.wav") 'the diagnostic recording stays'
    $older = Add-Entry 'finite' 90
    Wait-For 'the minute timer removes an entry over the limit' { !(Test-Entry 'finite' $older) } 75
    Assert ((Get-ChildItem "$root\finite\history\*.json").Count -eq 52) '30 days: the minute timer removes only the oldest entry once History is over the limit again'
    Assert (!($kept | Where-Object { !(Test-Entry 'forever' $_) })) 'Forever: nothing is deleted, at launch or by the minute timer'
} finally {
    $started | Where-Object { !$_.HasExited } | Stop-Process -Force
    Remove-Item Env:MURMUR_DATA_DIR, Env:MURMUR_TEST_EVENTS
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
