# Proof for the guide's close rules, through the real app and its real delivery path, with the harness's own seam (MURMUR_SYNTHETIC_AUDIO clip, a stand-in provider with a delay, MURMUR_TEST_EVENTS):
# 1. a dictation the guide itself started (page 2 Start Dictating), closed while recording and while transcribing: nothing inserted into any app, nothing written to History.
# 2. a dictation started by the shortcut during the page-four wait, guide closed mid-recording: it completes, is inserted into the focused app and saved to History.
# 3. the sample sentence: nothing saved.
# Synthetic audio and text only. Run in a logged-in console session (SendInput / keybd_event need it): runps.ps1 -Script guide-close.ps1
param([string]$Exe = 'C:\src\w-onb\windows\src\Murmur.App\bin\Release\net10.0-windows10.0.22621.0\win-x64\Murmur.exe', [string]$Wav = 'C:\src\Murmur\windows\harness\fixtures\filler-like.wav', [string]$Out = 'C:\src\guide-close')
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type @'
using System.Runtime.InteropServices;
public static class K { [DllImport("user32")] public static extern void keybd_event(byte vk, byte scan, uint flags, System.UIntPtr extra); [DllImport("user32")] public static extern bool SetForegroundWindow(System.IntPtr h); [DllImport("user32")] public static extern System.IntPtr GetForegroundWindow(); [DllImport("user32")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid); public static string Fore() { uint p; GetWindowThreadProcessId(GetForegroundWindow(), out p); try { return System.Diagnostics.Process.GetProcessById((int)p).ProcessName; } catch { return "?"; } } }
'@
Remove-Item $Out -Recurse -Force -EA SilentlyContinue; New-Item -ItemType Directory $Out | Out-Null
$log = "$Out\result.txt"; '' | Set-Content $log
function Say($t) { Add-Content $log $t }

# Slow stand-in provider: transcription answers after 20 s; every request is logged by path only.
$port = 18765; $reqLog = "$Out\requests.txt"; '' | Set-Content $reqLog
$provider = Start-Job -ArgumentList $port, $reqLog, "$Out\delay.txt" -ScriptBlock {
    param($port, $reqLog, $delayFile)
    $l = New-Object Net.HttpListener; $l.Prefixes.Add("http://127.0.0.1:$port/"); $l.Start()
    while ($true) {
        $c = $l.GetContext(); Add-Content $reqLog $c.Request.Url.AbsolutePath
        if ($c.Request.Url.AbsolutePath -like '*transcriptions*') { $d = 20; if (Test-Path $delayFile) { $d = [int](Get-Content $delayFile) }; if ($d -gt 0) { Start-Sleep $d } }
        $body = [Text.Encoding]::UTF8.GetBytes('{"text":"synthetic words for the guide","choices":[{"message":{"content":"synthetic words for the guide"}}]}')
        $c.Response.ContentType = 'application/json'; $c.Response.OutputStream.Write($body, 0, $body.Length); $c.Response.Close()
    }
}

# $expect: nothing-recording / nothing-transcribing (guide-started; the recording must have begun, and after the close the controller must be Idle with no session), nothing (sample), delivered (shortcut-started).
function Run-Case($name, [scriptblock]$closeAt, [bool]$hold = $true, [string]$state = '2a', [string]$expect = 'nothing', [string]$extra = '') {
    $script:btnMissing = $false
    $data = "$Out\data-$name"; New-Item -ItemType Directory $data | Out-Null; $synth = "$data\synthetic"; New-Item -ItemType Directory $synth | Out-Null
    Copy-Item $Wav "$synth\clip.wav"; "$synth\clip.wav" | Set-Content "$synth\next.txt" -NoNewline
    $settings = [ordered]@{ transcriptionRoute = 'cloud'; cleanupChoice = 'custom-api'; cleanupPolish = $true; customAPIBaseURL = "http://127.0.0.1:$port/v1"; customTranscriptionAPIBaseURL = "http://127.0.0.1:$port/v1"; customAPIModel = 'x'; customTranscriptionModel = 'x'; automaticInsertion = $true; historyMode = 'on'; shortcut = 'right-ctrl' }
    [IO.File]::WriteAllText("$data\settings.json", ($settings | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
    @('@echo off', "set MURMUR_DATA_DIR=$data", "set MURMUR_SYNTHETIC_AUDIO=$synth", 'set MURMUR_TEST_EVENTS=1', "set MURMUR_WELCOME_STATE=$state", "`"$Exe`" --welcome $extra") | Set-Content "$Out\launch-$name.cmd" -Encoding ASCII
    Get-Process notepad -EA SilentlyContinue | Stop-Process -Force; Start-Sleep 1; Start-Process notepad.exe | Out-Null; Start-Sleep 3 # the store Notepad's launcher exits at once: the real process is found by name
    Get-Process Murmur -EA SilentlyContinue | Stop-Process -Force; Start-Sleep 1; $seen = @()
    $l = Start-Process cmd.exe "/c $Out\launch-$name.cmd" -PassThru -WindowStyle Hidden
    $win = $null; for ($i = 0; $i -lt 40 -and !$win; $i++) { Start-Sleep -Milliseconds 500; $win = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', (New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::NameProperty, 'Welcome to Murmur'))) }
    if (!$win) { Say "$name FAIL no guide window"; return }
    Start-Sleep 3
    # Focus Notepad: a leaked insertion would land here.
    $notepad = Get-Process notepad -EA SilentlyContinue | Select-Object -First 1
    $np = if ($notepad) { [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', (New-Object Windows.Automation.AndCondition((New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ProcessIdProperty, $notepad.Id)), (New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ClassNameProperty, 'Notepad'))))) }
    $docCond = New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::ControlTypeProperty, [Windows.Automation.ControlType]::Document)
    $doc = $null; for ($i = 0; $i -lt 10 -and !$doc; $i++) { if ($np) { $doc = $np.FindFirst('Descendants', $docCond) }; if (!$doc) { Start-Sleep 1 } }
    try { $doc.SetFocus() } catch {}   # the text box itself, so the app's insertion check sees an editable focus
    Start-Sleep 1
    function ReadNp { try { $doc.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value } catch { "(unreadable: $($_.Exception.Message))" } }
    $before = ReadNp
    function Fg { try { [K]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero); [K]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero); [K]::SetForegroundWindow([IntPtr]$np.Current.NativeWindowHandle) | Out-Null; $doc.SetFocus() } catch {} }
    # A toast (ShellExperienceHost) may have taken the foreground: an Alt tap lets this process claim it for Notepad, then the text box gets the focus.
    Get-Process ShellExperienceHost -EA SilentlyContinue | Stop-Process -Force; Start-Sleep 2   # drops the model-ready toast, which holds the foreground in the VM
    Fg; Start-Sleep 1; Say "$name foreground before hold: $([K]::Fore())"
    if ($hold) { [K]::keybd_event(0xA3, 0, 0, [UIntPtr]::Zero) }   # hold Right Ctrl
    & $closeAt $win
    Start-Sleep $(if ($hold -or $name -eq "guide-transcribing" -or $name -eq "home-start") { 28 } else { 4 })
    $events = Get-Content "$data\diagnostics\events.jsonl" -EA SilentlyContinue
    $hist = @(Get-ChildItem "$data\history" -Recurse -File -EA SilentlyContinue | ? { $_.Name -ne '.history.lock' })
    $text = ReadNp
    $rows = @($events | % { $_ | ConvertFrom-Json })
    $names = ($rows | % { $_.event }) -join ','
    Say "$name events: $names"
    Say "$name history files: $($hist.Count); notepad text unchanged: $($text -ceq $before)"
    Say "$name paste/cleaned events: $((($events | ? { $_ -match '"event":"(paste|cleaned)"' }) | Measure-Object).Count)"
    $why = @()
    if (!$events) { $why += 'no events file' }
    if ($script:btnMissing) { $why += 'button not found' }
    if ($before -like '(unreadable*' -or $text -like '(unreadable*') { $why += 'notepad unreadable' }
    $closed = @($rows | ? { $_.event -eq 'guide-closed' })[-1]
    $clean = ($events -notmatch '"event":"(paste|cleaned)"') -and $hist.Count -eq 0 -and ($text -ceq $before)
    if ($expect -like 'nothing*') {
        if (!$clean) { $why += 'something was delivered or saved' }
        if (!$closed) { $why += 'no guide-closed event' } elseif ($closed.busy -ne $false -or $closed.session -ne $false -or $closed.state -ne 'Idle') { $why += "controller not idle after close (busy=$($closed.busy) session=$($closed.session) state=$($closed.state))" }
        if ($expect -like 'nothing-*' -and !($rows | ? { $_.event -eq 'recording-started' })) { $why += 'recording never began' }
        if ($expect -eq 'nothing-transcribing' -and !($rows | ? { $_.event -eq 'recording-stopped' })) { $why += 'recording never stopped' }
    } else {
        # Delivered = the app's own paste event says the insertion was verified, and the History entry records the dictation into notepad (Notepad's UIA text lags, so it is not used here).
        $entry = if ($hist.Count -ge 1) { Get-Content $hist[0].FullName -Raw } else { '' }
        if (!($events -match '"event":"paste","status":"verified"')) { $why += 'no verified paste' }
        if ($expect -eq 'delivered-page2') { $shown = @($win.FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition) | ? { $_.Current.Name -like '*synthetic words*' }); if ($shown.Count -gt 0) { $why += 'the guide showed the dictation' } }
        if ($hist.Count -ne 1 -or !($entry -match '"app":"notepad"') -or !($entry -match 'synthetic words for the guide')) { $why += 'History entry missing or wrong' }
    }
    Say "$name RESULT ($expect expected): $(if ($why.Count -eq 0) { 'PASS' } else { 'FAIL: ' + ($why -join '; ') })"
    Get-Process Murmur -EA SilentlyContinue | ? { $_.Id -notin $seen } | Stop-Process -Force; Get-Process notepad -EA SilentlyContinue | Stop-Process -Force; Stop-Process -Id $l.Id -Force -EA SilentlyContinue
}

function Close-Win($win) { $win.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close() }
function Invoke-Button($win, $name) { $b = $win.FindFirst('Descendants', (New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::NameProperty, $name))); if (!$b) { Say "button not found: $name"; $script:btnMissing = $true; return }; $b.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke() }
try {
    '20' | Set-Content "$Out\delay.txt"
    # 1a. Guide-started dictation, closed while recording.
    foreach ($n in 1..3) { Run-Case "guide-recording$n" { param($win) Invoke-Button $win 'Start Dictating'; Start-Sleep 2; Close-Win $win } $false '2a' 'nothing-recording' }
    # 1b. Guide-started dictation, closed while transcribing (the provider holds the request for 20 s).
    Run-Case 'guide-transcribing' { param($win) Invoke-Button $win 'Start Dictating'; Start-Sleep 4; Invoke-Button $win 'Stop and Transcribe'; for ($i = 0; $i -lt 30 -and !((Get-Content $reqLog -EA SilentlyContinue) -match 'transcriptions'); $i++) { Start-Sleep -Milliseconds 500 }; Say "guide-transcribing: provider got the request: $(@((Get-Content $reqLog) -match 'transcriptions').Count -gt 0)"; Close-Win $win } $false '2a' 'nothing-transcribing'
    # 3. The sample sentence (page 2 with the model not started offers it).
    Run-Case 'sample' { param($win) Invoke-Button $win 'Use a Sample Sentence'; Start-Sleep 2; Close-Win $win } $false '2l' 'nothing'
    # 2. Shortcut-started dictation during the page-four wait; the guide closes mid-recording; it must be delivered and saved.
    '0' | Set-Content "$Out\delay.txt"
    foreach ($n in 1..2) { Run-Case "shortcut-page4-$n" { param($win) Start-Sleep 1.5; Close-Win $win; Start-Sleep 0.5; Fg; Start-Sleep 2; [K]::keybd_event(0xA3, 0, 2, [UIntPtr]::Zero) } $true '4e' 'delivered' }
    # 4. Page 2 open, shortcut-started dictation with Notepad focused: inserted and saved, nothing shown in the guide's sentence box.
    Run-Case 'shortcut-page2' { param($win) Start-Sleep 1.5; Fg; Start-Sleep 2.5; [K]::keybd_event(0xA3, 0, 2, [UIntPtr]::Zero) } $true '2a' 'delivered-page2'
    # 5. Home's Start Dictation, then the guide closes mid-recording: delivered and saved (a tap of the shortcut finishes the toggled recording).
    Run-Case 'home-start' { param($win) $main = $null; for ($i = 0; $i -lt 20 -and !$main; $i++) { Start-Sleep -Milliseconds 500; $main = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', (New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::NameProperty, 'Murmur'))) }; if ($main) { Invoke-Button $main 'Start Dictation' } else { Say 'main window not found'; $script:btnMissing = $true }; Start-Sleep 1; Fg; Start-Sleep 1.5; Close-Win $win; Start-Sleep 1; Fg; [K]::keybd_event(0xA3, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 100; [K]::keybd_event(0xA3, 0, 2, [UIntPtr]::Zero) } $false '4e' 'delivered' '--home'
} finally { [K]::keybd_event(0xA3, 0, 2, [UIntPtr]::Zero); Stop-Job $provider -EA SilentlyContinue; Remove-Job $provider -Force -EA SilentlyContinue; Say 'done' }
