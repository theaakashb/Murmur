using Murmur.Core;

namespace Murmur.Core.Tests;

public class OnboardingTextTests
{
    [Fact]
    public void OnlyAFinishedDownloadNotifiesAndOnlyWhenMurmurIsNotInFront()
    {
        Assert.True(OnboardingText.ShouldNotify(null, murmurIsForeground: false));
        Assert.False(OnboardingText.ShouldNotify(null, murmurIsForeground: true));
        Assert.False(OnboardingText.ShouldNotify(ModelDownloadError.Cancelled, false));
        Assert.False(OnboardingText.ShouldNotify(ModelDownloadError.Busy, false));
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
    public void DownloadButtonCarriesTheNameAndSize()
    {
        Assert.Equal("Download Parakeet (670.6 MB)", OnboardingText.DownloadButton("Parakeet", "670.6 MB"));
        Assert.Equal("Download Parakeet", OnboardingText.DownloadButton("Parakeet", ""));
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
