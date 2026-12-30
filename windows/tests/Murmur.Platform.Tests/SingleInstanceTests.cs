using System.Security.AccessControl;
using System.Security.Principal;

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
    public void ALockWindowsRefusesIsReported()
    {
        // As when the running one was started as administrator: this user has no right to it.
        var systemOnly = new EventWaitHandleSecurity();
        systemOnly.AddAccessRule(new(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), EventWaitHandleRights.FullControl, AccessControlType.Allow));
        using var foreign = EventWaitHandleAcl.Create(false, EventResetMode.AutoReset, name + ".Open", out _, systemOnly);
        Assert.Throws<UnauthorizedAccessException>(() => EventWaitHandle.OpenExisting(name + ".Open"));
        AssertReported();
    }

    [Fact]
    public void ALockFromAnOlderVersionIsReported()
    {
        using var foreign = new EventWaitHandle(false, EventResetMode.AutoReset, name + ".Open");
        AssertReported();
    }

    void AssertReported()
    {
        using var later = new SingleInstance(name);
        Assert.False(later.IsFirst);
        Assert.False(later.AskToOpen());
    }

    /// <summary>Not the default rights of the process: those of one started as administrator can leave its own user out.</summary>
    [Fact]
    public void TheLockBelongsToTheUserNotToTheRightsMurmurWasStartedWith()
    {
        using var running = new SingleInstance(name);
        using var openAgain = EventWaitHandle.OpenExisting(name + ".Open");
        using var mutex = Mutex.OpenExisting(name);
        var me = WindowsIdentity.GetCurrent().User!;
        var openRights = openAgain.GetAccessControl();
        Assert.Equal(me, openRights.GetOwner(typeof(SecurityIdentifier)));
        Assert.Equal([me], openRights.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<EventWaitHandleAccessRule>()
            .Where(r => r.EventWaitHandleRights.HasFlag(EventWaitHandleRights.Modify | EventWaitHandleRights.Synchronize)).Select(r => r.IdentityReference));
        var mutexRights = mutex.GetAccessControl();
        Assert.Equal(me, mutexRights.GetOwner(typeof(SecurityIdentifier)));
        Assert.Equal([me], mutexRights.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<MutexAccessRule>()
            .Where(r => r.MutexRights.HasFlag(MutexRights.Modify | MutexRights.Synchronize)).Select(r => r.IdentityReference));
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
