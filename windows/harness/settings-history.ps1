# Settings opens at once over a long History, and the Dictionary page fills in its suggestions when they are ready.
# Throwaway data folder with 20,000 invented entries; needs a desktop session. Runs in the Windows port workflow: pwsh settings-history.ps1 -Exe <Murmur.exe>
param([Parameter(Mandatory)][string]$Exe, [string]$Screenshots)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
$root = Join-Path ([IO.Path]::GetTempPath()) "murmur-settings-history-$([guid]::NewGuid().ToString('N'))"
$env:MURMUR_TEST_EVENTS = '1'
$env:MURMUR_DATA_DIR = $root
$p = $null

function Wait-For([string]$what, [scriptblock]$test, [int]$seconds = 60) {
    $end = (Get-Date).AddSeconds($seconds)
    while (!(& $test)) { if ((Get-Date) -gt $end) { throw "timed out: $what" }; Start-Sleep -Milliseconds 50 }
}
function Assert($ok, [string]$what) { if (!$ok) { throw "FAIL: $what" }; Write-Host "ok: $what" }
function Get-Named([string]$name) {
    $byProcess = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty, $p.Id)
    $byName = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $name)
    @([Windows.Automation.AutomationElement]::RootElement.FindAll('Children', $byProcess) | ForEach-Object { $_.FindAll('Descendants', $byName) } | ForEach-Object { $_ })
}
# The first element with this name that can do this: a label may have the same name as its control.
function Get-Control([string]$name, $pattern) {
    Wait-For "`"$name`" is shown" { $script:control = $null; foreach ($e in Get-Named $name) { $found = $null; if ($e.TryGetCurrentPattern($pattern, [ref]$found)) { $script:control = $found; break } }; $control }
    $control
}
function Invoke-Named([string]$name) { (Get-Control $name ([Windows.Automation.InvokePattern]::Pattern)).Invoke() }
function Save-Screen([string]$name) {
    if (!$Screenshots) { return }
    Start-Sleep 1
    $null = New-Item -ItemType Directory -Force $Screenshots
    $size = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $image = [Drawing.Bitmap]::new($size.Width, $size.Height)
    [Drawing.Graphics]::FromImage($image).CopyFromScreen(0, 0, 0, 0, $size.Size)
    $image.Save((Join-Path (Resolve-Path $Screenshots) "$name.png"))
}

try {
    $null = New-Item -ItemType Directory -Force "$root\history"
    [IO.File]::WriteAllText("$root\settings.json", '{"retention":"forever"}')
    $words = 'the meeting about next week moved because several people asked for more time and we should send them a short note with every open question before lunch so nobody has to guess what happens after that'.Split(' ')
    $random = [Random]::new(1)
    $now = [long]([DateTime]::UtcNow - [DateTime]::new(2001, 1, 1)).TotalSeconds
    foreach ($n in 1..20000) {
        $id = [guid]::NewGuid().ToString().ToUpperInvariant()
        $text = (1..40 | ForEach-Object { $words[$random.Next($words.Length)] }) -join ' '
        $raw = $final = $text
        if ($n -le 5) { $raw = "$text kubernetis"; $final = "$text Kubernetes" }
        [IO.File]::WriteAllText("$root\history\$id.json", "{`"id`":`"$id`",`"recordedAt`":$($now - $n * 60),`"rawText`":`"$raw`",`"finalText`":`"$final`",`"insertionStatus`":`"verified`"}")
    }

    $p = Start-Process $Exe '--home' -PassThru
    Wait-For 'Home is shown' { (Get-Named 'SETTINGS').Count -gt 0 } 120
    Start-Sleep 3
    # The window answers UI Automation only while its UI thread is free, so this is the time a person waits.
    $open = Get-Control 'SETTINGS' ([Windows.Automation.InvokePattern]::Pattern)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $open.Invoke()
    Wait-For 'Settings opens' { (Get-Named 'Privacy & Storage').Count -gt 0 }
    $opened = $watch.Elapsed.TotalSeconds
    Invoke-Named 'Writing'
    Invoke-Named 'Dictionary'
    (Get-Control 'Preferred spelling' ([Windows.Automation.ValuePattern]::Pattern)).SetValue('Zorvix')
    $typed = $watch.Elapsed.TotalSeconds
    $early = (Get-Named 'Dismiss kubernetis').Count -eq 0
    Wait-For 'the suggestion is shown' { (Get-Named 'Dismiss kubernetis').Count -eq 1 }
    Write-Host ('Settings after {0:0.0} s, text typed on the Dictionary page after {1:0.0} s ({2} the suggestions), suggestions after {3:0.0} s' -f $opened, $typed, $(if ($early) { 'before' } else { 'after' }), $watch.Elapsed.TotalSeconds)
    Save-Screen 'settings-history-suggested'
    Assert ($opened -lt 2) 'Settings opens at once over 20,000 History entries'
    Assert ((Get-Control 'Preferred spelling' ([Windows.Automation.ValuePattern]::Pattern)).Current.Value -eq 'Zorvix') 'the suggestions arrive without clearing what was typed'

    Invoke-Named 'Dismiss kubernetis'
    Wait-For 'the dismissed suggestion goes' { (Get-Named 'Dismiss kubernetis').Count -eq 0 }
    Start-Sleep 10
    Assert ((Get-Named 'Dismiss kubernetis').Count -eq 0 -and (Get-Named 'Preferred spelling').Count -gt 0) 'a dismissed suggestion stays away'
} finally {
    if ($p -and !$p.HasExited) { $p | Stop-Process -Force }
    Remove-Item Env:MURMUR_DATA_DIR, Env:MURMUR_TEST_EVENTS
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
