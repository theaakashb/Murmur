// Ports fileNameChecks of app/check_cleanup.swift: spoken file names and websites (synthetic text only).
using Murmur.Core;

namespace Murmur.Core.Tests;

public class SpokenFileNamesTests
{
    [Theory]
    [InlineData("Open check dot sh and run it.", "Open check.sh and run it.")]
    [InlineData("Bump the version in package dot json.", "Bump the version in package.json.")]
    [InlineData("Run app slash check dot sh from the root.", "Run app/check.sh from the root.")]
    [InlineData("Edit the boost filter dot swift today.", "Edit the BoostFilter.swift today.")]
    [InlineData("Edit boost filter dot swift today.", "Edit BoostFilter.swift today.")]
    [InlineData("Rename it to sample dot test dot ts.", "Rename it to sample.test.ts.")]
    [InlineData("Mail the notes dot p d f now.", "Mail the notes.pdf now.")]
    [InlineData("Add a key to the dot env file.", "Add a key to the .env file.")]
    [InlineData("Open dot git ignore first.", "Open .gitignore first.")]
    [InlineData("Go to example dot com slash pricing.", "Go to example.com/pricing.")]
    [InlineData("Visit cedar lake dot com today.", "Visit cedarlake.com today.")]
    [InlineData("Put a dot on the map.", "Put a dot on the map.")]
    [InlineData("Version two dot zero dot one shipped.", "Version two dot zero dot one shipped.")]
    [InlineData("Write to sam at the rate example dot com.", "Write to sam at the rate example dot com.")]
    [InlineData("She said \"cedar dot com\" twice.", "She said \"cedar dot com\" twice.")]
    public void WritesSpokenNames(string heard, string written) => Assert.Equal(written, RuleCleaner.SpokenFileNames(heard));

    [Fact]
    public void TokenizerKeepsAWrittenNameAsOneWord() =>
        Assert.Equal(["Run", "app/check.sh", "now"], CleanupText.Tokenize("Run app/check.sh now.").Where(t => t.Kind == TokenKind.Word).Select(t => t.Text));

    static CleanupOptions All(bool trusted) => new(fillers: true, corrections: true, lists: true, punctuation: true, polish: true, professional: true, spoken: true, trustModel: trusted);

    [Theory]
    [InlineData("Run the check script.", false)]
    [InlineData("Run the check script.", true)]
    [InlineData("Run check. Sh now.", false)]
    [InlineData("Run check. Sh now.", true)]
    [InlineData("Run Check.sh now.", false)]
    [InlineData("Run Check.sh now.", true)]
    public void GuardRejectsADroppedOrChangedName(string output, bool trusted) =>
        Assert.IsType<CleanupOutcome.HeldForRecovery>(CleanupPipeline.Judge("Run check.sh now.", output, All(trusted), [], checksProfessional: true));

    [Fact]
    public void GuardKeepsAKeptName() =>
        Assert.IsNotType<CleanupOutcome.HeldForRecovery>(CleanupPipeline.Judge("run check.sh now", "Run check.sh now.", All(true), [], checksProfessional: true));

    [Fact]
    public void EmailPathStillWorks() =>
        Assert.Equal("Write to sam@example.com", RuleCleaner.SpokenCommands("Write to sam at the rate example dot com"));
}
