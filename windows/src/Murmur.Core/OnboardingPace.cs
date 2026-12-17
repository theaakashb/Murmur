// The first-run guide's sums (private-handoff onboarding contract; the Mac's counterpart is app/WelcomeGuide.swift). They must equal Insights.
using System.Text;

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
    /// <summary>Real words in the dictated text, not Insights' five-character words. Scripts written without spaces between words
    /// (Han, Hiragana, Katakana, Thai, Lao, Khmer, Myanmar, Tibetan) count one word per character; other runs count one
    /// word per whitespace-separated token that holds a letter or number. The ranges are listed identically in
    /// app/WelcomeGuide.swift.</summary>
    public static int SpokenWords(string text)
    {
        var count = 0;
        foreach (var token in Insights.SplitWords(text))
        {
            var otherHasWord = false;
            foreach (var rune in token.EnumerateRunes())
            {
                // shortcut: counts letters, not words, for Thai, Lao, Khmer, Myanmar and Tibetan (a single Thai word can pass); upgrade to real word segmentation if users of those scripts report a false win.
                if (IsUnspacedScript(rune.Value))
                {
                    if (otherHasWord) { count++; otherHasWord = false; }
                    count++;
                }
                else if (SwiftText.IsLetter(rune.ToString()) || SwiftText.IsNumber(rune.ToString())) otherHasWord = true;
            }
            if (otherHasWord) count++;
        }
        return count;
    }

    /// <summary>Unicode scalars of the scripts written without spaces between words.</summary>
    public static bool IsUnspacedScript(int value) => value switch
    {
        >= 0x0E01 and <= 0x0E3A or >= 0x0E40 and <= 0x0E5B or // Thai
        >= 0x0E81 and <= 0x0EBD or >= 0x0EC0 and <= 0x0EC6 or >= 0x0EC8 and <= 0x0ECD or // Lao
        >= 0x0F40 and <= 0x0F6C or >= 0x0F71 and <= 0x0FBC or // Tibetan
        >= 0x1000 and <= 0x103F or >= 0xAA60 and <= 0xAA7F or >= 0xA9E0 and <= 0xA9FF or // Myanmar
        >= 0x1780 and <= 0x17C5 or >= 0x17C7 and <= 0x17C8 or >= 0x17DC and <= 0x17DD or // Khmer
        >= 0x3040 and <= 0x309F or // Hiragana
        >= 0x30A0 and <= 0x30FA or >= 0x30FD and <= 0x30FF or >= 0x31F0 and <= 0x31FF or >= 0xFF66 and <= 0xFF9F or // Katakana
        >= 0x3400 and <= 0x4DBF or >= 0x4E00 and <= 0x9FFF or >= 0xF900 and <= 0xFAFF or // Han
        >= 0x20000 and <= 0x2A6DF or >= 0x2A700 and <= 0x2B73F or >= 0x2B740 and <= 0x2B81F or >= 0x2B820 and <= 0x2CEAF or >= 0x2CEB0 and <= 0x2EBEF or >= 0x2F800 and <= 0x2FA1F or >= 0x30000 and <= 0x3134F => true,
        _ => false,
    };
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
