using System.IO.Compression;
using System.Reflection;
using System.Text;

namespace Murmur.Core;

/// <summary>
/// The English lexicon behind every <c>isCommonWord</c> check (dictionary respelling, learning, BoostFilter).
/// The Mac asks NSSpellChecker; Windows ships a pinned word list instead (SCOWL 2026.02.25, size 60, American,
/// lowercase-only, no abbreviations; see windows/shared/lexicon/README.md), so every PC and CI agree.
/// It is thread-safe and immutable after the first load.
/// </summary>
public sealed class Lexicon
{
    const string Resource = "shared/lexicon/english-scowl-60.txt.gz";
    const string NamesResource = "shared/lexicon/english-names-60.txt.gz";

    static readonly Lazy<Lexicon> english = new(LoadEnglish, LazyThreadSafetyMode.ExecutionAndPublication);

    /// <summary>The bundled English lexicon, loaded on first use.</summary>
    public static Lexicon English => english.Value;

    readonly HashSet<string> words;
    readonly HashSet<string> names;

    /// <summary><paramref name="lowercaseNames"/> are the lowercased known names (words SCOWL lists only with a capital: Robert, Paris); they are never common words.</summary>
    public Lexicon(IEnumerable<string> lowercaseWords, IEnumerable<string>? lowercaseNames = null)
    {
        words = new HashSet<string>(lowercaseWords, StringComparer.Ordinal);
        names = new HashSet<string>(lowercaseNames ?? [], StringComparer.Ordinal);
    }

    public int Count => words.Count;

    /// <summary>
    /// True for an ordinary English word. Case-insensitive, so "Paris" and "paris" answer alike (the list
    /// holds only words SCOWL lists in lowercase, so names are not common). A typographic apostrophe counts as
    /// "'". "word's" is common when "word" is; a hyphenated word is common when every part is, which is how
    /// NSSpellChecker treated hyphenated words in the measured sample.
    /// </summary>
    public bool IsCommonWord(string word)
    {
        if (string.IsNullOrWhiteSpace(word)) return false;
        var w = word.Trim().Replace('’', '\'').ToLowerInvariant();
        if (Base(w)) return true;
        if (!w.Contains('-')) return false;
        foreach (var part in w.Split('-'))
            if (part.Length == 0 || !Base(part)) return false;
        return true;
    }

    /// <summary>
    /// True for a known name written Capitalized ("Robert", not "robert" or "ROBERT"). Not part of <see cref="IsCommonWord"/>:
    /// the dictionary uses it only to decide that a word is already a name, so it is not respelled loosely.
    /// </summary>
    public bool IsKnownName(string word)
    {
        var w = word.Trim();
        return w.Length > 0 && w == char.ToUpperInvariant(w[0]) + w[1..].ToLowerInvariant() && names.Contains(w.ToLowerInvariant());
    }

    bool Base(string w) => words.Contains(w) || (w.EndsWith("'s", StringComparison.Ordinal) && words.Contains(w[..^2]));

    static Lexicon LoadEnglish() => new(Read(Resource, 90_000), Read(NamesResource, 9_000));

    static List<string> Read(string resource, int capacity)
    {
        using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(resource)
            ?? throw new InvalidOperationException($"Missing embedded resource {resource}.");
        using var gzip = new GZipStream(stream, CompressionMode.Decompress);
        using var reader = new StreamReader(gzip, new UTF8Encoding(false));
        var list = new List<string>(capacity);
        for (var line = reader.ReadLine(); line != null; line = reader.ReadLine())
            if (line.Length > 0) list.Add(line);
        return list;
    }
}
