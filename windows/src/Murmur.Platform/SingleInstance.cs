using System.Runtime.InteropServices;

namespace Murmur.Platform;

/// <summary>One running Murmur per name. A later start asks the running one to show its window, then ends.</summary>
public sealed class SingleInstance : IDisposable
{
    readonly EventWaitHandle openAgain;
    readonly Mutex mutex;
    RegisteredWaitHandle? wait;

    public bool IsFirst { get; }

    public SingleInstance(string name)
    {
        // Event before mutex: whoever loses the mutex signals an event the winner already holds, and the signal stays set until the winner listens.
        openAgain = new EventWaitHandle(false, EventResetMode.AutoReset, name + ".Open");
        mutex = new Mutex(true, name, out var first);
        IsFirst = first;
    }

    /// <summary>Whether a Murmur with this name runs now, without becoming it.</summary>
    public static bool IsRunning(string name)
    {
        try
        {
            if (!Mutex.TryOpenExisting(name, out var running)) return false;
            running.Dispose();
            return true;
        }
        catch (UnauthorizedAccessException) { return true; } // it exists, started as administrator
    }

    /// <summary>For a later start: signals the running one and lets it take the foreground, a right Windows gives only to the process the person just opened.</summary>
    public void AskToOpen()
    {
        AllowSetForegroundWindow(AnyProcess);
        openAgain.Set();
    }

    /// <summary>For the first start: calls <paramref name="open"/> on a pool thread for each later start, including one that came before this call.</summary>
    public void OnOpen(Action open) =>
        wait = ThreadPool.RegisterWaitForSingleObject(openAgain, (_, _) => open(), null, Timeout.Infinite, executeOnlyOnce: false);

    public void Dispose()
    {
        wait?.Unregister(null);
        mutex.Dispose();
        openAgain.Dispose();
    }

    const uint AnyProcess = 0xFFFFFFFF; // ASFW_ANY
    [DllImport("user32.dll")] static extern bool AllowSetForegroundWindow(uint processId);
}
