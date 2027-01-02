# After Delete All Data the open Settings shows the data as it is now, and adding a dictionary word does not bring the deleted ones back.
# Throwaway data folder with invented words; needs a desktop session. Runs in the Windows port workflow: pwsh delete-all.ps1 -Exe <Murmur.exe>
param([Parameter(Mandatory)][string]$Exe, [string]$Screenshots)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
$root = Join-Path ([IO.Path]::GetTempPath()) "murmur-delete-all-$([guid]::NewGuid().ToString('N'))"
$env:MURMUR_TEST_EVENTS = '1'
$env:MURMUR_DATA_DIR = $root
$p = $null
$begin = Get-Date
$crashLog = Join-Path ([IO.Path]::GetTempPath()) 'Murmur-crash.txt'

function Wait-For([string]$what, [scriptblock]$test, [int]$seconds = 30) {
    $end = (Get-Date).AddSeconds($seconds)
    while (!(& $test)) { if ((Get-Date) -gt $end) { throw "timed out: $what" }; Start-Sleep -Milliseconds 100 }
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
function Set-Text([string]$name, [string]$value) { (Get-Control $name ([Windows.Automation.ValuePattern]::Pattern)).SetValue($value) }
function Add-Word([string]$word) {
    Set-Text 'Preferred spelling' $word
    Invoke-Named 'Add dictionary entry'
    Wait-For "`"$word`" is listed" { (Get-Named "Edit $word").Count -eq 1 }
}
function Get-SavedWords { @((Get-Content "$root\dictionary\dictionary.json" -Raw | ConvertFrom-Json).entries.preferred) -join ' ' }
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
    $p = Start-Process $Exe '--settings' -PassThru
    Wait-For 'Settings is shown' { (Get-Named 'Privacy & Storage').Count -gt 0 } 120
    Invoke-Named 'Writing'
    Invoke-Named 'Cues'
    Set-Text 'Phrase' 'my invented site'
    Set-Text 'Text to type' 'https://example.com'
    Invoke-Named 'Add voice cue'
    Wait-For 'the cue is listed' { (Get-Named 'Edit cue my invented site').Count -eq 1 }
    Invoke-Named 'Dictionary'
    Add-Word 'Zorvix'
    Add-Word 'Plimbo'
    Assert ((Get-SavedWords) -eq 'Zorvix Plimbo') 'two words are saved before Delete All'

    Invoke-Named 'Privacy & Storage'
    Invoke-Named 'Delete all Murmur data'
    Invoke-Named 'Delete all'
    Wait-For 'Settings says that the data was deleted' { (Get-Named 'All Murmur data was deleted.').Count -gt 0 }
    Assert (!(Test-Path "$root\dictionary\dictionary.json")) 'Delete All removes the dictionary'
    Assert (@(Get-Named 'Delete all Murmur data' | Where-Object { $_.Current.HasKeyboardFocus }).Count -eq 1) 'the keyboard focus is back on the button'
    Save-Screen 'delete-all-done'

    Invoke-Named 'Writing'
    Wait-For 'the Dictionary page is shown' { (Get-Named 'Preferred spelling').Count -gt 0 }
    $stale = (Get-Named 'Edit Zorvix').Count + (Get-Named 'Edit Plimbo').Count
    Set-Text 'Preferred spelling' 'Quillet'
    Invoke-Named 'Add dictionary entry'
    Wait-For 'the new word is saved' { Test-Path "$root\dictionary\dictionary.json" }
    Save-Screen 'delete-all-new-word'
    Assert ((Get-SavedWords) -eq 'Quillet') "dictionary.json holds only the word added after Delete All (it holds: $(Get-SavedWords))"
    Assert ((Get-Named 'Edit Quillet').Count -eq 1) 'the Dictionary page lists the new word'
    Assert ($stale -eq 0 -and (Get-Named 'Edit Zorvix').Count -eq 0) 'the Dictionary page no longer lists the deleted words'
    Invoke-Named 'Cues'
    Wait-For 'the Cues page is shown' { (Get-Named 'Add voice cue').Count -gt 0 }
    Assert ((Get-Named 'Edit cue my invented site').Count -eq 0) 'the Cues page no longer lists the deleted cue'

    # The model cards move to the new pages.
    Invoke-Named 'Dictation'
    Wait-For 'the Recording page shows the live words model once' { (Get-Named 'Download Parakeet Unified streaming').Count -eq 1 }
    Invoke-Named 'Meetings'
    Wait-For 'Meetings is shown' { (Get-Named 'Keep meeting audio').Count -gt 0 }
    Assert (!$p.HasExited) 'every page opens after Delete All'
} catch {
    # The app goes on after an error on its UI thread, so what is missing on screen is explained only here. The crash log holds types and stacks, no content.
    Save-Screen 'delete-all-failed'
    if (Test-Path $crashLog) { Get-Content $crashLog | Write-Host }
    if ($p -and $p.HasExited) {
        Write-Host ('Murmur ended by itself with exit code 0x{0:X8}' -f $p.ExitCode)
        Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $begin; ProviderName = '.NET Runtime', 'Application Error', 'Windows Error Reporting' } -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "$($_.ProviderName): $($_.Message)" }
    }
    throw
} finally {
    if ($p -and !$p.HasExited) { $p | Stop-Process -Force }
    Remove-Item Env:MURMUR_DATA_DIR, Env:MURMUR_TEST_EVENTS
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
