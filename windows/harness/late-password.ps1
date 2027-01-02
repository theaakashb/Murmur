# The answer that the cursor is in a password field comes late, because that app is slow: after the key was released, while the recording is being closed, or only during cleanup, when the text is already in History. The dictation is dropped with its text and recording, and the next press starts a new one. Escape during cleanup keeps the text.
# Throwaway data folder, invented recordings and a stand-in provider on this PC whose cleanup never answers; needs a desktop session. Runs in the Windows port workflow: pwsh late-password.ps1 -Exe <Murmur.exe>
param([Parameter(Mandatory)][string]$Exe)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class K {
    [DllImport("user32")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32")] public static extern void DisableProcessWindowsGhosting();
    public static volatile bool Answer;
    public static void Block() { while (!Answer) System.Threading.Thread.Sleep(20); } // a wait on an event would still answer UI Automation
}
'@
$root = Join-Path ([IO.Path]::GetTempPath()) "murmur-late-password-$([guid]::NewGuid().ToString('N'))"
$synthetic = Join-Path $root 'synthetic'
$log = Join-Path $root 'diagnostics\events.jsonl'
$env:MURMUR_TEST_EVENTS = '1'
$env:MURMUR_DATA_DIR = $root
$env:MURMUR_SYNTHETIC_AUDIO = $synthetic
$rightCtrl = 0xA3; $alt = 0x12; $tab = 0x09; $escape = 0x1B
$port = 18766
$p = $null
$ui = [hashtable]::Synchronized(@{})

function Wait-For([string]$what, [scriptblock]$test, [int]$seconds = 30) {
    $end = (Get-Date).AddSeconds($seconds)
    while (!(& $test)) { if ((Get-Date) -gt $end) { throw "timed out: $what" }; Start-Sleep -Milliseconds 100 }
}
function Assert($ok, [string]$what) { if (!$ok) { throw "FAIL: $what" }; Write-Host "ok: $what" }
function Send-Down([byte]$key) { [K]::keybd_event($key, 0, 0, [UIntPtr]::Zero) }
function Send-Up([byte]$key) { [K]::keybd_event($key, 0, 2, [UIntPtr]::Zero) }
function Get-Events { @(if (Test-Path $log) { Get-Content $log | ForEach-Object { $_ | ConvertFrom-Json } }) }
function Get-Count([string]$name) { @(Get-Events | Where-Object { $_.event -eq $name }).Count }
function Get-Entries { @(Get-ChildItem "$root\history" -Recurse -File -Filter *.json -ErrorAction SilentlyContinue) }
function Get-Recordings { @(Get-ChildItem $root -Recurse -File -Filter *.wav | Where-Object { $_.DirectoryName -ne $synthetic }) }
# True, false, or null when the focus is not in the invented sign-in window.
function Test-PasswordFocus {
    try { $focus = [Windows.Automation.AutomationElement]::FocusedElement.Current } catch { return $null }
    if ($focus.ProcessId -eq $PID -and $focus.Name -in 'Password', 'Note') { $focus.IsPassword }
}

try {
    $null = New-Item -ItemType Directory -Force $synthetic
    # Voice Edit is off: on the dictation key it would refuse the press, because a window that does not answer cannot say what is selected.
    [IO.File]::WriteAllText("$root\settings.json", '{"transcriptionRoute":"cloud","cleanupChoice":"custom-api","cleanupPolish":true,"customAPIBaseURL":"http://127.0.0.1:PORT/v1","customTranscriptionAPIBaseURL":"http://127.0.0.1:PORT/v1","customAPIModel":"x","customTranscriptionModel":"x","shortcut":"right-ctrl","voiceEditShortcut":"off"}'.Replace('PORT', $port))
    $wav = [byte[]]::new(44 + 32000) # a one-second tone, 16 kHz mono PCM16: silence would not be sent to the provider
    $header = [IO.BinaryWriter]::new([IO.MemoryStream]::new($wav))
    $header.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $header.Write([int]($wav.Length - 8)); $header.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $header.Write([int]16); $header.Write([int16]1); $header.Write([int16]1)
    $header.Write([int]16000); $header.Write([int]32000); $header.Write([int16]2); $header.Write([int16]16); $header.Write([Text.Encoding]::ASCII.GetBytes('data')); $header.Write([int]($wav.Length - 44))
    foreach ($i in 0..15999) { $header.Write([int16](8000 * [Math]::Sin($i * 0.17))) }
    [IO.File]::WriteAllBytes("$synthetic\tone.wav", $wav)
    [IO.File]::WriteAllText("$synthetic\next.txt", "$synthetic\tone.wav")

    # The provider: a transcript at once; cleanup requests are counted and never answered.
    $ui.cleanups = 0
    $ui.listener = [Net.HttpListener]::new()
    $ui.listener.Prefixes.Add("http://127.0.0.1:$port/")
    $ui.listener.Start()
    $providerSpace = [runspacefactory]::CreateRunspace()
    $providerSpace.Open()
    $providerSpace.SessionStateProxy.SetVariable('ui', $ui)
    $provider = [powershell]::Create()
    $provider.Runspace = $providerSpace
    $null = $provider.AddScript({
        $held = @()
        while ($ui.listener.IsListening) {
            $call = $ui.listener.GetContext()
            if ($call.Request.Url.AbsolutePath -like '*/chat/completions') { $held += $call; $ui.cleanups++; continue }
            $body = [Text.Encoding]::UTF8.GetBytes('{"text":"these are invented words for the late answer"}')
            $call.Response.ContentType = 'application/json'
            $call.Response.OutputStream.Write($body, 0, $body.Length)
            $call.Response.Close()
        }
    })
    $null = $provider.BeginInvoke()

    $p = Start-Process $Exe -PassThru
    Wait-For 'Murmur is ready' { (Get-Count 'ready') -gt 0 } 60

    # A sign-in window on its own thread, so it can stop answering while this script goes on. Windows must not put a stand-in over it after 5 seconds.
    [K]::DisableProcessWindowsGhosting()
    $space = [runspacefactory]::CreateRunspace()
    $space.ApartmentState = 'STA'; $space.ThreadOptions = 'ReuseThread'
    $space.Open()
    $space.SessionStateProxy.SetVariable('ui', $ui)
    $window = [powershell]::Create()
    $window.Runspace = $space
    $null = $window.AddScript({
        $form = [Windows.Forms.Form]@{ Text = 'Invented sign-in'; TopMost = $true }
        $form.Controls.Add([Windows.Forms.TextBox]@{ AccessibleName = 'Password'; UseSystemPasswordChar = $true; TabIndex = 0 })
        $form.Controls.Add([Windows.Forms.TextBox]@{ AccessibleName = 'Note'; Top = 40; TabIndex = 1 })
        $ui.form = $form
        [Windows.Forms.Application]::Run($form)
    })
    $null = $window.BeginInvoke()
    Wait-For 'the sign-in window opens' { $ui.form -and $ui.form.Visible }
    $handle = $ui.form.Handle
    Wait-For 'the password field has the focus' {
        if ((Test-PasswordFocus) -eq $true) { return $true }
        Send-Down $alt; Send-Up $alt # lets this process take the foreground
        $null = [K]::SetForegroundWindow($handle)
        Start-Sleep -Milliseconds 300
        (Test-PasswordFocus) -eq $true
    }

    # The window answers nothing until the key is released and the recording has stopped.
    $block = [Delegate]::CreateDelegate([Action], [K].GetMethod('Block'))
    $null = $ui.form.BeginInvoke($block)
    Start-Sleep -Milliseconds 200
    Send-Down $rightCtrl
    Wait-For 'the recording starts' { (Get-Count 'recording-started') -eq 1 } 10
    Start-Sleep -Milliseconds 400
    Send-Up $rightCtrl
    Wait-For 'the recording stops' { (Get-Count 'recording-stopped') -eq 1 } 10
    [K]::Answer = $true
    Wait-For 'the password field is noticed' { (Get-Count 'error') -gt 0 }
    $order = @(Get-Events | Where-Object { $_.event -in 'recording-started', 'recording-stopped', 'transcribed', 'error' } | ForEach-Object { "$($_.event) $($_.reason)".Trim() }) -join ', '
    Assert ($order -eq 'recording-started, recording-stopped, error password-field') "the password field is noticed only while the dictation is processed ($order)"
    Wait-For 'the recording is deleted' { (Get-Recordings).Count -eq 0 }
    Assert ((Get-Entries).Count -eq 0) 'the dictation is dropped: no recording and no History entry stay'

    # The window answers nothing until cleanup runs, longer than Murmur waits for the focus.
    [K]::Answer = $false
    $null = $ui.form.BeginInvoke($block)
    Start-Sleep -Milliseconds 200
    Send-Down $rightCtrl
    Start-Sleep -Milliseconds 1200
    Send-Up $rightCtrl
    Wait-For 'cleanup runs' { $ui.cleanups -eq 1 }
    Assert ((Get-Entries).Count -eq 1 -and (Get-Count 'error') -eq 1) 'without an answer the dictation goes on: its text is in History during cleanup'
    [K]::Answer = $true
    Wait-For 'the password field is noticed during cleanup' { (Get-Count 'error') -eq 2 }
    Wait-For 'the text leaves History and the recording is deleted' { (Get-Entries).Count -eq 0 -and (Get-Recordings).Count -eq 0 } 10
    Start-Sleep 1
    Assert ((Get-Entries).Count -eq 0 -and (Get-Recordings).Count -eq 0 -and (Get-Count 'cleaned') -eq 0) 'the dictation is dropped during cleanup: no recording and no History entry stay'

    # The window answers while the recording is still being closed.
    [K]::Answer = $false
    $null = New-Item "$synthetic\hold-close"
    $null = $ui.form.BeginInvoke($block)
    Start-Sleep -Milliseconds 200
    Send-Down $rightCtrl
    Wait-For 'the third recording starts' { (Get-Count 'recording-started') -eq 3 } 10
    Start-Sleep -Milliseconds 400
    Send-Up $rightCtrl
    Start-Sleep 1 # past the 0.2 s tail, so the dictation itself is closing the recording
    [K]::Answer = $true
    Wait-For 'the password field is noticed while the recording is closed' { (Get-Count 'error') -eq 3 }
    Start-Sleep -Milliseconds 500
    Assert ((Get-Count 'recording-stopped') -eq 2 -and (Get-Recordings).Count -eq 1) 'the recording is still being closed when the dictation is dropped'
    Remove-Item "$synthetic\hold-close"
    Wait-For 'the recording that was being closed is deleted' { (Get-Recordings).Count -eq 0 } 10

    Send-Down $tab; Send-Up $tab
    Wait-For 'the ordinary field has the focus' { (Test-PasswordFocus) -eq $false }
    Send-Down $rightCtrl
    Wait-For 'the next press starts a new dictation' { (Get-Count 'recording-started') -eq 4 } 10
    Start-Sleep 1
    Assert ((Get-Count 'error') -eq 3) 'the next press starts a new dictation, which goes on'
    Send-Up $rightCtrl
    Wait-For 'cleanup runs again' { $ui.cleanups -eq 2 }
    Send-Down $escape; Send-Up $escape
    Start-Sleep 2
    Assert ((Get-Entries).Count -eq 1) 'Escape during cleanup keeps the text in History'
} finally {
    Send-Up $rightCtrl
    if (Test-Path $log) { Get-Content $log | Write-Host }
    if ($p -and !$p.HasExited) { $p | Stop-Process -Force }
    [K]::Answer = $true
    if ($ui.listener) { $ui.listener.Close() }
    if ($ui.form) { $null = $ui.form.BeginInvoke([Action]$ui.form.Close) }
    Remove-Item Env:MURMUR_DATA_DIR, Env:MURMUR_TEST_EVENTS, Env:MURMUR_SYNTHETIC_AUDIO
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
