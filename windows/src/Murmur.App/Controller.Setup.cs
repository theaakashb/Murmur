using Murmur.Core;

namespace Murmur.App;

/// <summary>What the first-run guide is told about a finished dictation: the transcript, the text that was (or would have been) typed, and the real recording length.</summary>
internal sealed record SetupDictation(string Raw, string Final, double Seconds);

/// <summary>The first-run guide's hooks into dictation (app/Controller+...: setupShowing on the Mac).</summary>
internal sealed partial class Controller
{
    /// <summary>While the guide's last page is in front, a dictation may be pasted into Murmur's own window; otherwise Murmur never pastes into itself and shows the copy card instead.</summary>
    public bool SetupShowing { get; set; }

    /// <summary>The guide's first-words page: a dictation is handed to the guide and not inserted anywhere.</summary>
    public bool SetupCapture { get; set; }

    /// <summary>A dictation finished while the guide was open (after it was inserted, unless <see cref="SetupCapture"/>), on the UI thread.</summary>
    public event Action<SetupDictation>? SetupDictated;

    /// <summary>The guide's third page: the user's own sentence through one cleanup style, with the same processor and route rules a dictation uses. Nothing is saved or inserted.</summary>
    public async Task<string?> PreviewStyleAsync(string raw, CleanupStyle style, CancellationToken ct)
    {
        // The processor takes its options from one shared coordinator, so two previews at once would answer with each other's style.
        await previewGate.WaitAsync(ct);
        try { return await PreviewCore(raw, style, ct); } finally { previewGate.Release(); }
    }

    static readonly SemaphoreSlim previewGate = new(1);

    async Task<string?> PreviewCore(string raw, CleanupStyle style, CancellationToken ct)
    {
        var (route, options) = CleanupStyles.Select(style, RouteSettings.Load(s.Settings).Cleanup, ProcessingSettings.Load(s.Settings).Options);
        var routes = RouteSettings.Load(s.Settings) with { Cleanup = route };
        var effective = route.EffectiveOptions(options with { TrustModel = false });
        var plan = RoutePlan.Make(routes, effective.AnyEnabled, s.Key);
        var result = await s.Processor.ProcessAsync(new DictationRequest(raw, effective, route, plan.Cleaner, null, null, null, ManualDictionaryOnly: !(DictationLanguages.Create(s.Settings.Get(Prefs.DictationLanguages)) ?? DictationLanguages.English).Equals(DictationLanguages.English)), ct);
        return GuidePreview.Resolve(route, style, new PreviewRun(result.FinalText, plan.Cleaner is not null, result.Held, result.Fallback is not null), raw);
    }

    /// <summary>The guide's "Use style" button: the same settings Settings > Cleanup writes.</summary>
    public void ApplyCleanupStyle(CleanupStyle style)
    {
        var routes = RouteSettings.Load(s.Settings);
        // As the Mac's applyGuideStyle: cleanup runs only for English dictation, so with any other speech model Natural keeps every switch off; in English it starts them from the defaults.
        var english = (DictationLanguages.Create(s.Settings.Get(Prefs.DictationLanguages)) ?? DictationLanguages.English).LocalModel == LocalSpeechModel.ParakeetEnglish;
        var saved = ProcessingSettings.Load(s.Settings).Options;
        var (route, options) = CleanupStyles.Select(style, routes.Cleanup, !english ? CleanupOptions.AllOff : saved.AnyEnabled ? saved : CleanupOptions.Standard);
        s.Settings.Set(Prefs.CleanupFillers, options.Fillers);
        s.Settings.Set(Prefs.CleanupCorrections, options.Corrections);
        s.Settings.Set(Prefs.CleanupLists, options.Lists);
        s.Settings.Set(Prefs.CleanupPunctuation, options.Punctuation);
        s.Settings.Set(Prefs.CleanupSpoken, options.Spoken);
        s.Settings.Set(Prefs.CleanupPolish, options.Polish);
        s.Settings.Set(Prefs.CleanupProfessional, options.Professional);
        if (route != routes.Cleanup) (routes with { Cleanup = route }).Save(s.Settings);
    }
}
