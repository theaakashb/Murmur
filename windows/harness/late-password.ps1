# The answer that the cursor is in a password field comes only after the key was released, because that app is slow: the dictation is dropped, and the next press starts a new one.
# Throwaway data folder and a silent invented recording; needs a desktop session. Runs in the Windows port workflow: pwsh late-password.ps1 -Exe <Murmur.exe>
param([Parameter(Mandatory)][string]$Exe)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class K {
    [DllImport("user32")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32")] public static extern bool SetForegroundWindow(IntPtr h);
}
'@
$root = Join-Path ([IO.Path]::GetTempPath()) "murmur-late-password-$([guid]::NewGuid().ToString('N'))"
$synthetic = Join-Path $root 'synthetic'
$log = Join-Path $root 'diagnostics\events.jsonl'
$env:MURMUR_TEST_EVENTS = '1'
$env:MURMUR_DATA_DIR = $root
$env:MURMUR_SYNTHETIC_AUDIO = $synthetic
$rightCtrl = 0xA3; $alt = 0x12; $tab = 0x09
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
# True, false, or null when the focus is not in the invented sign-in window.
function Test-PasswordFocus {
    try { $focus = [Windows.Automation.AutomationElement]::FocusedElement.Current } catch { return $null }
    if ($focus.ProcessId -eq $PID -and $focus.Name -in 'Password', 'Note') { $focus.IsPassword }
}

try {
    $null = New-Item -ItemType Directory -Force $synthetic
    # Voice Edit is off: on the dictation key it would refuse the press, because a window that does not answer cannot say what is selected.
    [IO.File]::WriteAllText("$root\settings.json", '{"transcriptionRoute":"cloud","cleanupChoice":"custom-api","customAPIBaseURL":"http://127.0.0.1:9/v1","customTranscriptionAPIBaseURL":"http://127.0.0.1:9/v1","customAPIModel":"x","customTranscriptionModel":"x","shortcut":"right-ctrl","voiceEditShortcut":"off"}')
    $wav = [byte[]]::new(44 + 32000) # one second of silence, 16 kHz mono PCM16
    $header = [IO.BinaryWriter]::new([IO.MemoryStream]::new($wav))
    $header.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $header.Write([int]($wav.Length - 8)); $header.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $header.Write([int]16); $header.Write([int16]1); $header.Write([int16]1)
    $header.Write([int]16000); $header.Write([int]32000); $header.Write([int16]2); $header.Write([int16]16); $header.Write([Text.Encoding]::ASCII.GetBytes('data')); $header.Write([int]($wav.Length - 44))
    [IO.File]::WriteAllBytes("$synthetic\silence.wav", $wav)
    [IO.File]::WriteAllText("$synthetic\next.txt", "$synthetic\silence.wav")

    $p = Start-Process $Exe -PassThru
    Wait-For 'Murmur is ready' { (Get-Count 'ready') -gt 0 } 60

    # A sign-in window on its own thread, so it can stop answering while this script goes on.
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

    # The window answers nothing for 1.5 seconds; the key is down for 0.4 of them.
    $sleep = [Delegate]::CreateDelegate([Action[int]], [Threading.Thread].GetMethod('Sleep', [type[]]@([int])))
    $null = $ui.form.BeginInvoke($sleep, [object[]]@(1500))
    Start-Sleep -Milliseconds 200
    Send-Down $rightCtrl
    Start-Sleep -Milliseconds 400
    Send-Up $rightCtrl
    Wait-For 'the password field is noticed' { (Get-Count 'error') -gt 0 }
    $order = @(Get-Events | Where-Object { $_.event -in 'recording-started', 'recording-stopped', 'transcribed', 'error' } | ForEach-Object { "$($_.event) $($_.reason)".Trim() }) -join ', '
    Assert ($order -eq 'recording-started, recording-stopped, error password-field') "the password field is noticed only while the dictation is processed ($order)"
    Wait-For 'the recording is deleted' { @(Get-ChildItem $root -Recurse -File -Filter *.wav | Where-Object { $_.DirectoryName -ne $synthetic }).Count -eq 0 }
    Assert (@(Get-ChildItem "$root\history" -Recurse -File -Filter *.json -ErrorAction SilentlyContinue).Count -eq 0) 'the dictation is dropped: no recording and no History entry stay'

    Send-Down $tab; Send-Up $tab
    Wait-For 'the ordinary field has the focus' { (Test-PasswordFocus) -eq $false }
    Send-Down $rightCtrl
    Wait-For 'the next press starts a new dictation' { (Get-Count 'recording-started') -eq 2 } 10
    Start-Sleep 1
    Assert ((Get-Count 'error') -eq 1) 'the next press starts a new dictation, which goes on'
} finally {
    Send-Up $rightCtrl
    if (Test-Path $log) { Get-Content $log | Write-Host }
    if ($p -and !$p.HasExited) { $p | Stop-Process -Force }
    if ($ui.form) { $null = $ui.form.BeginInvoke([Action]$ui.form.Close) }
    Remove-Item Env:MURMUR_DATA_DIR, Env:MURMUR_TEST_EVENTS, Env:MURMUR_SYNTHETIC_AUDIO
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
