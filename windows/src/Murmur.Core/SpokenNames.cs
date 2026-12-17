// Port of module-one/models/Runner/Sources/ModelBench/SpokenNames.swift; the lists come from shared/spoken_names.json.
using System.Collections.Frozen;

namespace Murmur.Core;

/// <summary>File extensions, domain endings and dotfiles that mark a spoken file name or website ("check dot sh", "example dot com").</summary>
public static class SpokenNames
{
    sealed class NamesData
    {
        public string[] FileExtensions { get; set; } = [];
        public string[] DomainEndings { get; set; } = [];
        public string[] EverydayEndings { get; set; } = [];
        public string[][] DotFiles { get; set; } = [];
    }

    static readonly NamesData Data = SharedData.Load<NamesData>("spoken_names");
    public static readonly FrozenSet<string> FileExtensions = Data.FileExtensions.ToFrozenSet();
    public static readonly FrozenSet<string> DomainEndings = Data.DomainEndings.ToFrozenSet();
    /// <summary>Spoken dotfiles, said as "dot" plus these words: "dot git ignore" -> ".gitignore".</summary>
    public static readonly IReadOnlyList<string[]> DotFiles = Data.DotFiles;
    public static readonly FrozenSet<string> Endings = Data.FileExtensions.Concat(Data.DomainEndings).ToFrozenSet();
    /// <summary>Endings that are also everyday words ("the red dot app icon"): spoken, they need more evidence (RuleCleaner.SpokenFileNames).</summary>
    public static readonly FrozenSet<string> EverydayEndings = Data.EverydayEndings.ToFrozenSet();

    public static bool IsNameChar(string c) => SwiftText.IsLetter(c) || SwiftText.IsNumber(c) || c == "_" || c == "-";

    /// <summary>The end of a written file name, path or domain starting at <paramref name="i"/> ("app/check.sh", ".env",
    /// "example.com"), or null. Its last dot segment must be a known ending or the whole name a dotfile.</summary>
    public static int? NameEnd(IReadOnlyList<string> chars, int i)
    {
        int j = i;
        while (j < chars.Count && (IsNameChar(chars[j]) || ((chars[j] == "." || chars[j] == "/") && j + 1 < chars.Count && IsNameChar(chars[j + 1])))) j++;
        return j > i && IsWritten(string.Concat(chars.Skip(i).Take(j - i))) ? j : null;
    }

    /// <summary>"check.sh", "app/check.sh", "example.com/pricing", ".gitignore".</summary>
    public static bool IsWritten(string s)
    {
        var lower = SwiftText.Lowercased(s);
        if (lower.StartsWith('.') && DotFiles.Any(f => string.Concat(f) == lower[1..])) return true;
        var host = lower.Split('/', StringSplitOptions.RemoveEmptyEntries).LastOrDefault(p => p.Contains('.'));
        if (host is null || (host[0] == '.' && !host[1..].Contains('.'))) return false;
        var parts = host.Split('.', StringSplitOptions.RemoveEmptyEntries);
        return parts.Length >= 2 && Endings.Contains(parts[^1]);
    }
}
