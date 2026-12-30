# Opening Murmur again while it runs brings its window forward and the second process ends (the real app, started twice).
# Throwaway data folders only; needs a desktop session. Runs in the Windows port workflow: pwsh second-start.ps1 -Exe <Murmur.exe>
param([Parameter(Mandatory)][string]$Exe)
$ErrorActionPreference = 'Stop'
Add-Type @'
using System; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Text;
public static class W {
    delegate bool Each(IntPtr h, IntPtr p);
    [DllImport("user32")] static extern bool EnumWindows(Each e, IntPtr p);
    [DllImport("user32")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32")] public static extern bool PostMessage(IntPtr h, uint message, IntPtr w, IntPtr l);
    [DllImport("user32")] static extern bool EnumChildWindows(IntPtr h, Each e, IntPtr p);
    public static string Text(IntPtr window) {
        var all = new StringBuilder();
        EnumChildWindows(window, (h, _) => { var s = new StringBuilder(1000); GetWindowText(h, s, 1000); all.Append(s).Append('\n'); return true; }, IntPtr.Zero);
        return all.ToString();
    }
    public static IntPtr Find(int pid, string title) {
        var found = IntPtr.Zero;
        EnumWindows((h, _) => {
            uint owner; GetWindowThreadProcessId(h, out owner);
            var s = new StringBuilder(200); GetWindowText(h, s, 200);
            if (owner == pid && IsWindowVisible(h) && s.ToString() == title) found = h;
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
'@
$root = Join-Path ([IO.Path]::GetTempPath()) "murmur-second-start-$([guid]::NewGuid().ToString('N'))"
$env:MURMUR_TEST_EVENTS = '1'
$started = @()

function Wait-For([string]$what, [scriptblock]$test, [int]$seconds = 30) {
    $end = (Get-Date).AddSeconds($seconds)
    while (!(& $test)) { if ((Get-Date) -gt $end) { throw "timed out: $what" }; Start-Sleep -Milliseconds 200 }
}
function Start-Murmur([string]$name, [string[]]$arguments = @()) {
    $env:MURMUR_DATA_DIR = Join-Path $root $name
    $p = if ($arguments) { Start-Process $Exe $arguments -PassThru } else { Start-Process $Exe -PassThru }
    $null = $p.Handle # keeps ExitCode readable after the process ends
    $script:started += $p
    $p
}
function Start-First([string]$name, [string[]]$arguments = @()) {
    $p = Start-Murmur $name $arguments
    $events = Join-Path $root "$name\diagnostics\events.jsonl"
    Wait-For "$name ready" { (Test-Path $events) -and (Select-String -Path $events -Pattern '"event":"ready"' -Quiet) } 60
    $p
}
function Start-Again([string]$name) {
    $p = Start-Murmur $name
    if (!$p.WaitForExit(30000)) { throw "$name`: the second process did not end" }
    if ($p.ExitCode -ne 0) { throw "$name`: the second process ended with $($p.ExitCode)" }
}
function Assert($ok, [string]$what) { if (!$ok) { throw "FAIL: $what" }; Write-Host "ok: $what" }

try {
    # In the tray, no window: opening it again shows Home. Another data folder is another Murmur and stays untouched.
    $other = Start-First 'other'
    $tray = Start-First 'tray'
    Assert ([W]::Find($tray.Id, 'Murmur') -eq 0) 'tray start shows no window'
    Start-Again 'tray'
    Wait-For 'the running Murmur shows its window' { [W]::Find($tray.Id, 'Murmur') -ne 0 }
    Assert $true 'opening again shows the main window of the running Murmur'
    Write-Host "foreground: $([W]::GetForegroundWindow() -eq [W]::Find($tray.Id, 'Murmur'))"
    Assert (!$other.HasExited -and [W]::Find($other.Id, 'Murmur') -eq 0) 'a Murmur with another data folder keeps running without a window'

    # Welcome open but minimized: it comes back, and the main window stays closed.
    $guide = Start-First 'guide' @('--welcome')
    Wait-For 'Welcome opens' { [W]::Find($guide.Id, 'Welcome to Murmur') -ne 0 }
    $welcome = [W]::Find($guide.Id, 'Welcome to Murmur')
    $null = [W]::ShowWindow($welcome, 6) # SW_MINIMIZE
    Wait-For 'Welcome minimizes' { [W]::IsIconic($welcome) }
    Start-Again 'guide'
    Wait-For 'Welcome is restored' { ![W]::IsIconic($welcome) }
    Assert ([W]::Find($guide.Id, 'Murmur') -eq 0) 'opening again brings Welcome back, not the main window'
    Write-Host "foreground: $([W]::GetForegroundWindow() -eq $welcome)"

    # The running one was started as administrator (as this script is on the hosted runner), the second start is a normal one.
    Assert ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')) 'this script runs as administrator'
    $admin = Start-First 'admin'
    $before = @(Get-Process Murmur).Count
    & runas.exe /machine:amd64 /trustlevel:0x20000 "`"$((Resolve-Path $Exe).Path)`"" # a normal start, with the environment of this script
    Wait-For 'the Murmur started as administrator shows its window' { [W]::Find($admin.Id, 'Murmur') -ne 0 }
    Wait-For 'the normal second start ends' { @(Get-Process Murmur).Count -eq $before }
    Assert $true 'a normal start brings the Murmur started as administrator forward'

    # Windows refuses the lock (held here the way a version before the shared lock options held it): it says so and ends.
    $refused = Join-Path $root 'refused'
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($refused)))).Substring(0, 16)
    $lock = [Threading.EventWaitHandle]::new($false, 'AutoReset', "Local\Murmur.App.Test.$hash.Open")
    $p = Start-Murmur 'refused'
    Wait-For 'the refused start says something' { [W]::Find($p.Id, 'Murmur') -ne 0 }
    $message = [W]::Find($p.Id, 'Murmur')
    Assert ([W]::Text($message) -like '*Murmur is already running*') 'a refused start says that Murmur is already running'
    $null = [W]::PostMessage($message, 0x10, 0, 0) # WM_CLOSE
    Assert ($p.WaitForExit(30000)) 'the refused start ends after its message'
    $lock.Dispose()
} finally {
    Get-Process Murmur -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq (Resolve-Path $Exe).Path } | Stop-Process -Force # also one that runas started
    $started | Where-Object { !$_.HasExited } | Stop-Process -Force
    Remove-Item Env:MURMUR_DATA_DIR, Env:MURMUR_TEST_EVENTS
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
