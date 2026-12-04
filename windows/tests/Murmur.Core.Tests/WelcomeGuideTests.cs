// The four-page first-run guide: its sums (equal to Insights), its states and its persistence. Synthetic text only.
using Murmur.Core;

namespace Murmur.Core.Tests;

public class WelcomeGuideTests
{
    static (WelcomeGuide Guide, InMemorySettingsStore Store) Make() { var store = new InMemorySettingsStore(); return (new(store), store); }
    static string Chars(int n) => new('x', n);

    [Fact]
    public void RatioUsesFiveCharacterWordsAndInsightsTypingSpeed()
    {
        var pace = OnboardingPace.Measure(Chars(260), 10); // 52 words
        Assert.Equal(52, pace.Words);
        Assert.Equal(52 / Insights.TypingWPM * 60, pace.Typed, 6);
        Assert.Equal(pace.Typed / 10, pace.Ratio, 6);
    }

    [Fact]
    public void SameTextAndDurationAsInsightsGiveTheSameSecondsSaved()
    {
        var final = Chars(400);
        var item = new InsightsItem(DateTimeOffset.UnixEpoch, final, final, 12, null);
        var stats = Assert.IsType<Insights.Stats>(Insights.Compute([item], true, DateTimeOffset.UnixEpoch, TimeZoneInfo.Utc));
        var pace = OnboardingPace.Measure(final, 12);
        Assert.Equal(stats.SecondsSaved!.Value, pace.Typed - pace.Said, 6);
        Assert.Equal(Tips.SecondsSaved(final, 12), pace.Typed - pace.Said, 6);
    }

    [Fact]
    public void WinStartsAtOnePointTwo()
    {
        var typed = Chars(260); // 52 words at 51.56 wpm
        var seconds = 52 / Insights.TypingWPM * 60;
        Assert.True(OnboardingPace.Measure(typed, seconds / 1.2).Win);
        Assert.False(OnboardingPace.Measure(typed, seconds / 1.19).Win);
        Assert.False(OnboardingPace.Measure(typed, seconds / 1.19).Ratio >= 1.2 || OnboardingPace.Measure(typed, seconds / 1.19).Win);
        Assert.False(OnboardingPace.Measure("", 5).Win);
        Assert.False(OnboardingPace.Measure(typed, 0).Win);
    }

    [Theory]
    [InlineData(1.0, "1×")]
    [InlineData(1.24, "1.2×")]
    [InlineData(1.25, "1.3×")]
    [InlineData(2.0, "2×")]
    [InlineData(10.04, "10×")]
    [InlineData(10.5, "10.5×")]
    public void RatioDisplay(double ratio, string shown) => Assert.Equal(shown, OnboardingPace.Times(ratio));

    [Fact]
    public void OwnSpeedOverridesTheAverageWhenUsable()
    {
        Assert.Equal(80, OnboardingPace.Measure(Chars(400), 10, 80).Wpm);
        Assert.Equal(Insights.TypingWPM, OnboardingPace.Measure(Chars(400), 10, 5).Wpm);
        Assert.Equal(Insights.TypingWPM, OnboardingPace.Measure(Chars(400), 10, 500).Wpm);
        Assert.Equal(Insights.TypingWPM, OnboardingPace.Measure(Chars(400), 10, double.NaN).Wpm);
    }

    [Fact]
    public void DayFiguresFollowTheFirstDictationsPace()
    {
        var pace = OnboardingPace.Measure(Chars(300), 8); // 60 words in 8 s = 450 wpm
        Assert.Equal((int)Math.Round(OnboardingPace.DailyWords / Insights.TypingWPM, MidpointRounding.AwayFromZero), pace.DayTypedMinutes);
        Assert.Equal((int)Math.Round(OnboardingPace.DailyWords / (60 / 8.0 * 60), MidpointRounding.AwayFromZero), pace.DaySaidMinutes);
        Assert.Equal(pace.DayTypedMinutes - pace.DaySaidMinutes, pace.MinutesBack);
        Assert.Equal(1900, OnboardingPace.DailyWords);
    }

    [Fact]
    public void BarsAreToScale()
    {
        var pace = OnboardingPace.Measure(Chars(260), 10);
        Assert.Equal(10 / pace.Typed, pace.SaidShare, 9);
        Assert.Equal(pace.DaySaidMinutes / (double)pace.DayTypedMinutes, pace.DaySaidShare, 9);
    }

    [Fact]
    public void ASlowFirstTryIsCoachedAndTheSecondAlwaysGetsAnAward()
    {
        var fast = OnboardingPace.Measure(Chars(260), 5);
        var slow = OnboardingPace.Measure(Chars(260), 60);
        Assert.Equal(FirstTry.Win, WelcomeGuide.Receive(fast, 1));
        Assert.Equal(FirstTry.Coach, WelcomeGuide.Receive(slow, 1));
        Assert.Equal(FirstTry.Award, WelcomeGuide.Receive(slow, 2));
        Assert.Equal(FirstTry.Win, WelcomeGuide.Receive(fast, 2));
        Assert.Equal(FirstTry.Award, WelcomeGuide.Receive(slow, 1, sample: true));
    }

    [Fact]
    public void OnlyUsableStylesAreOffered()
    {
        Assert.Equal([CleanupStyle.Faithful, CleanupStyle.Natural], WelcomeGuide.UsableStyles(CleanupChoice.LocalRules, false));
        Assert.Equal([CleanupStyle.Faithful, CleanupStyle.Natural, CleanupStyle.Polish, CleanupStyle.Professional], WelcomeGuide.UsableStyles(CleanupChoice.LocalRules, true));
        Assert.Equal(4, WelcomeGuide.UsableStyles(CleanupChoice.CustomAPI, false).Count);
        Assert.Equal(2, WelcomeGuide.UsableStyles(CleanupChoice.LocalModel, false).Count);
    }

    [Fact]
    public void NewInstallOpensAtPageOneAndAnOldSavedStepIsIgnored()
    {
        var (guide, store) = Make();
        Assert.True(guide.OpensAtLaunch(false));
        Assert.Equal(GuidePage.Writing, guide.Page);
        store.Set(WelcomeGuide.OldStepKey, 5L);
        Assert.Equal(GuidePage.Writing, guide.Page);
        foreach (GuidePage page in Enum.GetValues<GuidePage>()) { guide.Page = page; Assert.Equal(page, guide.Page); }
        store.Set(WelcomeGuide.PageKey, 42L);
        Assert.Equal(GuidePage.Writing, guide.Page);
        store.Set(WelcomeGuide.PageKey, -3L);
        Assert.Equal(GuidePage.Writing, guide.Page);
        store.Set(WelcomeGuide.PageKey, "nonsense");
        Assert.Equal(GuidePage.Writing, guide.Page);
    }

    [Fact]
    public void PicksStyleSpeedAndDetailsPersist()
    {
        var (guide, store) = Make();
        guide.Pick([GuideUse.Notes, GuideUse.Messages]);
        guide.First = GuideUse.Messages;
        guide.Style = CleanupStyle.Natural;
        guide.OwnWpm = 70;
        guide.Details = true;
        var again = new WelcomeGuide(store);
        Assert.Equal([GuideUse.Notes, GuideUse.Messages], again.Uses);
        Assert.Equal(GuideUse.Messages, again.First);
        Assert.Equal(CleanupStyle.Natural, again.Style);
        Assert.Equal(70, again.OwnWpm);
        Assert.True(again.Details);
        again.Pick([GuideUse.Notes]);
        Assert.Equal(GuideUse.Notes, again.First); // the first use follows the picks
        Assert.Null(again.Style);
        store.Set(WelcomeGuide.UsesKey, "Notes,Bogus,Notes,99");
        Assert.Equal([GuideUse.Notes], again.Uses);
        store.Set(WelcomeGuide.WpmKey, 4000.0);
        Assert.Null(again.OwnWpm);
    }

    [Fact]
    public void CompletionReplayAndUpgrade()
    {
        var (guide, store) = Make();
        guide.Page = GuidePage.Voice;
        guide.Complete();
        Assert.True(!guide.OpensAtLaunch(false) && Convert.ToInt32(store.Get(WelcomeGuide.CompletedKey)) == WelcomeGuide.Version);
        Assert.Equal(GuidePage.Writing, guide.Page);
        store.Set(WelcomeGuide.CompletedKey, (long)(WelcomeGuide.Version - 1));
        Assert.True(guide.OpensAtLaunch(true));
        guide.Complete();
        guide.Page = GuidePage.Everywhere;
        guide.Replay();
        Assert.Equal(GuidePage.Writing, guide.Page);
        Assert.False(guide.OpensAtLaunch(false));

        var (upgraded, _) = Make();
        Assert.False(upgraded.OpensAtLaunch(true)); // an install that predates the guide's version stamp counts as seen
        var (fresh, _) = Make();
        Assert.True(fresh.OpensAtLaunch(false));
    }

    [Fact]
    public void EveryUseHasFourSamplesAndNoLeftoverMacWords()
    {
        foreach (var use in Enum.GetValues<GuideUse>())
        {
            var t = GuideText.For(use);
            Assert.Equal(4, t.Sample.Length);
            Assert.All(t.Apps, a => Assert.DoesNotContain("iMessage", a));
        }
        Assert.DoesNotContain("Mac", GuideText.SayMore);
        Assert.DoesNotContain("macOS", GuideText.MicDenied);
    }
}
