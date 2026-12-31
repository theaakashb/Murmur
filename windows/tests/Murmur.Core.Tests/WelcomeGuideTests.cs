// The four-page first-run guide: its sums (equal to Insights), its states and its persistence. Synthetic text only.
using Murmur.Core;

namespace Murmur.Core.Tests;

public class WelcomeGuideTests
{
    static (WelcomeGuide Guide, InMemorySettingsStore Store) Make() { var store = new InMemorySettingsStore(); return (new(store), store); }
    static string Chars(int n) => new('x', n);

    // An already-clean sentence comes out the same in the styles' previews; page three then shows the sample sentence instead.
    [Fact]
    public void APreviewReadsTrimmedLowercasedWithoutFinalPunctuation()
    {
        Assert.Equal("hi, sam, how are you", WelcomeGuide.ReadAlike("  Hi, Sam, how are you? "));
        Assert.Equal("really", WelcomeGuide.ReadAlike("Really?!"));
    }

    [Fact]
    public void PreviewsTheSameInEveryStyleWhateverTheCaseOrFinalPunctuationAreOne() =>
        Assert.True(WelcomeGuide.PreviewsMatch(["Hi, Sam, how are you?", "hi, sam, how are you.", "HI SAM, HOW ARE YOU?"]));

    [Fact]
    public void AnyTwoPreviewsReadingTheSameLeavesNoComparison()
    {
        Assert.True(WelcomeGuide.PreviewsMatch(["Different.", "Same?", "same!"]));
        Assert.True(WelcomeGuide.PreviewsMatch(["Same.", "Same.", "Different."]));
    }

    [Fact]
    public void ThreeDifferentPreviewsKeepTheUsersOwnSentence() =>
        Assert.False(WelcomeGuide.PreviewsMatch(["Um, hey Sam, so I'm running late.", "Hey Sam, running fifteen minutes late.", "Hi Sam, I'm running late."]));

    [Fact]
    public void ASingleOfferedPreviewOrNoneIsNeverAMatch()
    {
        Assert.False(WelcomeGuide.PreviewsMatch(["Only Natural, before the model is ready."]));
        Assert.False(WelcomeGuide.PreviewsMatch([]));
    }

    [Fact]
    public void PunctuationInsideTheSentenceStillTellsTheStylesApart() => Assert.False(WelcomeGuide.PreviewsMatch(["Hi Sam.", "Hi, Sam."]));

    [Fact]
    public void TheSwappedLineSaysTheSentenceWasAlreadyCleanAndASampleStandsIn()
    {
        Assert.Contains("already clean", GuideText.AlreadyClean);
        Assert.Contains("sample", GuideText.AlreadyClean);
    }

    // Page three's preview pass: which sentence is shown, where the stored sample stands in, and when a stale pass is dropped.
    static readonly string[] PassStyles = ["natural", "polish", "pro"];
    static readonly Dictionary<string, string> Stored = new() { ["natural"] = "Stored N", ["polish"] = "Stored P", ["pro"] = "Stored Pro" };
    const string SampleRaw = "sample raw";

    static async Task<(WelcomeGuide.PreviewOutcome<string>? Out, List<(string Text, string Style)> Asked)> Pass(string raw, Func<string, string, string?> preview, Func<bool>? current = null)
    {
        var asked = new List<(string, string)>();
        var outcome = await WelcomeGuide.PreviewPass(raw, PassStyles, SampleRaw, Stored, (text, style) => { asked.Add((text, style)); return Task.FromResult(preview(text, style)); }, current ?? (() => true));
        return (outcome, asked);
    }

    [Fact]
    public async Task DistinctPreviewsKeepTheUsersOwnSentenceAndNeverSendTheSample()
    {
        var (o, asked) = await Pass("um hi", (text, style) => text == SampleRaw ? "unexpected" : $"{style}: {text}");
        Assert.NotNull(o);
        Assert.False(o.Same); Assert.False(o.Failed); Assert.Empty(o.SamplePreviews);
        Assert.Equal(new Dictionary<string, string> { ["natural"] = "natural: um hi", ["polish"] = "polish: um hi", ["pro"] = "pro: um hi" }, o.Previews);
        Assert.Equal(["um hi", "um hi", "um hi"], asked.Select(x => x.Text));
    }

    [Fact]
    public async Task AlikePreviewsSwapToTheSampleThroughTheSameRoute()
    {
        var (all, asked) = await Pass("Hi, Sam.", (text, style) => text == SampleRaw ? $"{style} sample" : "Hi, Sam.");
        Assert.True(all!.Same);
        Assert.Equal(new Dictionary<string, string> { ["natural"] = "natural sample", ["polish"] = "polish sample", ["pro"] = "pro sample" }, all.SamplePreviews);
        Assert.Equal(["Hi, Sam.", "Hi, Sam.", "Hi, Sam.", SampleRaw, SampleRaw, SampleRaw], asked.Select(x => x.Text));
        var (two, _) = await Pass("Hi, Sam.", (text, style) => text == SampleRaw ? $"{style} sample" : style == "pro" ? "Hi, Sam!" : "Hi, Sam.");
        Assert.True(two!.Same);
        Assert.Equal("pro sample", two.SamplePreviews["pro"]);
    }

    [Fact]
    public async Task AStyleTheRouteCannotProduceFailsThePassWithoutSwapping()
    {
        var (o, asked) = await Pass("um hi", (text, style) => style == "pro" ? null : $"{style}: {text}");
        Assert.True(o!.Failed); Assert.False(o.Same); Assert.Empty(o.SamplePreviews);
        Assert.DoesNotContain(asked, x => x.Text == SampleRaw);
    }

    [Fact]
    public async Task ASingleOfferedStyleNeverSwaps()
    {
        var o = await WelcomeGuide.PreviewPass("um hi", ["natural"], SampleRaw, Stored, (text, _) => Task.FromResult<string?>(text), () => true);
        Assert.False(o!.Same); Assert.Empty(o.SamplePreviews);
    }

    [Fact]
    public async Task TheStoredSampleStandsInForASampleStyleTheRouteCannotProduce()
    {
        var (o, _) = await Pass("Hi, Sam.", (text, style) => text == SampleRaw ? (style == "polish" ? null : $"{style} sample") : "Hi, Sam.");
        Assert.True(o!.Same);
        Assert.Equal(new Dictionary<string, string> { ["natural"] = "natural sample", ["polish"] = "Stored P", ["pro"] = "pro sample" }, o.SamplePreviews);
    }

    [Fact]
    public async Task WhenTheSamplesOwnPreviewsReadAlikeTheStoredSamplesStandInForEveryStyle()
    {
        var (all, _) = await Pass("Hi, Sam.", (text, _) => text == SampleRaw ? SampleRaw : "Hi, Sam.");
        Assert.True(all!.Same); Assert.Equal(Stored, all.SamplePreviews);
        var (two, _) = await Pass("Hi, Sam.", (text, style) => text == SampleRaw ? (style == "pro" ? "Different" : "Same") : "Hi, Sam.");
        Assert.True(two!.Same); Assert.Equal(Stored, two.SamplePreviews);
    }

    [Fact]
    public async Task APassWhoseSourceChangedBetweenAwaitsDropsItsResult()
    {
        var calls = 0;
        var (o, _) = await Pass("um hi", (text, _) => $"{text} ok", () => ++calls < 2);
        Assert.Null(o);
    }

    [Fact]
    public async Task ACancelledPassDropsItsResult()
    {
        using var cts = new CancellationTokenSource();
        var task = WelcomeGuide.PreviewPass("um hi", PassStyles, SampleRaw, Stored, async (text, _) => { await Task.Delay(20); return (string?)$"{text} ok"; }, () => true, cts.Token);
        cts.Cancel();
        Assert.Null(await task);
    }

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
        var typed = string.Join(' ', Enumerable.Repeat("words", 52)); // 52 real words
        var seconds = OnboardingPace.Measure(typed, 10).Typed;
        Assert.True(OnboardingPace.Measure(typed, seconds / 1.2).Win);
        Assert.False(OnboardingPace.Measure(typed, seconds / 1.19).Win);
        Assert.False(OnboardingPace.Measure(typed, seconds / 1.19).Ratio >= 1.2 || OnboardingPace.Measure(typed, seconds / 1.19).Win);
        Assert.False(OnboardingPace.Measure("", 5).Win);
        Assert.False(OnboardingPace.Measure(typed, 0).Win);
    }

    [Fact]
    public void RealSpokenWordsGateTheSpeedResultAtFive()
    {
        Assert.Equal(1, OnboardingPace.SpokenWords("Okay."));
        Assert.Equal(3, OnboardingPace.SpokenWords("um, uh, okay."));
        Assert.Equal(0, OnboardingPace.SpokenWords("  "));
        Assert.Equal(5, OnboardingPace.SpokenWords("one two three four five"));
        var oneWord = OnboardingPace.Measure("Okay.", 0.2);
        var fourWords = OnboardingPace.Measure("one two three four", 0.5);
        var fiveWords = OnboardingPace.Measure("one two three four five", 1);
        Assert.True(oneWord.Ratio > OnboardingPace.WinRatio && !oneWord.Win && !oneWord.EnoughWords);
        Assert.True(fourWords.Ratio > OnboardingPace.WinRatio && !fourWords.Win && !fourWords.EnoughWords);
        Assert.True(fiveWords.Win && fiveWords.EnoughWords && fiveWords.Spoken == 5);
        Assert.Equal(FirstTry.TooShort, WelcomeGuide.Receive(oneWord, 1));
        Assert.Equal(FirstTry.TooShort, WelcomeGuide.Receive(oneWord, 2));
        Assert.Equal("Say a full sentence.", GuideText.TooShortTitle);
        Assert.Equal("At least five words, then press Try Again.", GuideText.TooShortShort);
    }

    [Fact]
    public void ScriptsWrittenWithoutSpacesCountOneWordPerCharacter()
    {
        Assert.Equal(13, OnboardingPace.SpokenWords("今日はとてもいい天気ですね。"));
        Assert.Equal(9, OnboardingPace.SpokenWords("我今天想去公园散步。"));
        Assert.Equal(2, OnboardingPace.SpokenWords("はい。"));
        Assert.Equal(2, OnboardingPace.SpokenWords("你好。"));
        Assert.Equal(4, OnboardingPace.SpokenWords("Hello 今日は"));
        var japanese = OnboardingPace.Measure("今日はとてもいい天気ですね。", 0.5);
        var chinese = OnboardingPace.Measure("我今天想去公园散步。", 1);
        Assert.True(japanese.EnoughWords && japanese.Win && japanese.Spoken == 13);
        Assert.True(chinese.EnoughWords && chinese.Spoken == 9);
        Assert.False(OnboardingPace.Measure("はい。", 0.2).EnoughWords);
        Assert.False(OnboardingPace.Measure("你好。", 0.2).EnoughWords);
    }

    [Fact]
    public void LettersAndNumbersFollowTheMacsSwiftPredicates()
    {
        // Khmer nikahit (U+17C6) is outside the unspaced ranges and is a letter in Swift but not in .NET's L* categories.
        Assert.Equal(4, OnboardingPace.SpokenWords("ខ្ញុំ"));
        Assert.Equal(2, OnboardingPace.SpokenWords("ធំ"));
        Assert.False(OnboardingPace.Measure("ខ្ញុំ", 0.1).EnoughWords);
        // Non-decimal numbers are isNumber in Swift (No/Nl) but not IsDigit in .NET.
        Assert.Equal(1, OnboardingPace.SpokenWords("½"));
        Assert.Equal(1, OnboardingPace.SpokenWords("①"));
        Assert.Equal(1, OnboardingPace.SpokenWords("〇"));
    }

    [Fact]
    public void ATooShortTryDoesNotUseUpTheCoachedRetry()
    {
        var slowText = string.Join(' ', Enumerable.Repeat("word", 20));
        var shortTry = OnboardingPace.Measure("Okay.", 0.2);
        var slow = OnboardingPace.Measure(slowText, 600);
        var afterShort = WelcomeGuide.CountTry(shortTry, 0);
        Assert.Equal(0, afterShort);
        Assert.Equal(FirstTry.TooShort, WelcomeGuide.Receive(shortTry, afterShort));
        var afterSlow = WelcomeGuide.CountTry(slow, afterShort);
        Assert.Equal(1, afterSlow);
        Assert.Equal(FirstTry.Coach, WelcomeGuide.Receive(slow, afterSlow));
        var afterSecond = WelcomeGuide.CountTry(slow, afterSlow);
        Assert.Equal(2, afterSecond);
        Assert.Equal(FirstTry.Award, WelcomeGuide.Receive(slow, afterSecond));
        Assert.False(WelcomeGuide.CanContinue(GuidePage.FirstWords, usesChosen: true, heard: true, tooShort: true, styleChosen: false, realDone: false));
        Assert.True(WelcomeGuide.CanContinue(GuidePage.FirstWords, usesChosen: true, heard: true, tooShort: false, styleChosen: false, realDone: false));
    }

    [Fact]
    public void EverySampleSentenceIsLongEnoughToContinue()
    {
        foreach (var use in Enum.GetValues<GuideUse>())
        {
            var t = GuideText.For(use);
            var pace = OnboardingPace.Measure(t.Sample[0], 8);
            Assert.True(pace.EnoughWords);
            Assert.NotEqual(FirstTry.TooShort, WelcomeGuide.Receive(pace, 1, sample: true));
        }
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
        Assert.Equal(3000, OnboardingPace.DailyWords);
        // 2.9x: 52 words said in 8 s at the average pace
        var sample = OnboardingPace.Measure(new string('x', 5 * 52), 8);
        Assert.Equal(58, sample.DayTypedMinutes);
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
        var words = string.Join(' ', Enumerable.Repeat("word", 52));
        var fast = OnboardingPace.Measure(words, 5);
        var slow = OnboardingPace.Measure(words, 60);
        Assert.Equal(FirstTry.Win, WelcomeGuide.Receive(fast, 1));
        Assert.Equal(FirstTry.Coach, WelcomeGuide.Receive(slow, 1));
        Assert.Equal(FirstTry.Award, WelcomeGuide.Receive(slow, 2));
        Assert.Equal(FirstTry.Win, WelcomeGuide.Receive(fast, 2));
        Assert.Equal(FirstTry.Award, WelcomeGuide.Receive(slow, 1, sample: true));
    }

    [Fact]
    public void OnlyUsableStylesAreOffered()
    {
        // Without model-based cleanup the guide offers Tidy alone; the local model once ready, or a Custom Provider, offers all four.
        Assert.Equal([CleanupStyle.Tidy], WelcomeGuide.UsableStyles(CleanupChoice.LocalModel, false));
        Assert.Equal([CleanupStyle.Tidy, CleanupStyle.Natural, CleanupStyle.Polish, CleanupStyle.Professional], WelcomeGuide.UsableStyles(CleanupChoice.LocalModel, true));
        Assert.Equal(Enum.GetValues<CleanupStyle>(), WelcomeGuide.UsableStyles(CleanupChoice.CustomAPI, false));
        // Other languages: Tidy is the only offer, on every route.
        Assert.Equal([CleanupStyle.Tidy], WelcomeGuide.UsableStyles(CleanupChoice.LocalModel, true, english: false));
        Assert.Equal([CleanupStyle.Tidy], WelcomeGuide.UsableStyles(CleanupChoice.CustomAPI, false, english: false));
        // A Local model that runs no model levels offers Tidy only, even when ready.
        using var _ = LocalCleanupModels.Use(PlainModel.Profile);
        Assert.Equal([CleanupStyle.Tidy], WelcomeGuide.UsableStyles(CleanupChoice.LocalModel, true));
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
        store.Set(WelcomeGuide.StyleKey, 3L);
        Assert.Equal(CleanupStyle.Professional, again.Style); // a style saved in the four-style numbering keeps its meaning
        store.Set(WelcomeGuide.StyleKey, 0L);
        Assert.Equal(CleanupStyle.Tidy, again.Style); // and a saved Faithful (number 0) restores as Tidy
        store.Set(WelcomeGuide.StyleKey, 7L);
        Assert.Null(again.Style); // an unknown number is cleared
        again.Style = CleanupStyle.Tidy;
        Assert.Equal(0L, store.Get(WelcomeGuide.StyleKey));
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
        guide.AcceptTerms(DateTimeOffset.UtcNow);
        Assert.True(guide.Complete());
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
            Assert.Equal(5, t.Sample.Length); // raw, then Tidy, Natural, Polish, Professional
            // The stored Tidy sample is what Tidy's rules really write.
            Assert.Equal(t.Sample[1], ProcessingCoordinator.LocalRules(t.Sample[0], [], CleanupStyle.Tidy.Options()).Text);
            // Page three compares the styles, so no two of a sample may read the same.
            Assert.False(WelcomeGuide.PreviewsMatch(t.Sample[1..]));
            Assert.All(t.Apps, a => Assert.DoesNotContain("iMessage", a));
        }
        // Tidy keeps the commas and the spoken correction, which Natural resolves.
        Assert.Equal("Idea, what if the onboarding just asks two questions, no wait, one question first?", GuideText.For(GuideUse.Notes).Sample[1]);
        Assert.DoesNotContain("Mac", GuideText.SayMore);
        Assert.DoesNotContain("macOS", GuideText.MicDenied);
    }

    [Fact]
    public void TheSourcesNameTheTypingStudyAndCallTheDailyFigureAnEstimate()
    {
        Assert.Contains("Dhakal et al., CHI 2018", GuideText.SourcesBody);
        Assert.Contains("3,000 words a day is Murmur’s estimate", GuideText.SourcesBody);
        Assert.DoesNotContain("WhatPulse", GuideText.SourcesBody);
        Assert.Contains("estimate", GuideText.DayMore(52));
        Assert.Contains("3,000", GuideText.DayMore(52));
    }

    [Fact]
    public void FinalPageFiguresForAFastFirstDictation()
    {
        // The contract's example: 2.9x faster reads 38 minutes back (58 typed, 20 said).
        var pace = OnboardingPace.Measure(new string('x', 260), 52 / Insights.TypingWPM * 60 / 2.9);
        Assert.Equal(2.9, pace.Ratio, 6);
        Assert.Equal((58, 20, 38), (pace.DayTypedMinutes, pace.DaySaidMinutes, pace.MinutesBack));
    }

    [Fact]
    public void TermsAreAcceptedOnceWithTheirVersionAndDate()
    {
        var (guide, store) = Make();
        Assert.False(guide.TermsAccepted);
        guide.AcceptTerms(new DateTimeOffset(2026, 12, 3, 9, 0, 0, TimeSpan.Zero));
        Assert.True(new WelcomeGuide(store).TermsAccepted);
        Assert.Equal(WelcomeGuide.TermsVersion, Convert.ToInt32(store.Get(WelcomeGuide.TermsVersionKey)));
        Assert.StartsWith("2026-12-03T09:00:00", (string)store.Get(WelcomeGuide.TermsDateKey)!);
        guide.AcceptTerms(DateTimeOffset.UtcNow); // already accepted: the first date stays
        Assert.StartsWith("2026-12-03", (string)store.Get(WelcomeGuide.TermsDateKey)!);
        guide.Complete(); guide.Replay(); // finishing or replaying the guide does not forget it
        Assert.True(guide.TermsAccepted);
    }

    [Fact]
    public void TermsTextHasNoLawLineAndTheOwnersContact()
    {
        var all = string.Join(' ', GuideText.TermsBody.Select(t => t.Heading + t.Body));
        Assert.DoesNotContain("Law.", all);
        Assert.Contains("questions@clouddev.cc", all);
        Assert.Contains("commercial use by an organisation with US$10 million or more in annual revenue is not licensed.", all);
        Assert.Contains("murmurdictation.com/terms", all);
        Assert.DoesNotContain("Settings > About", all + GuideText.LfmNote);
        Assert.Equal("Free to use. Companies with $10M+ revenue need a Liquid AI licence for commercial use.", GuideText.LfmNote);
        Assert.Equal("By continuing, you accept the Terms and model licences.", GuideText.TermsAcceptBefore + GuideText.TermsLink + GuideText.TermsAcceptMiddle + GuideText.LicencesLink + GuideText.TermsAcceptAfter);
    }

    [Fact]
    public void OnlyTheChosenAppIsPersisted()
    {
        var (guide, store) = Make();
        guide.AcceptTerms(DateTimeOffset.UtcNow);
        guide.App = "Slack";
        Assert.Equal("Slack", new WelcomeGuide(store).App);
        Assert.Equal(1, store.Snapshot().Count(kv => kv.Key == WelcomeGuide.AppKey));
        guide.Complete();
        Assert.Null(guide.App);
    }

    static readonly string[] Seen = ["Slack", "Microsoft Teams classic", "Obsidian", "Notepad", "Discord", "Visual Studio Code", "Claude"];
    bool Has(AppCandidate c) => AppCandidates.Installed(c, Seen);

    [Fact]
    public void ChipsAreTheInstalledCandidatesOfThePicksWithAnotherAppLast()
    {
        Assert.Equal(["Slack", "Teams", "Discord", "Another app"], AppCandidates.Chips([GuideUse.Messages], Has, "Another app"));
        Assert.Equal(["Slack", "Obsidian", "Teams", "Notepad", "Discord", "Another app"], AppCandidates.Chips([GuideUse.Messages, GuideUse.Notes], Has, "Another app"));
        Assert.Equal(["Claude", "Slack", "Obsidian", "VS Code", "Teams"], AppCandidates.Chips([GuideUse.Prompts, GuideUse.Messages, GuideUse.Notes], Has, "Another app").Take(5));
        Assert.Equal(5, AppCandidates.Chips([GuideUse.Messages, GuideUse.Notes, GuideUse.Prompts], Has, "Another app").Count - 1);
    }

    [Fact]
    public void FewerThanTwoDetectedFillsFromTheFixedNamesAndNeverShowsGmailOtherwise()
    {
        var chips = AppCandidates.Chips([GuideUse.Email], _ => false, "Another app");
        Assert.Equal(["Outlook", "Gmail", "Mail", "Another app"], chips);
        Assert.Equal(["Outlook", "Mail", "Another app"], AppCandidates.Chips([GuideUse.Email], c => c.Name is "Outlook" or "Mail", "Another app"));
        Assert.DoesNotContain("Gmail", AppCandidates.Chips([GuideUse.Email], c => c.Name is "Outlook" or "Mail" or "Gmail", "Another app"));
    }

    [Fact]
    public void MatchingIsByWholeWord()
    {
        Assert.False(AppCandidates.Installed(AppCandidates.For(GuideUse.Prompts)[2], ["Cursors and pointers"]));
        Assert.True(AppCandidates.Installed(AppCandidates.For(GuideUse.Prompts)[2], ["Cursor"]));
        Assert.False(AppCandidates.Installed(AppCandidates.For(GuideUse.Email)[3], ["Gmail"]));
    }

    [Fact]
    public void TheGuideCannotFinishWithoutTheTermsAndResumesWhereItCan()
    {
        var (guide, store) = Make();
        guide.Page = GuidePage.Everywhere;
        Assert.False(guide.Complete());
        Assert.Equal(GuidePage.Everywhere, guide.Page);
        Assert.Equal(GuidePage.Writing, guide.ResumePage(heard: false)); // no terms: page one
        guide.AcceptTerms(DateTimeOffset.UtcNow);
        Assert.Equal(GuidePage.Voice, guide.ResumePage(heard: false)); // page four without a sentence heard: page three, on the samples
        Assert.Equal(GuidePage.Everywhere, guide.ResumePage(heard: true));
        guide.Page = GuidePage.Voice;
        Assert.Equal(GuidePage.Voice, guide.ResumePage(heard: false));
        guide.Style = CleanupStyle.Natural;
        Assert.Equal(CleanupStyle.Natural, new WelcomeGuide(store).Style); // the style is restored
    }

    [Fact]
    public void LicencesCarryEveryDownloadableModelAndTheEstimateComesFromTheConstant()
    {
        var all = string.Join('\n', GuideText.LicenceList);
        foreach (var name in new[] { "Parakeet", "CC BY 4.0", "Whisper", "pyannote", "WeSpeaker", "Silero", "Murmur Cleanup 1.2B", "LFM" }) Assert.Contains(name, all);
        var daily = OnboardingPace.DailyWords.ToString("N0", System.Globalization.CultureInfo.InvariantCulture);
        Assert.Contains(daily + " words a day, which is our estimate", GuideText.DayMore(52));
        Assert.Contains(daily + " words a day is Murmur", GuideText.SourcesBody);
        Assert.Contains("estimate", GuideText.SourcesBody);
    }

    [Fact]
    public void TheCleanupModelDownloadAndPreviewFollowTheUsersRoute()
    {
        // Windows has two cleanup routes (no Cloud or Apple route, and Local rules is gone: Tidy covers it): the managed local model runs on this
        // computer; a Custom Provider never triggers a model download.
        Assert.True(WelcomeGuide.DownloadsCleanupModel(CleanupChoice.LocalModel, english: true));
        Assert.False(WelcomeGuide.DownloadsCleanupModel(CleanupChoice.CustomAPI, english: true));
        Assert.False(WelcomeGuide.DownloadsCleanupModel(CleanupChoice.LocalModel, english: false));
        Assert.False(WelcomeGuide.PreviewsThroughOwnProvider(CleanupChoice.LocalModel));
        Assert.True(WelcomeGuide.PreviewsThroughOwnProvider(CleanupChoice.CustomAPI));
        // Only the styles the route offers: a Custom Provider offers all four at once; the local model only after it is ready (Tidy until then).
        Assert.Equal(4, WelcomeGuide.UsableStyles(CleanupChoice.CustomAPI, localModelReady: false).Count);
        Assert.Equal([CleanupStyle.Tidy], WelcomeGuide.UsableStyles(CleanupChoice.LocalModel, localModelReady: false));
    }

    [Fact]
    public void ASavedStyleThePageCannotShowIsDropped()
    {
        var one = WelcomeGuide.UsableStyles(CleanupChoice.LocalModel, localModelReady: false);
        Assert.Null(WelcomeGuide.Visible(CleanupStyle.Professional, one));
        Assert.Null(WelcomeGuide.Visible(CleanupStyle.Natural, one));
        Assert.Equal(CleanupStyle.Tidy, WelcomeGuide.Visible(CleanupStyle.Tidy, one));
        Assert.Null(WelcomeGuide.Visible(null, one));
    }

    [Fact]
    public void PageFourAndTheMetersStayShortAndNeutral()
    {
        Assert.True(GuideText.HoldAndTalk("Notion", "Right Ctrl").Length <= 60);
        Assert.Equal("Cleanup model stopped at 42%", GuideText.CleanupMeter(42, failed: true));
        Assert.Equal("Cleanup model, waiting", GuideText.CleanupMeter(0, failed: false, idle: true));
        Assert.DoesNotContain("%", GuideText.CleanupWait + GuideText.ModelWait);
        Assert.DoesNotContain("stopped", GuideText.CleanupIdle + GuideText.ModelIdle);
    }
}

public class GuidePreviewTests
{
    [Fact]
    public void ACustomProviderFailsOnlyForTheStylesThatNeedIt()
    {
        var none = new PreviewRun("hello there", HadCleaner: false, Held: false, FellBack: false);
        Assert.Equal("hello there", GuidePreview.Resolve(CleanupChoice.CustomAPI, CleanupStyle.Natural, none, "raw"));
        Assert.Null(GuidePreview.Resolve(CleanupChoice.CustomAPI, CleanupStyle.Polish, none, "raw"));
        Assert.Null(GuidePreview.Resolve(CleanupChoice.CustomAPI, CleanupStyle.Professional, new PreviewRun("x", true, Held: true, false), "raw"));
        Assert.Null(GuidePreview.Resolve(CleanupChoice.CustomAPI, CleanupStyle.Polish, new PreviewRun("x", true, false, FellBack: true), "raw"));
        Assert.Equal("Polished.", GuidePreview.Resolve(CleanupChoice.CustomAPI, CleanupStyle.Polish, new PreviewRun("Polished.", true, false, false), "raw"));
    }

    [Fact]
    public void LocalRoutesNeverFailAndShowTheTranscriptWhenNothingCameBack()
    {
        foreach (var route in new[] { CleanupChoice.LocalModel })
        {
            Assert.Equal("raw", GuidePreview.Resolve(route, CleanupStyle.Polish, new PreviewRun("", false, true, true), "raw"));
            Assert.Equal("Clean.", GuidePreview.Resolve(route, CleanupStyle.Natural, new PreviewRun("Clean.", true, false, false), "raw"));
        }
    }

    [Fact]
    public void TheDayFigureFollowsTheLatestTryAtTheUsersOwnSpeed()
    {
        var text = string.Join(' ', Enumerable.Repeat("word", 40));
        var slow = OnboardingPace.Measure(text, 60, null);
        var fast = OnboardingPace.Measure(text, 8, null);
        Assert.Null(GuidePreview.DayFigure(slow));          // a slow try: no daily claim
        Assert.NotNull(GuidePreview.DayFigure(fast));       // a faster second try: the figure appears
        Assert.Null(GuidePreview.DayFigure(null));          // a sample sentence: never a personal claim
        var own = OnboardingPace.Measure(text, 8, 120);     // own speed recomputed: the figure changes with it
        Assert.NotEqual(fast.MinutesBack, own.MinutesBack);
        Assert.Equal(120, own.WpmShown);
    }
}

// Who may be discarded when the guide closes. The Controller's real session paths (history, insertion, cancel) are exercised by
// harness/guide-close.ps1 against the running app; Murmur.App has no test project, so these pin the decision itself.
public class GuideDictationOwnerTests
{
    [Fact]
    public void ASessionTheGuideBeganFromIdleIsDiscardedOnClose()
    {
        var o = new GuideDictationOwner();
        o.Started(wasIdle: true, sessionBegan: true);
        Assert.True(o.ShouldDiscard(active: true));
    }

    [Fact]
    public void NothingIsDiscardedWhenNothingIsRunning()
    {
        var o = new GuideDictationOwner();
        o.Started(wasIdle: true, sessionBegan: true);
        Assert.False(o.ShouldDiscard(active: false));
    }

    [Fact]
    public void ADictationNobodyStartedThroughTheGuideIsNeverDiscarded()
    {
        Assert.False(new GuideDictationOwner().ShouldDiscard(active: true)); // shortcut or Home start, page-4 dictation
    }

    [Fact]
    public void AStartRefusedWhileBusyDoesNotClaimTheRunningDictation()
    {
        var o = new GuideDictationOwner();
        o.Started(wasIdle: false, sessionBegan: false); // somebody else's session was running; the start did nothing
        Assert.False(o.ShouldDiscard(active: true));
        o.Started(wasIdle: false, sessionBegan: true);
        Assert.False(o.ShouldDiscard(active: true));
    }

    [Fact]
    public void AStartThatDidNotBeginASessionClaimsNothing()
    {
        var o = new GuideDictationOwner();
        o.Started(wasIdle: true, sessionBegan: false);
        Assert.False(o.ShouldDiscard(active: true));
    }

    [Fact]
    public void AShortcutDictationWhilePageTwoIsOpenIsInsertedNotDiverted()
    {
        Assert.False(GuideDictationOwner.DivertsResult(guideOwned: false, setupCapture: true));
        Assert.False(GuideDictationOwner.TellsGuideNoResult(guideOwned: false, setupCapture: true, setupShowing: false)); // its failure is the normal bubble only
    }

    [Fact]
    public void TheGuidesOwnDictationOnPageTwoIsDivertedAndPageFourIsAlwaysTold()
    {
        Assert.True(GuideDictationOwner.DivertsResult(true, setupCapture: true));
        Assert.False(GuideDictationOwner.DivertsResult(true, setupCapture: false)); // the guide moved on
        Assert.True(GuideDictationOwner.TellsGuideNoResult(true, true, false));
        Assert.True(GuideDictationOwner.TellsGuideNoResult(false, false, setupShowing: true));
    }

    [Fact]
    public void OwnershipEndsWithTheSessionSoALaterHomeOrShortcutDictationIsSafe()
    {
        var o = new GuideDictationOwner();
        o.Started(wasIdle: true, sessionBegan: true);
        o.Ended(); // delivered, cancelled or failed
        Assert.False(o.ShouldDiscard(active: true)); // the next, user-started session
    }
}

public class GuideLaunchTargetTests
{
    static readonly AppCandidate Slack = new("Slack", ["slack"]);
    static readonly AppCandidate Notepad = new("Notepad", ["notepad"]);

    [Fact]
    public void AnUninstallerOrHelpShortcutIsNeverTheLaunchTarget()
    {
        foreach (var name in new[] { "Uninstall Slack", "Slack Setup", "Install Slack", "Slack Help", "Slack Readme", "Slack License", "Slack Licence" })
            Assert.Null(AppCandidates.LaunchPath(Slack, "Slack", [(name, "C:/x.lnk")]));
    }

    [Fact]
    public void NotepadPlusPlusIsNotNotepad()
    {
        Assert.Null(AppCandidates.LaunchPath(Notepad, "Notepad", [("Notepad++", "C:/pp.lnk")]));
        Assert.Equal("C:/n.lnk", AppCandidates.LaunchPath(Notepad, "Notepad", [("Notepad++", "C:/pp.lnk"), ("Notepad", "C:/n.lnk")]));
        Assert.Equal("C:/t.lnk", AppCandidates.LaunchPath(new AppCandidate("Teams", ["teams"]), "Teams", [("Microsoft Teams", "C:/t.lnk")]));
    }

    [Fact]
    public void TheAppShortcutIsChosenEvenWhenAnUninstallerIsListedFirst()
    {
        Assert.Equal("C:/real.lnk", AppCandidates.LaunchPath(Slack, "Slack", [("Uninstall Slack", "C:/u.lnk"), ("Slack", "C:/real.lnk")]));
    }

    [Fact]
    public void ANamedChipWithoutACandidateNeedsAnExactNameAndTheSameExclusions()
    {
        Assert.Equal("C:/a.lnk", AppCandidates.LaunchPath(null, "Zed", [("Zed", "C:/a.lnk")]));
        Assert.Null(AppCandidates.LaunchPath(null, "Zed Help", [("Zed Help", "C:/h.lnk")]));
        Assert.Equal("C:/n.lnk", AppCandidates.LaunchPath(Notepad, "Notepad", [("Notepad", "C:/n.lnk")]));
    }
}

public class GuideDownloadSizeTests
{
    const long Speech = 663_000_000, Cleanup = 1_246_257_120; // stand-ins for the manifest sizes the app passes in

    [Fact]
    public void TheTotalIsOnlyWhatDownloadsOnTheRoute()
    {
        // the managed local model: both models
        Assert.Equal(Speech + Cleanup, GuideDownloads.Pending(CleanupChoice.LocalModel, true, true, false, Speech, false, Cleanup));
        Assert.Equal(Speech + Cleanup, GuideDownloads.Pending(CleanupChoice.LocalModel, true, true, false, Speech, false, Cleanup));
        // a Custom Provider: no cleanup bytes
        Assert.Equal(Speech, GuideDownloads.Pending(CleanupChoice.CustomAPI, true, true, false, Speech, false, Cleanup));
        // non-English dictation: no cleanup model
        Assert.Equal(Speech, GuideDownloads.Pending(CleanupChoice.LocalModel, false, true, false, Speech, false, Cleanup));
        // cloud-only transcription: no speech bytes
        Assert.Equal(Cleanup, GuideDownloads.Pending(CleanupChoice.LocalModel, true, false, false, Speech, false, Cleanup));
        Assert.Equal(0, GuideDownloads.Pending(CleanupChoice.CustomAPI, true, false, false, Speech, false, Cleanup));
    }

    [Fact]
    public void ModelsAlreadyHereAreLeftOutAndTheLineUsesTheFormatter()
    {
        Assert.Equal(Cleanup, GuideDownloads.Pending(CleanupChoice.LocalModel, true, true, speechPresent: true, Speech, false, Cleanup));
        Assert.Equal(Speech, GuideDownloads.Pending(CleanupChoice.LocalModel, true, true, false, Speech, cleanupPresent: true, Cleanup));
        Assert.Equal(0, GuideDownloads.Pending(CleanupChoice.LocalModel, true, true, true, Speech, true, Cleanup));
        Assert.Equal(ModelFacts.FormatBytes(Speech + Cleanup) + " to download", GuideText.SizeLine(Speech + Cleanup));
    }
}
