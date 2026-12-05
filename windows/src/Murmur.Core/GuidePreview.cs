// What the guide's third page and fourth page conclude from a preview or a try. Pure, so it is tested here; the window only draws it.
namespace Murmur.Core;

/// <summary>The pieces of one style preview that decide whether it worked.</summary>
public readonly record struct PreviewRun(string Final, bool HadCleaner, bool Held, bool FellBack);

public static class GuidePreview
{
    /// <summary>The text to show for one style, or null when the preview failed (Retry). Only a style that needs the user's Custom Provider can fail:
    /// Faithful and Natural need no cleaner, so on that route they preview as the processed text, never as a failure. On local routes a held or fallen-back run shows the transcript as before.</summary>
    public static string? Resolve(CleanupChoice selectedRoute, CleanupStyle style, PreviewRun run, string transcript)
    {
        if (selectedRoute == CleanupChoice.CustomAPI && style.NeedsModel() && (!run.HadCleaner || run.Held || run.FellBack)) return null;
        return string.IsNullOrEmpty(run.Final) ? transcript : run.Final;
    }

    /// <summary>The fourth page's day figure follows the latest try, at the user's own speed: only a win has one (a sample or a slow try says "That was you.").</summary>
    public static Pace? DayFigure(Pace? latest) => latest is { Win: true } p ? p : null;
}
