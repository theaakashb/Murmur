// Port of app/SettingsView.swift and app/Controller+Settings.swift.
namespace Murmur.Core;

public enum CleanupStyle { Natural, Polish, Professional }

public static class CleanupStyles
{
    public static bool NeedsModel(this CleanupStyle style) => style is CleanupStyle.Polish or CleanupStyle.Professional;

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

    public static CleanupStyle Current(CleanupChoice route, CleanupOptions saved)
    {
        var options = route.EffectiveOptions(saved);
        return !options.AnyEnabled ? CleanupStyle.Natural
            : options.Professional ? CleanupStyle.Professional
            : options.Polish ? CleanupStyle.Polish : CleanupStyle.Natural;
    }

    /// <summary>The switches the welcome guide starts a style from, shared by its preview and by Use style so they cannot disagree: cleanup runs only for English dictation, so other speech models start all off; in English, all-off switches start from the defaults.</summary>
    public static CleanupOptions GuideBase(bool english, CleanupOptions saved) =>
        !english ? CleanupOptions.AllOff : saved.AnyEnabled ? saved : CleanupOptions.Standard;

    public static (CleanupChoice Route, CleanupOptions Options) Select(CleanupStyle style, CleanupChoice route, CleanupOptions saved)
    {
        // Natural keeps the switches as they are (all off keeps the words as dictated); Polish and Professional over all-off switches start from the defaults.
        if (style.NeedsModel() && !saved.AnyEnabled) saved = CleanupOptions.Standard;
        // Polish and Professional need a model route: from Local rules they move to the Local model when it runs them, else to the Custom Provider.
        if (style.NeedsModel() && !route.RunsModelLevels()) route = LocalCleanupModels.Current.RunsModelLevels ? CleanupChoice.LocalModel : CleanupChoice.CustomAPI;
        return (route, saved with { Polish = style.NeedsModel(), Professional = style == CleanupStyle.Professional });
    }
}
