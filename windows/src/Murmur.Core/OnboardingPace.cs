// The first-run guide's sums (private-handoff onboarding contract; the Mac's counterpart is app/WelcomeGuide.swift). They must equal Insights.
namespace Murmur.Core;

/// <summary>One dictation measured against typing: <see cref="Said"/> is the real recording length, <see cref="Typed"/> what typing the same words takes.</summary>
public readonly record struct Pace(double Words, double Said, double Typed, double Wpm, double DailyWords, int Spoken)
{
    public double Ratio => Said > 0 && Words > 0 ? Typed / Said : 0;
    /// <summary>Too short a dictation never gets a speed comparison.</summary>
    public bool Win => Ratio >= OnboardingPace.WinRatio && Spoken >= OnboardingPace.MinWords;
    public bool EnoughWords => Spoken >= OnboardingPace.MinWords;
    /// <summary>The width of the Said bar against the Typed bar, 0 to 1 and more only when dictation was slower.</summary>
    public double SaidShare => Typed > 0 ? Said / Typed : 0;
    public int SaidSeconds => (int)Math.Round(Said, MidpointRounding.AwayFromZero);
    public int TypedSeconds => (int)Math.Round(Typed, MidpointRounding.AwayFromZero);
    public int WpmShown => (int)Math.Round(Wpm, MidpointRounding.AwayFromZero);
    /// <summary>A day of writing, said at this dictation's pace, in minutes.</summary>
    public int DaySaidMinutes => Words > 0 && Said > 0 ? (int)Math.Round(DailyWords / (Words / Said * 60), MidpointRounding.AwayFromZero) : 0;
    public int DayTypedMinutes => (int)Math.Round(DailyWords / Wpm, MidpointRounding.AwayFromZero);
    public int MinutesBack => DayTypedMinutes - DaySaidMinutes;
    public double DaySaidShare => DayTypedMinutes > 0 ? (double)DaySaidMinutes / DayTypedMinutes : 0;
}

public static class OnboardingPace
{
    /// <summary>Dictation counts as faster only from this ratio.</summary>
    public const double WinRatio = 1.2;
    /// <summary>Fewer spoken words than this is too short to compare speeds.</summary>
    public const int MinWords = 5;
    /// <summary>Real words in the dictated text, not Insights' five-character words.</summary>
    public static int SpokenWords(string text) => Insights.SplitWords(text).Count(w => w.Any(char.IsLetter) || w.Any(char.IsDigit));
    /// <summary>Murmur's own estimate of a day of writing (owner, 2026-12-03). Not measured and never attributed to a study: the Sources text says so.</summary>
    public const double DailyWords = 3000;
    public const double MinOwnWpm = 10, MaxOwnWpm = 200;

    /// <summary>The user's own typing speed when it is a usable number; anything else is ignored.</summary>
    public static double? OwnWpm(double? value) => value is { } v && double.IsFinite(v) && v >= MinOwnWpm && v <= MaxOwnWpm ? v : null;

    /// <summary>Five-character words and typing at <see cref="Insights.TypingWPM"/> unless the user gave their own speed: the same sums as Insights.</summary>
    public static Pace Measure(string text, double saidSeconds, double? ownWpm = null)
    {
        var words = Insights.StandardWords(text);
        var wpm = OwnWpm(ownWpm) ?? Insights.TypingWPM;
        return new Pace(words, saidSeconds, words / wpm * 60, wpm, DailyWords, SpokenWords(text));
    }

    /// <summary>"1.8×": one decimal, a trailing ".0" dropped.</summary>
    public static string Times(double ratio) => (Math.Round(ratio * 10, MidpointRounding.AwayFromZero) / 10).ToString("0.0", System.Globalization.CultureInfo.InvariantCulture).Replace(".0", "") + "×";
}
