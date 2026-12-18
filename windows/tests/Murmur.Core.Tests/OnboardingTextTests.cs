using Murmur.Core;

namespace Murmur.Core.Tests;

public class OnboardingTextTests
{
    [Fact]
    public void OnlyAFinishedDownloadNotifiesAndOnlyWhenMurmurIsNotInFront()
    {
        // (error, murmurIsForeground, guideShowing) -> action
        (ModelDownloadError? Error, bool Foreground, bool Guide, NoticeAction Expected)[] cases =
        [
            (null, false, false, NoticeAction.Post),
            (null, true, false, NoticeAction.Ignore),     // the user is looking at Murmur
            (null, false, true, NoticeAction.Deferred),   // guide on screen, user in another app: hold the notice
            (null, true, true, NoticeAction.Ignore),      // the user is looking at the guide, which shows readiness
            (ModelDownloadError.Cancelled, false, false, NoticeAction.Ignore),
            (ModelDownloadError.Busy, false, true, NoticeAction.Ignore),
        ];
        foreach (var c in cases) Assert.Equal(c.Expected, OnboardingText.NoticeActionFor(c.Error, c.Foreground, c.Guide));
    }

    [Fact]
    public void NoticeHeldWhileTheGuideIsOnScreenIsShownWhenItCloses()
    {
        var cleanup = new ModelNotice(ModelNoticeKind.Cleanup, "Murmur Cleanup 1.2B", "Right Ctrl");
        var speech = new ModelNotice(ModelNoticeKind.Speech, "Parakeet", "Right Ctrl");
        var gate = new NoticeGate();

        // Guide on screen, user in another app: held, not dropped.
        Assert.Equal(NoticeAction.Deferred, gate.Arrive(cleanup, null, murmurIsForeground: false, guideShowing: true));
        Assert.Equal([cleanup], gate.Pending);
        // Finish Later closes the guide: the held notice shows now.
        Assert.Equal([cleanup], gate.GuideClosed());
        Assert.Empty(gate.Pending);
        Assert.Empty(gate.GuideClosed());

        // Two downloads finishing during the guide both wait and both show when it closes.
        Assert.Equal(NoticeAction.Deferred, gate.Arrive(cleanup, null, false, true));
        Assert.Equal(NoticeAction.Deferred, gate.Arrive(speech, null, false, true));
        Assert.Equal([cleanup, speech], gate.GuideClosed());
        Assert.Empty(gate.Pending);

        // The guide was finished with Finish Later earlier: closed but unfinished never holds a notice.
        Assert.Equal(NoticeAction.Post, gate.Arrive(cleanup, null, murmurIsForeground: false, guideShowing: false));
        Assert.Empty(gate.Pending);

        // A failed or cancelled download is never held, and a notice while looking at the guide is ignored.
        Assert.Equal(NoticeAction.Ignore, gate.Arrive(cleanup, ModelDownloadError.Cancelled, false, true));
        Assert.Equal(NoticeAction.Ignore, gate.Arrive(cleanup, null, murmurIsForeground: true, guideShowing: true));
        Assert.Empty(gate.Pending);
    }

    [Fact]
    public void TheToastGatesOnTheGuideActuallyBeingOnScreenAndFlushesWhenItCloses()
    {
        var root = ModelTestSupport.RepoRoot();
        var toast = File.ReadAllText(Path.Combine(root, "windows", "src", "Murmur.App", "ModelToast.cs"));
        var app = File.ReadAllText(Path.Combine(root, "windows", "src", "Murmur.App", "App.xaml.cs"));
        var native = File.ReadAllText(Path.Combine(root, "windows", "src", "Murmur.App", "Native.cs"));
        Assert.Contains("gate.Arrive(notice, error, Native.ForegroundIsThisProcess(), guideShowing())", toast);
        Assert.Contains("foreach (var notice in gate.GuideClosed()) Show(notice);", toast);
        Assert.DoesNotContain("opensAtLaunch", toast); // the guide on screen, not whether it was finished
        Assert.Contains("new ModelToast(queue, () => this.welcome is not null, GuideShowing, OpenFromToast)", app);
        Assert.Contains("Native.IsWindowVisible(hwnd) && !Native.IsIconic(hwnd)", app); // visible and not minimized
        Assert.Contains("welcome.Closed += (_, _) => { welcome = null; toast?.GuideClosed(); };", app);
        Assert.Contains("welcome.AppWindow.Changed += (_, _) => { if (!GuideShowing()) toast?.GuideClosed(); };", app);
        Assert.DoesNotContain("DidPresenterChange", app); // a user minimize sets neither flag
        var welcome = File.ReadAllText(Path.Combine(root, "windows", "src", "Murmur.App", "WelcomeWindow.cs"));
        Assert.Contains("welcome.Minimized += () => { if (!GuideShowing()) toast?.GuideClosed(); };", app);
        Assert.Contains("Minimized?.Invoke();", welcome); // the guide's own minimize (Go to My App) also releases held notices
        Assert.Contains("IsWindowVisible", native);
        Assert.Contains("IsIconic", native);
    }

    [Fact]
    public void BodiesNameTheModelAndTheNextStep()
    {
        Assert.Equal("Parakeet finished downloading. Hold Right Ctrl to start dictating.", OnboardingText.NoticeBody(ModelNoticeKind.Speech, "Parakeet", "Right Ctrl"));
        Assert.Equal("Gemma finished downloading. Cleanup is on.", OnboardingText.NoticeBody(ModelNoticeKind.Cleanup, "Gemma", "Right Ctrl"));
        Assert.Equal("Murmur is ready", OnboardingText.NoticeTitle);
        Assert.Equal("Open Murmur", OnboardingText.NoticeButton);
    }

    [Fact]
    public void ClickOpensWelcomeWhenItIsOpenElseHome()
    {
        Assert.Equal(ModelNoticeTarget.Welcome, OnboardingText.NoticeTarget(true));
        Assert.Equal(ModelNoticeTarget.Home, OnboardingText.NoticeTarget(false));
    }

    [Fact]
    public void UpdateNoticeHasTheMacWording()
    {
        Assert.Equal("Model update available", OnboardingText.UpdateTitle);
        Assert.Equal("This version of Murmur uses a new Murmur Cleanup 1.2B. Click to download it in Settings.", OnboardingText.UpdateBody(["Murmur Cleanup 1.2B"]));
        Assert.Contains("new A and B.", OnboardingText.UpdateBody(["A", "B"]));
        Assert.Contains("new A, B and C.", OnboardingText.UpdateBody(["A", "B", "C"]));
    }

    [Fact]
    public void UpdateNoticePostsOncePerBuildOnlyForAnOutdatedChosenModel()
    {
        Assert.True(OnboardingText.AnnouncesUpdate(oldModelOnDisk: true, newModelReady: false, chosen: true, build: "0.3.9", noticedBuild: ""));
        Assert.False(OnboardingText.AnnouncesUpdate(true, false, true, "0.3.9", "0.3.9"));   // already posted for this build
        Assert.True(OnboardingText.AnnouncesUpdate(true, false, true, "0.3.10", "0.3.9"));
        Assert.False(OnboardingText.AnnouncesUpdate(false, false, true, "0.3.9", ""));       // never had the old model
        Assert.False(OnboardingText.AnnouncesUpdate(true, true, true, "0.3.9", ""));         // the new one is installed
        Assert.False(OnboardingText.AnnouncesUpdate(true, false, false, "0.3.9", ""));       // cleanup runs on another route
    }
}
