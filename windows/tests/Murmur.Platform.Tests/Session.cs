using System.Diagnostics;
using System.Runtime.InteropServices;

/// <summary>
/// A test that needs the logged-in desktop (SendInput, other apps' UI Automation, focus). Skipped, with a reason, when the test process is not
/// in the interactive console session (for example over SSH). Run them in session 1 with windows/tests/Murmur.Platform.Tests/run-session1.cmd.
/// </summary>
public sealed class SessionFactAttribute : FactAttribute
{
    [DllImport("kernel32.dll")] static extern uint WTSGetActiveConsoleSessionId();
    [DllImport("kernel32.dll")] static extern bool ProcessIdToSessionId(uint pid, out uint session);

    public static bool Interactive =>
        OperatingSystem.IsWindows() && ProcessIdToSessionId((uint)Environment.ProcessId, out var mine) && mine != 0 && mine == WTSGetActiveConsoleSessionId();

    public SessionFactAttribute()
    {
        if (!Interactive) Skip = "Needs the interactive desktop session (not SSH); run windows/tests/Murmur.Platform.Tests/run-session1.cmd";
    }
}

/// <summary>Needs the desktop and a desktop that accepts input: a locked or disconnected console silently drops SendInput and SetCursorPos.</summary>
public sealed class InputFactAttribute : FactAttribute
{
    [DllImport("user32.dll")] static extern bool GetCursorPos(out long point);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);

    public InputFactAttribute()
    {
        if (!SessionFactAttribute.Interactive) Skip = "Needs the interactive desktop session (not SSH); run windows/tests/Murmur.Platform.Tests/run-session1.cmd";
        else if (Environment.GetEnvironmentVariable("CI") == "true") Skip = "Hosted CI runners have a desktop but no reliable target app for injected input; run-session1.cmd and the exit harness cover it";
        else if (!(GetCursorPos(out var p) && SetCursorPos((int)(p & 0xFFFFFFFF), (int)(p >> 32)))) Skip = "The desktop does not accept input (locked, or console not attached to a display)";
    }
}

/// <summary>Opens Notepad and waits until it is the foreground window's process. Refuses to run while any other Notepad is open, and closes only the Notepad processes it started.</summary>
sealed class NotepadWindow : IDisposable
{
    readonly Process process;
    readonly HashSet<int> before;
    [DllImport("user32.dll")] static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(nint hwnd, out uint pid);

    public NotepadWindow(string? file = null)
    {
        // Windows 11 Notepad hands a launch to a running instance (a new tab), so a window someone already has open would be ours to close: never run then.
        before = Process.GetProcessesByName("notepad").Select(p => p.Id).ToHashSet();
        if (before.Count > 0) throw new InvalidOperationException("Close every Notepad window first: this test never touches Notepad windows it did not open");
        var start = new ProcessStartInfo("notepad.exe") { UseShellExecute = true };
        if (file is not null) start.ArgumentList.Add(file);
        process = Process.Start(start)!;
        for (int i = 0; i < 100; i++)
        {
            Thread.Sleep(100);
            GetWindowThreadProcessId(GetForegroundWindow(), out var pid);
            if (Process.GetProcessById((int)pid).ProcessName.Equals("notepad", StringComparison.OrdinalIgnoreCase)) { Thread.Sleep(500); return; }
        }
        throw new InvalidOperationException("Notepad did not become the foreground window");
    }

    public void Dispose()
    {
        foreach (var p in Process.GetProcessesByName("notepad").Where(p => !before.Contains(p.Id))) { try { p.Kill(); } catch (Exception) { } }
        process.Dispose();
    }
}
