// Ports fileNameChecks of app/check_cleanup.swift and app/check_processing.swift: spoken file names and websites (synthetic text only).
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
    // More than one word joins only after a clear left boundary.
    [InlineData("edit the boost filter dot swift", "edit the BoostFilter.swift")]
    [InlineData("I need package dot json", "I need package.json")]
    [InlineData("can you review package dot json", "can you review package.json")]
    [InlineData("run lint before check dot sh", "run lint before check.sh")]
    [InlineData("did you push config dot yml", "did you push config.yml")]
    [InlineData("upload the new config dot json", "upload the new config.json")]
    // A path takes one word per folder: a multi-word folder keeps its other words.
    [InlineData("run module one slash models slash check dot sh", "run module one/models/check.sh")]
    [InlineData("open user underscore settings dot py", "open user underscore settings.py")]
    // Everyday endings need a path or a file verb.
    [InlineData("tap the red dot app icon", "tap the red dot app icon")]
    [InlineData("the red dot app", "the red dot app")]
    [InlineData("we use the dot co domain", "we use the dot co domain")]
    [InlineData("open murmur dot app", "open murmur.app")]
    [InlineData("check server dot log for errors", "check server.log for errors")]
    [InlineData("see logs slash server dot log", "see logs/server.log")]
    // Email speech is left to spoken commands.
    [InlineData("write to sam at gmail dot com", "write to sam at gmail dot com")]
    public void WritesSpokenNames(string heard, string written) => Assert.Equal(written, RuleCleaner.SpokenFileNames(heard));

    [Fact]
    public void TokenizerKeepsAWrittenNameAsOneWord() =>
        Assert.Equal(["Run", "app/check.sh", "now"], CleanupText.Tokenize("Run app/check.sh now.").Where(t => t.Kind == TokenKind.Word).Select(t => t.Text));

    [Fact]
    public void OtherDottedFormsRoundTripAndOnlyNamesAreWritten()
    {
        // Other dotted written forms: only real names become one written word, and text round-trips unchanged.
        const string dotted = "Try Node.js in the U.S., e.g. version 3.5, with Ms. Alvarez at sam@gmail.com or www.example.com today.";
        var tokens = CleanupText.Tokenize(dotted);
        Assert.Equal(dotted, CleanupText.Render(tokens));
        Assert.Equal(["Node.js", "gmail.com", "www.example.com"], tokens.Where(t => t.Kind == TokenKind.Word && SpokenNames.IsWritten(t.Text)).Select(t => t.Text));
    }

    static readonly CleanupOptions Local = new(fillers: true, corrections: true, punctuation: true, spoken: true);

    // Local rules keep a written name's case at a sentence start and pass their own guard.
    [Theory]
    [InlineData("check.sh is broken", "check.sh is broken")]
    [InlineData("um check.sh is broken", "check.sh is broken")]
    [InlineData(".env is missing", ".env is missing")]
    [InlineData("It failed. check.sh again", "It failed. check.sh again")]
    public void LocalRulesKeepAWrittenNamesCase(string raw, string want)
    {
        var got = CleanupPipeline.Process(raw, Local, new RuleCleaner());
        Assert.True(got == new CleanupOutcome.Cleaned(want) || got == new CleanupOutcome.Unchanged(want), $"{raw} -> {got}");
    }

    [Fact]
    public void CapitalizedLeavesAWrittenNameAlone()
    {
        Assert.Equal("check.sh", CleanupText.Capitalized("check.sh"));
        Assert.Equal("Report", CleanupText.Capitalized("report"));
    }

    [Fact]
    public void GuardAllowsANameTheLocalRulesDrop()
    {
        // A spoken repair the local rules make may drop a name; a model that drops it the same way passes too.
        const string repair = "open check.sh, I mean, config.sh";
        var localRepair = new RuleCleaner().Clean(repair, Local);
        Assert.IsNotType<CleanupOutcome.HeldForRecovery>(CleanupPipeline.Judge(repair, localRepair, Local, []));
    }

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

    // The old "example dot com" rule is gone: email-shaped speech without "at the rate" is not half-formatted.
    [Fact]
    public void EmailSpeechWithoutAtTheRateIsNotHalfFormatted() =>
        Assert.Equal("write to sam at gmail dot com", RuleCleaner.SpokenCommands("write to sam at gmail dot com"));

    // fileNameChecks of app/check_processing.swift: prepare, the cleanup guard and its fallback in every style.
    [Fact]
    public async Task ProcessingKeepsSpokenNamesInEveryStyle()
    {
        var p = new ProcessingCoordinator(TempDirs.New("file-names"), new InMemorySettingsStore());
        // Natural on the local route: a name at a sentence start keeps its case and the local rules pass their own guard.
        p.Update(p.Settings with { Route = CleanupRoute.Local, Options = new CleanupOptions(fillers: true, punctuation: true, spoken: true) }, persist: false);
        foreach (var (raw, name) in new[] { ("um check dot sh is broken period i'll fix it", "check.sh"), ("dot env is missing", ".env"), ("It failed. check dot sh again", "check.sh") })
        {
            var r = p.Process(raw);
            Assert.True((r.Text ?? "").Contains(name) && !(r.Text ?? "").ToLowerInvariant().Contains("um ") && r.Fallback is null, $"Natural local: {raw} -> {r.Text} {r.Fallback}");
        }
        Assert.Contains("red dot app icon", p.Process("tap the red dot app icon").Text);
        // Polish with the full guard: a model that keeps the name is accepted; one that capitalizes or drops it falls back, name intact.
        p.Update(p.Settings with { Route = CleanupRoute.Cloud, Options = CleanupOptions.Standard with { Polish = true, TrustModel = false } }, persist: false);
        p.CloudCleaner = MockProvider.Fixed("Run check.sh now.");
        Assert.Equal("Run check.sh now.", (await p.ProcessAsync("run check dot sh now")).Text);
        foreach (var bad in new[] { "Check.sh is broken.", "The check script is broken." })
        {
            p.CloudCleaner = MockProvider.Fixed(bad);
            var r = await p.ProcessAsync("check dot sh is broken");
            Assert.True((r.Text ?? "").StartsWith("check.sh") && r.Fallback == CleanupFailureReason.UnexplainedDeletion, $"Polish: {bad} -> {r.Text}");
        }
        // Professional on the trusted Local model: still no recased or dropped name.
        p.Update(p.Settings with { Options = new CleanupOptions(punctuation: true, professional: true, trustModel: true) }, persist: false);
        p.CloudCleaner = new MockProvider(_ => "Please run check.sh now.", id: ProviderID.LocalModel);
        Assert.Equal("Please run check.sh now.", (await p.ProcessAsync("please run check dot sh now")).Text);
        p.CloudCleaner = new MockProvider(_ => "Please run Check.sh now.", id: ProviderID.LocalModel);
        var recased = await p.ProcessAsync("please run check dot sh now");
        Assert.True((recased.Text ?? "").Contains("check.sh") && !(recased.Text ?? "").Contains("Check.sh") && recased.Fallback == CleanupFailureReason.UnexplainedDeletion, $"Professional: {recased.Text}");
    }
}
