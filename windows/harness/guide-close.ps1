# Proof for the guide's close rulings, at controller level, with the harness's own seam (MURMUR_SYNTHETIC_AUDIO clip, a slow stand-in provider, MURMUR_TEST_EVENTS):
# closing the Welcome window while a guide dictation is being recorded, and again while it is being transcribed, must insert nothing into any app and write nothing to History.
# Synthetic audio and text only. Run in a logged-in console session (SendInput / keybd_event need it): runps.ps1 -Script guide-close.ps1
param([string]$Exe = 'C:\src\w-onb\windows\src\Murmur.App\bin\Release\net10.0-windows10.0.22621.0\win-x64\Murmur.exe', [string]$Wav = 'C:\src\Murmur\windows\harness\fixtures\filler-like.wav', [string]$Out = 'C:\src\guide-close')
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type @'
using System.Runtime.InteropServices;
public static class K { [DllImport("user32")] public static extern void keybd_event(byte vk, byte scan, uint flags, System.UIntPtr extra); }
'@
Remove-Item $Out -Recurse -Force -EA SilentlyContinue; New-Item -ItemType Directory $Out | Out-Null
$log = "$Out\result.txt"; '' | Set-Content $log
function Say($t) { Add-Content $log $t }

# Slow stand-in provider: transcription answers after 20 s; every request is logged by path only.
$port = 18765; $reqLog = "$Out\requests.txt"; '' | Set-Content $reqLog
$provider = Start-Job -ArgumentList $port, $reqLog -ScriptBlock {
    param($port, $reqLog)
    $l = New-Object Net.HttpListener; $l.Prefixes.Add("http://127.0.0.1:$port/"); $l.Start()
    while ($true) {
        $c = $l.GetContext(); Add-Content $reqLog $c.Request.Url.AbsolutePath
        if ($c.Request.Url.AbsolutePath -like '*transcriptions*') { Start-Sleep 20 }
        $body = [Text.Encoding]::UTF8.GetBytes('{"text":"synthetic words for the guide","choices":[{"message":{"content":"synthetic words for the guide"}}]}')
        $c.Response.ContentType = 'application/json'; $c.Response.OutputStream.Write($body, 0, $body.Length); $c.Response.Close()
    }
}

function Run-Case($name, [scriptblock]$closeAt, [bool]$hold = $true, [string]$state = '2a') {
    $data = "$Out\data-$name"; New-Item -ItemType Directory $data | Out-Null; $synth = "$data\synthetic"; New-Item -ItemType Directory $synth | Out-Null
    Copy-Item $Wav "$synth\clip.wav"; "$synth\clip.wav" | Set-Content "$synth\next.txt" -NoNewline
    $settings = [ordered]@{ transcriptionRoute = 'cloud'; cleanupChoice = 'custom-api'; cleanupPolish = $true; customAPIBaseURL = "http://127.0.0.1:$port/v1"; customTranscriptionAPIBaseURL = "http://127.0.0.1:$port/v1"; customAPIModel = 'x'; customTranscriptionModel = 'x'; automaticInsertion = $true; historyMode = 'on'; shortcut = 'right-ctrl' }
    [IO.File]::WriteAllText("$data\settings.json", ($settings | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
    @('@echo off', "set MURMUR_DATA_DIR=$data", "set MURMUR_SYNTHETIC_AUDIO=$synth", 'set MURMUR_TEST_EVENTS=1', "set MURMUR_WELCOME_STATE=$state", "`"$Exe`" --welcome") | Set-Content "$Out\launch-$name.cmd" -Encoding ASCII
    $notepad = Start-Process notepad.exe -PassThru; Start-Sleep 2
    Get-Process Murmur -EA SilentlyContinue | Stop-Process -Force; Start-Sleep 1; $seen = @()
    $l = Start-Process cmd.exe "/c $Out\launch-$name.cmd" -PassThru -WindowStyle Hidden
    $win = $null; for ($i = 0; $i -lt 40 -and !$win; $i++) { Start-Sleep -Milliseconds 500; $win = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', (New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::NameProperty, 'Welcome to Murmur'))) }
    if (!$win) { Say "$name FAIL no guide window"; return }
    Start-Sleep 3
    # Focus Notepad: a leaked insertion would land here.
    $np = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', (New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ProcessIdProperty, $notepad.Id)))
    try { $np.SetFocus() } catch {}
    Start-Sleep 1
    function ReadNp { try { $d = $np.FindFirst('Descendants', (New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Document))); $d.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value } catch { "(unreadable: $($_.Exception.Message))" } }
    $before = ReadNp
    if ($hold) { [K]::keybd_event(0xA3, 0, 0, [UIntPtr]::Zero) }   # hold Right Ctrl
    & $closeAt $win
    Start-Sleep $(if ($hold) { 28 } else { 4 })
    $events = Get-Content "$data\diagnostics\events.jsonl" -EA SilentlyContinue
    $hist = @(Get-ChildItem "$data\history" -Recurse -File -EA SilentlyContinue | ? { $_.Name -ne '.history.lock' })
    $text = ReadNp
    $names = ($events | % { ($_ | ConvertFrom-Json).event }) -join ','
    Say "$name events: $names"
    Say "$name history files: $($hist.Count); notepad text unchanged: $($text -ceq $before)"
    Say "$name paste/cleaned events: $((($events | ? { $_ -match '"event":"(paste|cleaned)"' }) | Measure-Object).Count)"
    Say "$name RESULT: $(if (($events -notmatch '"event":"(paste|cleaned)"') -and $hist.Count -eq 0 -and ($text -ceq $before)) { 'PASS (nothing inserted, nothing in History)' } else { 'FAIL' })"
    Get-Process Murmur -EA SilentlyContinue | ? { $_.Id -notin $seen } | Stop-Process -Force; Stop-Process -Id $notepad.Id -Force -EA SilentlyContinue; Stop-Process -Id $l.Id -Force -EA SilentlyContinue
}

function Close-Win($win) { $win.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close() }
try {
    # While recording: close after the key has been down for 1.5 s, release afterwards.
    foreach ($n in 1..4) { Run-Case "recording$n" { param($win) Start-Sleep 1.5; Close-Win $win; Start-Sleep 1; [K]::keybd_event(0xA3, 0, 2, [UIntPtr]::Zero) } }
    # While transcribing: hold for the clip, release, wait until the provider has the transcription request, then close.
    Run-Case 'transcribing' { param($win) Start-Sleep 4; [K]::keybd_event(0xA3, 0, 2, [UIntPtr]::Zero); for ($i = 0; $i -lt 30 -and !((Get-Content $reqLog -EA SilentlyContinue) -match 'transcriptions'); $i++) { Start-Sleep -Milliseconds 500 }; Say "transcribing: provider got the request: $((Get-Content $reqLog) -match 'transcriptions' -ne $null)"; Close-Win $win }
    # The sample sentence (page 2's "Use a Sample Sentence"): the real UI call; nothing is dictated, so nothing may reach History or any event.
    Run-Case 'sample' { param($win) $b = $win.FindFirst('Descendants', (New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::NameProperty, 'Use a Sample Sentence'))); Say "sample: button found: $($b -ne $null)"; $b.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke(); Start-Sleep 2; Close-Win $win } $false '2l'
} finally { [K]::keybd_event(0xA3, 0, 2, [UIntPtr]::Zero); Stop-Job $provider -EA SilentlyContinue; Remove-Job $provider -Force -EA SilentlyContinue; Say 'done' }
