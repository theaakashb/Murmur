namespace Murmur.Platform.Tests;

/// <summary>The handover itself. harness/second-start.ps1 checks it, and the window it opens, with the real app.</summary>
public sealed class SingleInstanceTests
{
    readonly string name = @"Local\Murmur.Tests." + Guid.NewGuid().ToString("N");

    [Fact]
    public void EveryLaterStartReachesTheRunningOne()
    {
        using var opened = new SemaphoreSlim(0);
        using var running = new SingleInstance(name);
        Assert.True(running.IsFirst);
        running.OnOpen(() => opened.Release());
        for (int i = 0; i < 2; i++)
        {
            using var later = new SingleInstance(name);
            Assert.False(later.IsFirst);
            later.AskToOpen();
            Assert.True(opened.Wait(TimeSpan.FromSeconds(10)));
        }
    }

    [Fact]
    public void AStartDuringLaunchIsNotLost()
    {
        using var opened = new SemaphoreSlim(0);
        using var running = new SingleInstance(name);
        using (var later = new SingleInstance(name)) later.AskToOpen();
        running.OnOpen(() => opened.Release());
        Assert.True(opened.Wait(TimeSpan.FromSeconds(10)));
    }

    [Fact]
    public void IsRunningOnlyWhileOneRuns()
    {
        Assert.False(SingleInstance.IsRunning(name));
        using (new SingleInstance(name)) Assert.True(SingleInstance.IsRunning(name));
        Assert.False(SingleInstance.IsRunning(name));
    }

    [Fact]
    public void AnotherNameStaysSeparate()
    {
        using var opened = new SemaphoreSlim(0);
        using var running = new SingleInstance(name);
        running.OnOpen(() => opened.Release());
        using var other = new SingleInstance(name + "x");
        Assert.True(other.IsFirst);
        other.AskToOpen();
        Assert.False(opened.Wait(TimeSpan.FromMilliseconds(500)));
    }

    [Fact]
    public void ALockWindowsKeepsFromThisStartIsReported()
    {
        // Without the options of SingleInstance this lock also lets others in, so Windows refuses it to a start that uses them.
        using var foreign = new EventWaitHandle(false, EventResetMode.AutoReset, name + ".Open");
        using var later = new SingleInstance(name);
        Assert.False(later.IsFirst);
        Assert.False(later.AskToOpen());
    }

    [Fact]
    public void ARunningMurmurSeesOneInAnotherSession()
    {
        using var running = new SingleInstance(name);
        Assert.False(running.RunsInAnotherSession());
        Assert.False(running.RunsInAnotherSession()); // asking does not make it see itself
        using (OtherSession(name))
        {
            Assert.True(running.RunsInAnotherSession());
            using var separate = new SingleInstance(name + "x");
            Assert.False(separate.RunsInAnotherSession());
        }
        Assert.False(running.RunsInAnotherSession());
    }

    [Fact]
    public void AStartSeesAMurmurInAnotherSessionAndStillOpens()
    {
        using var other = OtherSession(name);
        Assert.True(SingleInstance.IsRunning(name));
        Assert.False(SingleInstance.IsRunning(name + "x"));
        using var here = new SingleInstance(name);
        Assert.True(here.IsFirst);
    }

    /// <summary>What a Murmur in another Windows session looks like from this one: its Local\ names are out of sight, only the shared one shows.</summary>
    static Mutex OtherSession(string name) => new(false, SingleInstance.EverySession(name), new NamedWaitHandleOptions { CurrentSessionOnly = false });
}
