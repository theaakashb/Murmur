// Port of app/SettingsView.swift and app/Controller+Settings.swift.
namespace Murmur.Core;

/// <summary>How much cleanup does: Tidy runs only rules on this PC, Natural runs rules (or the Local model's one cleanup), Polish and Professional
/// need an AI model. Users choose only a style; every style runs all five edits (<see cref="CleanupStyles.Options"/>). The order is the Mac's
/// <c>CleanupStyle.allCases</c> and the welcome guide's stored numbering (0 was Faithful, now Tidy).</summary>
public enum CleanupStyle { Tidy, Natural, Polish, Professional }

public static class CleanupStyles
{
    public static bool NeedsModel(this CleanupStyle style) => style is CleanupStyle.Polish or CleanupStyle.Professional;

    public static string Label(this CleanupStyle style) => style.ToString();

    /// <summary>The style's help line in Settings, the mode editor and the guide; every one ends with the same example sentence.</summary>
    public static string Help(this CleanupStyle style) => style switch
    {
        CleanupStyle.Tidy => "Removes fillers, applies clear spoken corrections and formats lists, punctuation and spoken numbers, with rules on this PC and never a model: “Let’s meet Thursday at the cafe.”",
        CleanupStyle.Natural => "Removes fillers and applies clear spoken corrections, otherwise keeping your wording: “Let’s meet Thursday at the cafe.”",
        CleanupStyle.Polish => "Also resolves backtracks and false starts, and fixes small grammar slips, keeping your voice: “Let’s meet Thursday at the cafe.”",
        _ => "Rewrites into clear, professional writing of what you meant: “Let’s meet on Thursday at the café.”",
    };

    /// <summary>The options this style runs: every edit on, plus its level.</summary>
    public static CleanupOptions Options(this CleanupStyle style) =>
        new(punctuation: true, polish: style.NeedsModel(), professional: style == CleanupStyle.Professional, spoken: true, tidy: style == CleanupStyle.Tidy);

    /// <summary>Swift <c>CleanupStyle(_ o: CleanupOptions)</c>: options that never use the route are Tidy.</summary>
    public static CleanupStyle From(CleanupOptions o) =>
        !o.UsesRoute ? CleanupStyle.Tidy : o.Professional ? CleanupStyle.Professional : o.Polish ? CleanupStyle.Polish : CleanupStyle.Natural;

    /// <summary>A label saved by an older build: Faithful is now Tidy. Unknown or missing labels are null.</summary>
    public static CleanupStyle? FromLabel(string? label) =>
        label == "Faithful" ? CleanupStyle.Tidy : Enum.GetValues<CleanupStyle>().Cast<CleanupStyle?>().FirstOrDefault(s => s!.Value.Label() == label);

    public static CleanupOptions EffectiveOptions(this CleanupChoice route, CleanupOptions saved) =>
        route.RunsModelLevels() ? saved : saved with { Polish = false, Professional = false, TrustModel = false };

    public static DictationStyle EffectiveStyle(this CleanupChoice route, DictationStyle style) =>
        route.RunsModelLevels() ? style : style with
        {
            Options = route.EffectiveOptions(style.Options),
            Context = null,
            Instructions = "",
            Transform = null,
            UsesEngine = false,
        };

    /// <summary>The style Settings shows. Every style runs all five edits; a model level the route cannot run (a Local model without
    /// <see cref="LocalCleanupModel.RunsModelLevels"/>) shows as Natural, and the stored level waits for a route that runs it.</summary>
    public static CleanupStyle Current(CleanupChoice route, CleanupOptions saved) => From(route.EffectiveOptions(saved));

    /// <summary>The one place a chosen style maps to the cleanup flags and route. Tidy keeps the stored route for the other styles; Polish and
    /// Professional need a route that runs model levels, so from a Local model that does not run them they move to the Custom Provider.</summary>
    public static (CleanupChoice Route, CleanupOptions Options) Select(CleanupStyle style, CleanupChoice route)
    {
        if (style.NeedsModel() && !route.RunsModelLevels()) route = CleanupChoice.CustomAPI;
        return (route, style.Options());
    }

    /// <summary>Writes a style's flags to the settings, the way Settings, the guide and the mode editor all do.</summary>
    public static void Save(this CleanupOptions options, ISettingsStore settings)
    {
        settings.Set(Prefs.CleanupFillers, options.Fillers);
        settings.Set(Prefs.CleanupCorrections, options.Corrections);
        settings.Set(Prefs.CleanupLists, options.Lists);
        settings.Set(Prefs.CleanupPunctuation, options.Punctuation);
        settings.Set(Prefs.CleanupSpoken, options.Spoken);
        settings.Set(Prefs.CleanupPolish, options.Polish);
        settings.Set(Prefs.CleanupProfessional, options.Professional);
        settings.Set(Prefs.CleanupTidy, options.Tidy);
    }
}

/// <summary>Extra words Settings search matches for a row (app/SettingsPanes.swift <c>SettingsSearch.all</c>): the old switch titles fold into
/// the "Cleanup style" entry, so "filler" or "tidy" finds the style and no switch is offered.</summary>
public static class SettingsSearchKeywords
{
    static readonly Dictionary<string, string> Extra = new()
    {
        ["Cleanup style"] = "tidy faithful natural strict polish professional tone rewrite rules filler um uh spoken corrections backtrack lists numbered punctuation capitals commands numbers digits",
        ["Keep meeting audio"] = "save recording sound retention privacy storage",
    };

    public static bool Matches(string title, string query) =>
        query.Length > 0 && Extra.TryGetValue(title, out var words) && words.Contains(query, StringComparison.OrdinalIgnoreCase);
}
