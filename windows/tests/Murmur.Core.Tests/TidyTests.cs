// Ports the Tidy part of app/check_modes.swift: local rules only, every rule on, never a model or provider for plain dictation, while writing
// modes still rewrite under Tidy; plus the screen-context and preload decisions that go with it.
using Murmur.Core;

namespace Murmur.Core.Tests;

public class TidyTests
{
    static readonly CleanupOptions Tidy = new(punctuation: true, spoken: true, tidy: true);
    const string TidyRaw = "Um, let's meet Tuesday, no, I mean, Thursday, at the cafe. Two hundred thousand comma one two three.";
    static readonly ScreenContext Secret = new() { Selected = "secret" };

    static ProcessingCoordinator Coordinator(ICleanupProvider? cleaner, ICleanupProvider? engine = null)
    {
        var p = new ProcessingCoordinator(TempDirs.New("tidy"), new InMemorySettingsStore());
        p.Update(p.Settings with { Options = Tidy with { TrustModel = true }, Route = CleanupRoute.Cloud, ScreenContext = true }, persist: false);
        p.CloudCleaner = cleaner; p.EngineCleaner = engine;
        return p;
    }

    static DictationStyle Style(ProcessingCoordinator p, WritingMode? mode, ScreenContext? context = null) => p.Settings.Style(mode, context);

    [Fact]
    public async Task PlainTidyRunsEveryLocalRuleAndNeverCallsAModel()
    {
        // The Local model's provider shape: fixed prompt, Natural as a model pass, presets taken.
        var spy = new MockProvider(_ => "MODEL OUTPUT", id: ProviderID.LocalModel);
        var p = Coordinator(spy, spy);
        var rules = ProcessingCoordinator.LocalRules(TidyRaw, [], CleanupOptions.Standard);
        Assert.Null(rules.Reason);
        var global = await p.ProcessAsync(TidyRaw, Style(p, null, Secret));
        Assert.Equal(rules.Text, global.Text); // Tidy on a model route writes exactly what every local rule writes
        Assert.Equal(CleanupPath.LocalRoute, global.CleanupPath); // the local route, not a fallback
        Assert.Null(global.Fallback);
        Assert.False(global.ContextUsed);
        Assert.Equal(global.Text, p.Process(TidyRaw).Text); // the synchronous path writes the same
        Assert.False(Style(p, null).UsesModel);
        Assert.False(DictationStyle.NeedsScreenContext(null, [], p.Settings.Options, true, localModel: true)); // Tidy captures no screen context
        var tidyMode = new WritingMode { Options = Tidy, Tone = Tone.Casual, ScreenContext = true };
        var modeOut = await p.ProcessAsync(TidyRaw, Style(p, tidyMode, Secret));
        Assert.True(modeOut.CleanupPath == CleanupPath.LocalRoute && modeOut.Engine is null && !modeOut.ContextUsed, "a Tidy mode without a rewrite runs local rules");
        Assert.Empty(spy.Messages); // plain Tidy dictation never calls the cleanup provider or the engine
    }

    // Writing modes still rewrite under Tidy (owner decision): exactly one rewrite call; Tidy applies to plain dictation only.
    [Theory]
    [InlineData(false, ProviderID.CustomAPI)]
    [InlineData(true, ProviderID.CustomAPI)]
    [InlineData(false, ProviderID.LocalModel)]
    [InlineData(true, ProviderID.LocalModel)]
    public async Task EmailStillRewritesUnderTidy(bool migratedAllOff, ProviderID provider)
    {
        const string emailText = "Hi Anna,\n\nPlease send the report by Friday.\n\nThanks";
        var mode = WritingMode.Presets[1] with { Options = migratedAllOff ? CleanupOptions.AllOff.Migrated() : null };
        Assert.Equal(migratedAllOff ? Tidy : null, mode.Options);
        var spy = new MockProvider(_ => emailText, id: provider);
        // The Local model rewrites presets itself (cloud cleaner); a Custom Provider rewrites through the engine.
        var p = provider == ProviderID.LocalModel ? Coordinator(spy) : Coordinator(new MockProvider(_ => "UNUSED"), spy);
        var style = Style(p, mode, Secret);
        Assert.True(style.UsesModel && style.Context is null, "the rewrite still uses the model under Tidy and captures no screen context it never sends");
        Assert.False(DictationStyle.NeedsScreenContext(mode, [], p.Settings.Options, true), "and captures none");
        var output = await p.ProcessAsync("hi anna please send the report by friday thanks", style);
        Assert.Single(spy.Messages);
        Assert.Equal(emailText, output.Text);
        Assert.Equal(CleanupPath.ModelAccepted, output.CleanupPath);
        Assert.False(output.ContextUsed);
    }

    [Fact]
    public async Task ARejectedOrMissingRewriteUnderTidyFallsBackToLocalRules()
    {
        // Drops the number and the negation, so the guard rejects it: no second, ordinary-cleanup call to the model.
        var rejecting = new MockProvider(_ => "Delete the files.");
        var p = Coordinator(rejecting, rejecting);
        const string keep = "um do not delete the 3 files";
        var rejected = await p.ProcessAsync(keep, Style(p, WritingMode.Presets[1]));
        Assert.Single(rejecting.Messages);
        Assert.Equal(ProcessingCoordinator.LocalRules(keep, [], CleanupOptions.Standard).Text, rejected.Text);
        Assert.Equal(CleanupPath.LocalRules, rejected.CleanupPath);
        Assert.Equal(CleanupFailureReason.CleanerFailed, rejected.Fallback);
        // No model or provider: the rewrite cannot run, and the dictation gets the local rules.
        var none = Coordinator(null);
        Assert.Equal(ProcessingCoordinator.LocalRules(TidyRaw, [], CleanupOptions.Standard).Text, (await none.ProcessAsync(TidyRaw, Style(none, WritingMode.Presets[1]))).Text);
    }

    [Fact]
    public void ScreenContextUnderTidy()
    {
        // Tidy never sends screen context, plain dictation or preset rewrite, so it captures none.
        foreach (var preset in WritingMode.Presets)
        {
            Assert.Null(DictationStyle.ForMode(preset, Tidy, true, Secret).Context);
            Assert.False(DictationStyle.NeedsScreenContext(preset, [], Tidy, true), $"{preset.Name} under Tidy captures no screen context");
        }
        Assert.False(DictationStyle.NeedsScreenContext(null, WritingMode.Presets, Tidy, true), "an enabled preset a trigger word could pick captures none");
        var tidyMode = new WritingMode { Options = Tidy, ScreenContext = true, Triggers = ["tidy mode"] };
        Assert.False(DictationStyle.NeedsScreenContext(tidyMode, [], Tidy, true));
        Assert.False(DictationStyle.NeedsScreenContext(null, [tidyMode], Tidy, true));
        Assert.Null(DictationStyle.ForMode(null, Tidy, true, Secret).Context); // plain Tidy captures none
        Assert.False(DictationStyle.NeedsScreenContext(WritingMode.Presets[1] with { ScreenContext = false }, [], Tidy, true)); // context off: none
        // A model style under a global Tidy still takes it when screen context is on.
        var polishMode = new WritingMode { Options = CleanupStyle.Polish.Options(), ScreenContext = true };
        Assert.NotNull(DictationStyle.ForMode(polishMode, Tidy, true, Secret).Context);
        Assert.True(DictationStyle.NeedsScreenContext(polishMode, [], Tidy, true), "a Polish mode still captures it");
        // Natural on the Local model still takes it, as before.
        Assert.True(DictationStyle.NeedsScreenContext(null, [], CleanupOptions.Standard, true, localModel: true));
    }

    [Fact]
    public void DictationStartPreloadsTheModelOnlyWhenTheDictationCanUseIt()
    {
        var tidyMode = new WritingMode { Options = Tidy };
        var polishMode = new WritingMode { Options = CleanupStyle.Polish.Options() };
        Assert.False(DictationStyle.PreloadsModel(null, WritingMode.Presets, Tidy)); // plain Tidy dictation with enabled presets
        Assert.False(DictationStyle.PreloadsModel(tidyMode, [tidyMode], Tidy)); // a Tidy mode without a rewrite
        Assert.True(DictationStyle.PreloadsModel(WritingMode.Presets[1], WritingMode.Presets, Tidy)); // a start mode with a rewrite
        Assert.True(DictationStyle.PreloadsModel(null, [], CleanupOptions.Standard)); // a model style globally, as before
        Assert.True(DictationStyle.PreloadsModel(null, [polishMode], Tidy)); // or in an enabled mode
        Assert.False(DictationStyle.PreloadsModel(null, [polishMode with { Enabled = false }], Tidy));
    }

    [Fact]
    public void SavedModesMigrateToTheirStyle()
    {
        var store = new InMemorySettingsStore();
        List<WritingMode> old =
        [
            new() { Name = "faithful", Options = CleanupOptions.AllOff },
            new() { Name = "natural", Options = new CleanupOptions(fillers: false) },
            new() { Name = "polish", Options = new CleanupOptions(lists: false, polish: true) },
            new() { Name = "pro", Options = new CleanupOptions(punctuation: false, professional: true) },
            new() { Name = "inherit" },
        ];
        WritingModes.Save(old, store); store.Set(WritingModes.PresetsSeededKey, true);
        var loaded = WritingModes.Load(store);
        // Each mode keeps its style, an all-off mode becomes Tidy, "Same as Cleanup" stays null, and the stored switches are ignored.
        Assert.Equal([CleanupStyle.Tidy, CleanupStyle.Natural, CleanupStyle.Polish, CleanupStyle.Professional, null], loaded.Select(m => m.Options is { } o ? CleanupStyles.From(o) : (CleanupStyle?)null));
        Assert.Equal(new[] { CleanupStyle.Tidy, CleanupStyle.Natural, CleanupStyle.Polish, CleanupStyle.Professional }.Select(s => s.Options()), loaded.Select(m => m.Options).OfType<CleanupOptions>());
    }
}
