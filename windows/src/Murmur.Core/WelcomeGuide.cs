// The four-page first-run guide (private-handoff onboarding contract; the Mac's counterpart is app/WelcomeGuide.swift).
namespace Murmur.Core;

public enum GuidePage { Writing, FirstWords, Voice, Everywhere }

/// <summary>What the user would rather say than type. The picks only choose the examples.</summary>
public enum GuideUse { Messages, Email, Notes, Prompts }

/// <summary>How the first dictation is received.</summary>
public enum FirstTry { Win, Coach, Award, TooShort }

public sealed class WelcomeGuide(ISettingsStore settings)
{
    public const int Version = 1;
    public const string CompletedKey = "welcomeGuideCompletedVersion";
    public const int TermsVersion = 1;
    public const string TermsVersionKey = "termsAcceptedVersion", TermsDateKey = "termsAcceptedAt", AppKey = "welcomeGuideApp";
    public const string PageKey = "welcomeGuidePage", UsesKey = "welcomeGuideUses", FirstKey = "welcomeGuideFirst", StyleKey = "welcomeGuideStyle", WpmKey = "welcomeGuideWpm", DetailsKey = "welcomeGuideDetails";
    // The previous guide's keys: removed when the new one finishes or is replayed.
    public const string OldStepKey = "welcomeGuideStep", OldReviewedKey = "welcomeGuideReviewedChoices";

    /// <summary>The page to reopen on. A missing, unreadable or out-of-range value is page one; the old guide's saved step lives under another key and is ignored.</summary>
    public GuidePage Page
    {
        get => settings.Get(PageKey) is { } raw && new Setting<int>(PageKey, 0).Read(raw) is var n && Enum.IsDefined((GuidePage)n) ? (GuidePage)n : GuidePage.Writing;
        set => settings.Set(PageKey, (long)value);
    }

    /// <summary>The picks in the order they were made; unknown names are dropped.</summary>
    public IReadOnlyList<GuideUse> Uses
    {
        get => settings.Get(UsesKey) is string raw ? raw.Split(',', StringSplitOptions.RemoveEmptyEntries).Select(x => Enum.TryParse<GuideUse>(x, out var u) && Enum.IsDefined(u) ? (GuideUse?)u : null).OfType<GuideUse>().Distinct().ToList() : [];
        set => settings.Set(UsesKey, string.Join(',', value));
    }

    /// <summary>The use whose example is shown: the chosen first one while it is still picked, else the first pick, else Messages.</summary>
    public GuideUse First
    {
        get => settings.Get(FirstKey) is string raw && Enum.TryParse<GuideUse>(raw, out var u) && Uses.Contains(u) ? u : Uses.Count > 0 ? Uses[0] : GuideUse.Messages;
        set => settings.Set(FirstKey, value.ToString());
    }

    public CleanupStyle? Style
    {
        // Stored in the four-style numbering, where 0 was Faithful, now Tidy, and Natural is 1 (the Mac's saved Faithful label restores as Tidy).
        get => settings.Get(StyleKey) is { } raw && new Setting<int>(StyleKey, -1).Read(raw) is var n && Enum.IsDefined((CleanupStyle)n) ? (CleanupStyle)n : null;
        set { if (value is { } v) settings.Set(StyleKey, (long)v); else settings.Remove(StyleKey); }
    }

    /// <summary>The user's own typing speed, or null for the average.</summary>
    public double? OwnWpm
    {
        get => settings.Get(WpmKey) is { } raw ? OnboardingPace.OwnWpm(new Setting<double>(WpmKey, 0).Read(raw)) : null;
        set { if (OnboardingPace.OwnWpm(value) is { } v) settings.Set(WpmKey, v); else settings.Remove(WpmKey); }
    }

    /// <summary>The app the user chose on page four: the only thing the app detection leaves behind.</summary>
    public string? App
    {
        get => settings.Get(AppKey) is string a && a.Length is > 0 and <= 60 ? a : null;
        set { if (value is { Length: > 0 and <= 60 }) settings.Set(AppKey, value); else settings.Remove(AppKey); }
    }

    /// <summary>Terms accepted by continuing on page one (or before a download outside the guide). Stored with the terms version and the date, so a replay never asks differently.</summary>
    public bool TermsAccepted => settings.Get(TermsVersionKey) is { } raw && new Setting<int>(TermsVersionKey, 0).Read(raw) >= TermsVersion;

    public void AcceptTerms(DateTimeOffset now)
    {
        if (TermsAccepted) return;
        settings.Set(TermsVersionKey, (long)TermsVersion);
        settings.Set(TermsDateKey, now.ToString("o", System.Globalization.CultureInfo.InvariantCulture));
    }

    /// <summary>"Show details" carries across pages.</summary>
    public bool Details
    {
        get => settings.Get(DetailsKey) is true;
        set => settings.Set(DetailsKey, value);
    }

    /// <summary>Changing the picks starts the first words over, so the saved style no longer matches what is on screen.</summary>
    public void Pick(IEnumerable<GuideUse> uses) { Uses = uses.ToList(); Style = null; }

    /// <summary>A slow first try is coached into a second one; the second always gets its award, with the comparison only when it was faster.</summary>
    public static FirstTry Receive(Pace pace, int tries, bool sample = false) =>
        !pace.EnoughWords ? FirstTry.TooShort : pace.Win ? FirstTry.Win : !sample && tries < 2 ? FirstTry.Coach : FirstTry.Award;

    /// <summary>A try too short to judge is not counted, so it does not use up the one coached retry.</summary>
    public static int CountTry(Pace pace, int tries) => pace.EnoughWords ? tries + 1 : tries;

    /// <summary>A preview as it reads for comparison: trimmed, lowercased, final punctuation dropped.</summary>
    public static string ReadAlike(string text)
    {
        var read = SwiftText.Characters(SwiftText.Lowercased(SwiftText.TrimWhitespaceAndNewlines(text)));
        while (read.Count > 0 && (IsPunctuation(read[^1]) || SwiftText.IsWhitespace(read[^1]))) read.RemoveAt(read.Count - 1);
        return string.Concat(read);
    }

    // Swift Character.isPunctuation: the first scalar's general category is punctuation.
    static bool IsPunctuation(string c) => System.Text.Rune.TryGetRuneAt(c, 0, out var r) && System.Text.Rune.GetUnicodeCategory(r) is
        System.Globalization.UnicodeCategory.ConnectorPunctuation or System.Globalization.UnicodeCategory.DashPunctuation or System.Globalization.UnicodeCategory.OpenPunctuation
        or System.Globalization.UnicodeCategory.ClosePunctuation or System.Globalization.UnicodeCategory.InitialQuotePunctuation or System.Globalization.UnicodeCategory.FinalQuotePunctuation
        or System.Globalization.UnicodeCategory.OtherPunctuation;

    /// <summary>Whether the styles' previews read the same on an already-clean sentence (any two of the offered previews matching counts), so
    /// page three shows the sample sentence instead, where the styles' difference is visible. A single preview is never a match.</summary>
    public static bool PreviewsMatch(IReadOnlyList<string> previews)
    {
        var read = previews.Select(ReadAlike).ToList();
        for (int i = 0; i < read.Count; i++) for (int j = i + 1; j < read.Count; j++) if (read[i] == read[j]) return true;
        return false;
    }

    /// <summary>What one preview pass on page three produced: the user's sentence in each offered style, and the sample sentence's when
    /// theirs reads the same in more than one style.</summary>
    public sealed record PreviewOutcome<TStyle>(IReadOnlyDictionary<TStyle, string> Previews, IReadOnlyDictionary<TStyle, string> SamplePreviews, bool Same, bool Failed) where TStyle : notnull;

    /// <summary>One preview pass: the user's sentence in each offered style, then (when their previews read alike) the sample sentence in
    /// each style, with <paramref name="stored"/> standing in where <paramref name="preview"/> returns null or where the sample's own previews
    /// read alike too (a route that cannot style returns the raw text for every style). Returns null when <paramref name="isCurrent"/> turns
    /// false between awaits or <paramref name="ct"/> is cancelled, so a stale pass cannot land after a new dictation or picks change.</summary>
    public static async Task<PreviewOutcome<TStyle>?> PreviewPass<TStyle>(string raw, IReadOnlyList<TStyle> styles, string sample, IReadOnlyDictionary<TStyle, string> stored,
        Func<string, TStyle, Task<string?>> preview, Func<bool> isCurrent, CancellationToken ct = default) where TStyle : notnull
    {
        bool Live() => isCurrent() && !ct.IsCancellationRequested;
        var previews = new Dictionary<TStyle, string>();
        var samples = new Dictionary<TStyle, string>();
        var failed = false;
        foreach (var style in styles)
        {
            if (!Live()) return null;
            if (await preview(raw, style) is { } text) previews[style] = text; else failed = true;
            if (!Live()) return null;
        }
        if (failed || !PreviewsMatch(styles.Where(previews.ContainsKey).Select(x => previews[x]).ToList())) return new(previews, samples, false, failed);
        foreach (var style in styles)
        {
            if (!Live()) return null;
            samples[style] = await preview(sample, style) ?? stored.GetValueOrDefault(style) ?? sample;
            if (!Live()) return null;
        }
        if (PreviewsMatch(styles.Select(x => samples[x]).ToList()))
            foreach (var style in styles) samples[style] = stored.GetValueOrDefault(style) ?? sample;
        return new(previews, samples, true, false);
    }

    /// <summary>Whether the footer's main button is enabled on a page.</summary>
    public static bool CanContinue(GuidePage page, bool usesChosen, bool heard, bool tooShort, bool styleChosen, bool realDone) => page switch
    {
        GuidePage.Writing => usesChosen,
        GuidePage.FirstWords => heard && !tooShort,
        GuidePage.Voice => styleChosen,
        _ => realDone,
    };

    /// <summary>The guide fetches the local cleanup model only when the user's cleanup route runs on it (the managed local model); never on a Custom Provider.</summary>
    public static bool DownloadsCleanupModel(CleanupChoice route, bool english) => english && route == CleanupChoice.LocalModel;

    /// <summary>Page three previews through the user's own provider only on a Custom Provider route (already set up and chosen); the local routes preview on this computer.</summary>
    public static bool PreviewsThroughOwnProvider(CleanupChoice route) => route == CleanupChoice.CustomAPI;

    /// <summary>A saved style is only kept while the page can still show it.</summary>
    public static CleanupStyle? Visible(CleanupStyle? saved, IReadOnlyList<CleanupStyle> styles) => saved is { } s && styles.Contains(s) ? s : null;

    /// <summary>The styles page 3 can show now, on the user's own cleanup route. Without model-based cleanup (no local model ready, no Custom
    /// Provider, or dictation other than English) it offers Tidy alone; the local model once ready, or a Custom Provider, offers all four.</summary>
    public static IReadOnlyList<CleanupStyle> UsableStyles(CleanupChoice route, bool localModelReady, bool english = true) =>
        english && (route == CleanupChoice.CustomAPI || (localModelReady && LocalCleanupModels.Current.RunsModelLevels)) ? Enum.GetValues<CleanupStyle>() : [CleanupStyle.Tidy];

    public int CompletedVersion(bool alreadySetUp) => settings.Get(CompletedKey) is { } raw
        ? new Setting<int>(CompletedKey, 0).Read(raw) : alreadySetUp && settings.Get(OldStepKey) is null && settings.Get(PageKey) is null ? 1 : 0;

    public bool OpensAtLaunch(bool alreadySetUp)
    {
        var done = CompletedVersion(alreadySetUp);
        if (done > 0 && settings.Get(CompletedKey) is null) settings.Set(CompletedKey, done);
        return done < Version;
    }

    /// <summary>The page to reopen on: no terms: page one; page four without a dictation heard this run: page three, which then shows the sample sentences (nothing said is saved).</summary>
    public GuidePage ResumePage(bool heard) => !TermsAccepted ? GuidePage.Writing : Page > GuidePage.Voice && !heard ? GuidePage.Voice : Page;

    /// <summary>Finishes the guide; refused (false) while the terms are not accepted.</summary>
    public bool Complete()
    {
        if (!TermsAccepted) return false;
        settings.Set(CompletedKey, Version);
        Clear();
        return true;
    }

    public void Replay()
    {
        Clear();
        Page = GuidePage.Writing;
    }

    void Clear() { foreach (var key in new[] { PageKey, UsesKey, FirstKey, StyleKey, WpmKey, AppKey, OldStepKey, OldReviewedKey }) settings.Remove(key); }
}
