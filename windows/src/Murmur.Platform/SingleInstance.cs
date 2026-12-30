using System.Runtime.InteropServices;
using System.Security.Principal;

namespace Murmur.Platform;

/// <summary>One running Murmur per name. A later start asks the running one to show its window, then ends.</summary>
public sealed class SingleInstance : IDisposable
{
    readonly string name;
    readonly EventWaitHandle? openAgain;
    readonly Mutex? mutex;
    Mutex? everySession; // tells this user's other Windows sessions that a Murmur runs
    RegisteredWaitHandle? wait;

    public bool IsFirst { get; }

    public SingleInstance(string name)
    {
        // Event before mutex: whoever loses the mutex signals an event the winner already holds, and the signal stays set until the winner listens.
        // The default options let this user in whether or not either Murmur was started as administrator.
        this.name = name;
        openAgain = Allowed(() => new EventWaitHandle(false, EventResetMode.AutoReset, name + ".Open", new NamedWaitHandleOptions()));
        if (openAgain is null) return;
        var first = false;
        mutex = Allowed(() => new Mutex(true, name, new NamedWaitHandleOptions(), out first));
        IsFirst = first;
        if (first) everySession = HoldEverySession();
    }

    /// <summary>Null when it exists and Windows keeps it from this start: the running Murmur belongs to another user, or is a version from before the options above.</summary>
    static T? Allowed<T>(Func<T> open) where T : class
    {
        try { return open(); }
        catch (Exception e) when (e is UnauthorizedAccessException or WaitHandleCannotBeOpenedException) { return null; }
    }

    /// <summary>The name all Windows sessions share. With the user in it, because each user has their own install and data folder.</summary>
    internal static string EverySession(string name) => name.Replace(@"Local\", @"Global\") + "." + WindowsIdentity.GetCurrent().User;

    Mutex? HoldEverySession() => Allowed(() => new Mutex(false, EverySession(name), new NamedWaitHandleOptions { CurrentSessionOnly = false }));

    /// <summary>Whether a Murmur with this name runs now, in this or another Windows session of this user, without becoming it.</summary>
    public static bool IsRunning(string name) => Exists(name) || Exists(EverySession(name));

    /// <summary>For the first start: whether this user also runs Murmur in another Windows session.</summary>
    public bool RunsInAnotherSession()
    {
        everySession?.Dispose(); // what still exists without this handle belongs to another session
        try { return Exists(EverySession(name)); }
        finally { everySession = HoldEverySession(); }
    }

    static bool Exists(string name)
    {
        try
        {
            if (!Mutex.TryOpenExisting(name, out var running)) return false;
            running.Dispose();
            return true;
        }
        catch (UnauthorizedAccessException) { return true; } // it exists, for another user
    }

    /// <summary>For a later start: signals the running one and lets it take the foreground, a right Windows gives only to the process the person just opened. False when Windows does not let this start reach it.</summary>
    public bool AskToOpen()
    {
        if (openAgain is null || mutex is null) return false;
        AllowSetForegroundWindow(AnyProcess);
        return openAgain.Set();
    }

    /// <summary>For the first start: calls <paramref name="open"/> on a pool thread for each later start, including one that came before this call.</summary>
    public void OnOpen(Action open) =>
        wait = ThreadPool.RegisterWaitForSingleObject(openAgain!, (_, _) => open(), null, Timeout.Infinite, executeOnlyOnce: false);

    public void Dispose()
    {
        wait?.Unregister(null);
        everySession?.Dispose();
        mutex?.Dispose();
        openAgain?.Dispose();
    }

    const uint AnyProcess = 0xFFFFFFFF; // ASFW_ANY
    [DllImport("user32.dll")] static extern bool AllowSetForegroundWindow(uint processId);
}
