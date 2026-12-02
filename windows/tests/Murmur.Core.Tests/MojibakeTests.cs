using System.Text.RegularExpressions;

namespace Murmur.Core.Tests;

/// <summary>UTF-8 text re-read as Windows-1252 turns curly quotes and dashes into "a-circumflex, euro" and "A-tilde, symbol" runs
/// (damage repaired in ad91b5c). Scans the sources so it cannot return. The patterns are written as escapes so this file stays clean.</summary>
public class MojibakeTests
{
    // Bytes 0x80-0xBF as Windows-1252 shows them: the second character of a re-read multi-byte UTF-8 sequence.
    const string Cont = "\u0080-\u00bf\u0152\u0153\u0160\u0161\u0178\u017d\u017e\u0192\u02c6\u02dc\u2013\u2014\u2018-\u201a\u201c-\u201e\u2020-\u2022\u2026\u2030\u2039\u203a\u20ac\u2122";

    // Any UTF-8 lead byte as Windows-1252 shows it (0xC2-0xF4: A-circumflex to o-circumflex) followed by a continuation, or any C1 control:
    // Windows-1252 leaves 0x81, 0x8D, 0x8F, 0x90 and 0x9D undefined, so the left arrow came back as a-circumflex, dagger, U+0090. The Welcome
    // "Ready" tick (U+E73E, lead 0xEE) came back as i-circumflex, oe, three-quarters and drew as boxes, which the first lead list missed.
    static readonly Regex Damage = new($"[\u00c2-\u00f4][{Cont}]|[\u0080-\u009f]", RegexOptions.CultureInvariant);

    [Fact]
    public void SourcesAndDocsHaveNoDoubleEncodedText()
    {
        var src = Path.Combine(ModelTestSupport.RepoRoot(), "windows", "src");
        var sep = Path.DirectorySeparatorChar;
        var files = new[] { "*.cs", "*.md", "*.xaml", "*.resw", "*.json" }.SelectMany(p => Directory.EnumerateFiles(src, p, SearchOption.AllDirectories))
            .Where(f => !f.Contains($"{sep}obj{sep}") && !f.Contains($"{sep}bin{sep}")).ToList();
        Assert.NotEmpty(files);
        var bad = files.SelectMany(f => File.ReadLines(f).Select((line, i) => (f, i, line)).Where(x => Damage.IsMatch(x.line)))
            .Select(x => $"{Path.GetRelativePath(src, x.f)}:{x.i + 1}").ToList();
        Assert.True(bad.Count == 0, "Double-encoded text (mojibake) at: " + string.Join(", ", bad));
    }
}
