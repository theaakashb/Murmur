// Page four's app chips: the apps each pick is likely to use, kept to the ones installed. Pure logic; the scan itself is in Murmur.App.
namespace Murmur.Core;

/// <param name="Match">Lower-case fragments; the app is installed when any scanned name equals one or contains it as a whole word.</param>
public sealed record AppCandidate(string Name, string[] Match, bool FallbackOnly = false);

public static class AppCandidates
{
    public const int MaxChips = 5, MinDetected = 2, FillTo = 3;

    // Priority order, as in the contract (Windows column). Gmail and Google Docs run in a browser: fallback only.
    public static IReadOnlyList<AppCandidate> For(GuideUse use) => use switch
    {
        GuideUse.Messages => [new("Slack", ["slack"]), new("Teams", ["microsoft teams", "msteams", "teams"]), new("WhatsApp", ["whatsapp", "whatsappdesktop"]), new("Discord", ["discord"]), new("Telegram", ["telegram"])],
        GuideUse.Email => [new("Outlook", ["outlook", "outlookforwindows"]), new("Mail", ["mail and calendar", "windowscommunicationsapps"]), new("Thunderbird", ["thunderbird"]), new("Gmail", [], FallbackOnly: true)],
        GuideUse.Notes => [new("Notion", ["notion"]), new("OneNote", ["onenote"]), new("Obsidian", ["obsidian"]), new("Notepad", ["notepad"]), new("Google Docs", [], FallbackOnly: true)],
        _ => [new("Claude", ["claude"]), new("ChatGPT", ["chatgpt"]), new("Cursor", ["cursor"]), new("VS Code", ["visual studio code", "vscode"])],
    };

    /// <summary>True when the scanned name is the fragment or contains it as a whole word.</summary>
    static readonly string[] NotTheApp = ["uninstall", "setup", "install", "help", "readme", "license", "licence"];

    /// <summary>A Start menu shortcut that starts the app itself, not its uninstaller, installer, help or licence page.</summary>
    public static bool Launchable(string shortcutName) => !NotTheApp.Any(w => shortcutName.Contains(w, StringComparison.OrdinalIgnoreCase));

    /// <summary>Whole-name match (the app's name or a fragment, with or without "Microsoft "), so "Notepad++" is not Notepad. A versioned shortcut name simply does not launch.</summary>
    static bool IsTheApp(AppCandidate app, string shortcutName)
    {
        var n = shortcutName.Trim();
        return new[] { app.Name }.Concat(app.Match).Any(m => n.Equals(m, StringComparison.OrdinalIgnoreCase) || n.Equals("Microsoft " + m, StringComparison.OrdinalIgnoreCase));
    }

    /// <summary>The shortcut path to open for the chosen chip, or null when none of the scanned shortcuts is the app.</summary>
    public static string? LaunchPath(AppCandidate? candidate, string chip, IEnumerable<(string Name, string Path)> links)
    {
        foreach (var (name, path) in links)
            if (Launchable(name) && (candidate is not null ? IsTheApp(candidate, name) : name.Equals(chip, StringComparison.OrdinalIgnoreCase))) return path;
        return null;
    }

    public static bool Installed(AppCandidate app, IEnumerable<string> scanned) =>
        app.Match.Length > 0 && scanned.Any(n => { var name = n.ToLowerInvariant(); return app.Match.Any(m => name == m || System.Text.RegularExpressions.Regex.IsMatch(name, @"(?<![a-z0-9])" + System.Text.RegularExpressions.Regex.Escape(m) + @"(?![a-z0-9])")); });

    /// <summary>The installed candidates of the picked uses (one pick after another's first, then second, and so on), at most five, deduped; if fewer than two were found the fixed names fill up to three; "Another app" is always last.</summary>
    public static IReadOnlyList<string> Chips(IReadOnlyList<GuideUse> uses, Func<AppCandidate, bool> installed, string any)
    {
        var picks = uses.Count > 0 ? uses : [GuideUse.Messages];
        var lists = picks.Select(u => For(u).Where(c => !c.FallbackOnly && installed(c)).Select(c => c.Name).ToList()).ToList();
        var chips = new List<string>();
        for (int rank = 0; chips.Count < MaxChips && lists.Any(l => rank < l.Count); rank++)
            foreach (var l in lists)
                if (rank < l.Count && chips.Count < MaxChips && !chips.Contains(l[rank])) chips.Add(l[rank]);
        if (chips.Count < MinDetected)
            foreach (var name in picks.SelectMany(u => GuideText.For(u).Apps))
                if (chips.Count < FillTo && !chips.Contains(name)) chips.Add(name);
        chips.Add(any);
        return chips;
    }
}
