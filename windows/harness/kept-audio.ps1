# Kept meeting audio in the real app: a recording a quit left as WAV is compressed at launch, a transcript line and a cited time play it, and the times under a note wrap.
# Throwaway data folder, invented text and a generated tone; needs a desktop session. Runs in the Windows port workflow: pwsh kept-audio.ps1 -Exe <Murmur.exe>
param([Parameter(Mandatory)][string]$Exe, [string]$Screenshots)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
Add-Type -Namespace Murmur -Name Pill -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern System.IntPtr FindWindowW(string cls, string title);
[DllImport("user32.dll")] static extern bool IsWindowVisible(System.IntPtr window);
public static bool Shown() { return IsWindowVisible(FindWindowW("MurmurPillWindow", null)); }
'@
$root = Join-Path ([IO.Path]::GetTempPath()) "murmur-kept-audio-$([guid]::NewGuid().ToString('N'))"
$env:MURMUR_TEST_EVENTS = '1'
$env:MURMUR_DATA_DIR = $root
$p = $null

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
# One look can miss an element while the window changes, so nothing is read from a single look.
function Get-One([string]$name) {
    Wait-For "`"$name`" is shown" { $script:one = @(Get-Named $name); $one.Count -gt 0 }
    $one[0]
}
function Invoke-Named([string]$name) {
    (Get-One $name).GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
}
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
    $id = [guid]::NewGuid().ToString()
    $null = New-Item -ItemType Directory -Force "$root\history\meetings", "$root\meeting-audio"
    [IO.File]::WriteAllText("$root\settings.json", '{"meetingLanguages":["en"],"meetingNotesRoute":"none","keepMeetingAudio":true}')
    # 24 lines of 5 seconds, all cited by one key point.
    $lines = 1..24 | ForEach-Object { @{ id = $_; stream = @('me', 'them')[$_ % 2]; start = ($_ - 1) * 5; end = $_ * 5; text = "Invented line number $_ of a meeting that never took place." } }
    $now = [long]([DateTime]::UtcNow - [DateTime]::new(2001, 1, 1)).TotalSeconds
    $meeting = @{ id = $id; recordedAt = $now; source = @{ name = 'Zoom'; bundleID = 'zoom'; allApps = $false; micOnly = $false }; seconds = 120; lines = $lines; myNotes = ''; gaps = @(); finished = $true
        notes = @{ route = 'Local model'; writtenAt = $now; title = 'Invented planning call'; keyPoints = @(@{ text = 'An invented point that rests on every line.'; lines = 1..24 }); decisions = @(); actions = @(); dropped = 0 } }
    [IO.File]::WriteAllText("$root\history\meetings\$id.json", (ConvertTo-Json $meeting -Depth 6 -Compress))
    # 120 seconds at 16 kHz, 16-bit mono, with the header a quit leaves: sizes 0.
    $wav = [byte[]]::new(44 + 120 * 32000)
    $header = [IO.BinaryWriter]::new([IO.MemoryStream]::new($wav))
    $header.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $header.Write([int]36); $header.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $header.Write([int]16); $header.Write([int16]1); $header.Write([int16]1)
    $header.Write([int]16000); $header.Write([int]32000); $header.Write([int16]2); $header.Write([int16]16); $header.Write([Text.Encoding]::ASCII.GetBytes('data')); $header.Write([int]0)
    for ($i = 45; $i -lt $wav.Length; $i += 40) { $wav[$i] = 32 }
    [IO.File]::WriteAllBytes("$root\meeting-audio\$id.wav", $wav)

    $p = Start-Process $Exe '--meetings' -PassThru
    Wait-For 'ready' { (Test-Path "$root\diagnostics\events.jsonl") -and (Select-String -Path "$root\diagnostics\events.jsonl" -Pattern '"event":"ready"' -Quiet) } 60
    Wait-For 'the recording is compressed' { !(Test-Path "$root\meeting-audio\$id.wav") }
    $files = @(Get-ChildItem "$root\meeting-audio")
    Assert ($files.Count -eq 1 -and $files[0].Name -eq "$id.mp3" -and $files[0].Length -gt 450KB -and $files[0].Length -lt 500KB) "two minutes are one MP3 file of $($files[0].Length) bytes (32 kbit/s is 480000)"

    # Under the note: 24 times, each beside its own play button, on as many rows as they need.
    Wait-For 'the cited times are shown' { (Get-Named 'Cited line at 1:55').Count -eq 1 }
    Save-Screen 'kept-audio-notes'
    $window = (Get-One 'Meeting detail').Current.BoundingRectangle
    $tops = @()
    foreach ($n in 0..23) {
        $clock = '{0}:{1:00}' -f [math]::Floor($n * 5 / 60), ($n * 5 % 60)
        $cite = (Get-One "Cited line at $clock").Current.BoundingRectangle; $play = (Get-One "Play from $clock").Current.BoundingRectangle
        if ($play.Right -gt $cite.Left + 1 -or $cite.Left - $play.Right -gt 12 -or [math]::Abs(($play.Top + $play.Bottom) - ($cite.Top + $cite.Bottom)) -gt 6) { throw "FAIL: the play button of $clock is not beside it: $play and $cite" }
        if ($cite.Right -gt $window.Right) { throw "FAIL: $clock is outside the window" }
        $tops += [math]::Round($cite.Top)
    }
    Assert (@($tops | Select-Object -Unique).Count -gt 1) "24 cited times are on $(@($tops | Select-Object -Unique).Count) rows, each beside its play button and inside the window"

    # Playing needs a sound output, which the hosted runners do not have; there the app must say so and show Play again.
    $output = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render' -ErrorAction SilentlyContinue | Where-Object { $_.GetValue('DeviceState') -eq 1 }).Count -gt 0
    if ($output) {
        # From a cited time, then line by line in the transcript.
        foreach ($tab in 'Notes', 'Transcript') {
            Invoke-Named $tab
            foreach ($clock in '0:20', '1:30') {
                Invoke-Named "Play from $clock"
                $minutes, $seconds = $clock -split ':'
                $from = [int]$minutes * 60 + [int]$seconds
                Wait-For "$tab plays from $clock" {
                    $script:position = (Get-One "Position in the meeting’s audio").GetCurrentPattern([Windows.Automation.RangeValuePattern]::Pattern).Current.Value
                    $position -gt $from + 0.5 -and $position -lt $from + 5
                } 15
                Wait-For "only the button of $clock shows Pause" { (Get-Named 'Pause').Count -eq 1 -and (Get-Named "Play from $clock").Count -eq 0 } 3
                Assert $true "${tab}: the audio plays from $clock (now at $([math]::Round($position, 1)) s) and only that button shows Pause"
            }
            if ($tab -eq 'Transcript') { Save-Screen 'kept-audio-transcript' }
        }
        Wait-For 'the button turns back to Play when its line ends' { (Get-Named 'Play from 1:30').Count -eq 1 } 10
        $null = Get-One "Pause the meeting’s audio"
        Assert $true 'the button turns back to Play when its line ends, and the audio goes on'
        Invoke-Named "Pause the meeting’s audio"
        Wait-For 'the audio pauses' { (Get-Named "Play the meeting’s audio").Count -eq 1 }
    } else {
        Write-Host '::warning::No sound output on this machine: playing a line was not checked'
        Invoke-Named 'Transcript'
        Assert (![Murmur.Pill]::Shown()) 'no message is up before Play'
        Invoke-Named 'Play from 0:20'
        # The pill draws its text itself, so UI Automation cannot read it: the screenshot shows what it says.
        Wait-For 'a message says that the audio could not be played' { [Murmur.Pill]::Shown() } 10
        Save-Screen 'kept-audio-no-output'
        Wait-For 'the button shows Play again' { (Get-Named 'Play from 0:20').Count -eq 1 -and (Get-Named 'Pause').Count -eq 0 }
        Assert $true 'without a sound output a message comes up and the button shows Play again'
    }

    # Deleting the audio leaves the transcript.
    Invoke-Named 'Delete Audio…'
    Invoke-Named 'Delete Audio'
    Wait-For 'the audio is deleted' { @(Get-ChildItem "$root\meeting-audio").Count -eq 0 }
    Wait-For 'the play buttons go' { (Get-Named 'Play from 0:20').Count -eq 0 }
    Assert (Test-Path "$root\history\meetings\$id.json") 'Delete Audio removes the file and the play buttons, and the meeting stays'
} catch {
    Save-Screen 'kept-audio-failed'
    if ($p) { Write-Host "Files: $(@(Get-ChildItem "$root\meeting-audio" -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name) $($_.Length)" }) -join ', ')" }
    throw
} finally {
    if ($p -and !$p.HasExited) { Stop-Process $p -Force; $p.WaitForExit() }
    Remove-Item Env:MURMUR_DATA_DIR, Env:MURMUR_TEST_EVENTS
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
