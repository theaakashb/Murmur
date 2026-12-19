// Ports the cleanup style checks in app/check_controller.swift and app/check_ui.swift (four styles, Tidy, and the switch migration).
using Murmur.Core;

namespace Murmur.Core.Tests;

public class CleanupStyleTests
{
    static readonly CleanupOptions TidyOptions = new(punctuation: true, spoken: true, tidy: true);

    [Fact]
    public void FourStylesInTheMacOrderEachRunningEveryEdit()
    {
        Assert.Equal([CleanupStyle.Tidy, CleanupStyle.Natural, CleanupStyle.Polish, CleanupStyle.Professional], Enum.GetValues<CleanupStyle>());
        Assert.Equal(["Tidy", "Natural", "Polish", "Professional"], Enum.GetValues<CleanupStyle>().Select(s => s.Label()));
        foreach (var style in Enum.GetValues<CleanupStyle>())
        {
            var o = style.Options();
            Assert.True(o.Fillers && o.Corrections && o.Lists && o.Punctuation && o.Spoken, $"{style} runs all five edits");
            Assert.Equal(style, CleanupStyles.From(o));
            // Every help line ends with the same example sentence.
            Assert.Contains("“Let’s meet", style.Help());
        }
        Assert.Equal(TidyOptions, CleanupStyle.Tidy.Options());
        Assert.False(TidyOptions.UsesRoute);
        Assert.False(TidyOptions.Polish || TidyOptions.Professional);
        Assert.False(new CleanupOptions(professional: true, tidy: true).Polish);
        Assert.Contains("never a model", CleanupStyle.Tidy.Help());
        Assert.Contains("this PC", CleanupStyle.Tidy.Help());
        Assert.Equal(CleanupOptions.Standard, CleanupStyle.Natural.Options());
    }

    [Fact]
    public void ExplicitStyleSelectionMapsToFlagsAndRemembersTheProvider()
    {
        var polish = CleanupStyles.Select(CleanupStyle.Polish, CleanupChoice.LocalModel);
        Assert.Equal(CleanupChoice.LocalModel, polish.Route); // Polish runs on the Local model.
        Assert.Equal(CleanupOptions.Standard with { Polish = true }, polish.Options);

        var natural = CleanupStyles.Select(CleanupStyle.Natural, CleanupChoice.CustomAPI);
        Assert.Equal(CleanupChoice.CustomAPI, natural.Route); // Natural remembers the AI provider without using it.
        Assert.Equal(CleanupOptions.Standard, natural.Options);

        // Tidy: every edit on, no model level, and the stored route left for the other styles.
        var tidy = CleanupStyles.Select(CleanupStyle.Tidy, CleanupChoice.CustomAPI);
        Assert.Equal(CleanupChoice.CustomAPI, tidy.Route);
        Assert.Equal(TidyOptions, tidy.Options);
        Assert.Equal(CleanupStyle.Tidy, CleanupStyles.Current(tidy.Route, tidy.Options));

        // A model style over Tidy leaves Tidy.
        var professional = CleanupStyles.Select(CleanupStyle.Professional, tidy.Route);
        Assert.Equal(CleanupChoice.CustomAPI, professional.Route);
        Assert.True(professional.Options.Polish && professional.Options.Professional && !professional.Options.Tidy && professional.Options.UsesRoute);

        // A Local model that runs no model levels sends Polish and Professional to the Custom Provider.
        using var _ = LocalCleanupModels.Use(PlainModel.Profile);
        Assert.Equal(CleanupChoice.CustomAPI, CleanupStyles.Select(CleanupStyle.Polish, CleanupChoice.LocalModel).Route);
        Assert.Equal(CleanupChoice.LocalModel, CleanupStyles.Select(CleanupStyle.Tidy, CleanupChoice.LocalModel).Route);
    }

    [Fact]
    public void ChosenStyleIsWhatSettingsAndProcessingLoad()
    {
        foreach (var style in Enum.GetValues<CleanupStyle>())
        {
            var store = new InMemorySettingsStore();
            style.Options().Save(store);
            Assert.Equal(style, CleanupStyles.Current(CleanupChoice.LocalModel, ProcessingSettings.Load(store).Options));
            Assert.Equal(style.Options() with { TrustModel = true }, ProcessingSettings.Load(store).Options);
        }
    }

    // Migration: saved cleanup switches become a style, and the switches themselves are ignored from then on (check_controller "migrated").
    public static TheoryData<string, Dictionary<string, bool>, CleanupStyle> MigrationCases => new()
    {
        { "every switch off (the old Faithful) becomes Tidy", AllOff(), CleanupStyle.Tidy },
        { "every switch off becomes Tidy even with a stored model level", new(AllOff()) { ["cleanupPolish"] = true, ["cleanupProfessional"] = true }, CleanupStyle.Tidy },
        { "defaults stay Natural", [], CleanupStyle.Natural },
        { "Natural with some switches off stays Natural", new() { ["cleanupFillers"] = false, ["cleanupPunctuation"] = false }, CleanupStyle.Natural },
        { "Polish stays Polish", new() { ["cleanupPolish"] = true, ["cleanupLists"] = false, ["cleanupSpokenCommands"] = false }, CleanupStyle.Polish },
        { "Professional stays Professional", new() { ["cleanupPolish"] = true, ["cleanupProfessional"] = true, ["cleanupCorrections"] = false }, CleanupStyle.Professional },
        { "Tidy stays Tidy", new() { ["cleanupTidy"] = true, ["cleanupFillers"] = false }, CleanupStyle.Tidy },
        { "one switch on keeps the style", new(AllOff()) { ["cleanupSpokenCommands"] = true }, CleanupStyle.Natural },
    };

    static Dictionary<string, bool> AllOff() => new()
    {
        ["cleanupFillers"] = false, ["cleanupCorrections"] = false, ["cleanupLists"] = false, ["cleanupPunctuation"] = false, ["cleanupSpokenCommands"] = false,
    };

    [Theory]
    [MemberData(nameof(MigrationCases))]
    public void SavedSwitchesMigrateToTheirStyleWithEveryEditOn(string name, Dictionary<string, bool> stored, CleanupStyle expected)
    {
        var store = new InMemorySettingsStore();
        store.Set(RouteSettings.Key.Cleanup, CleanupChoice.LocalModel.RawValue()); // a current route: no route migration
        foreach (var (key, value) in stored) store.Set(key, value);
        var options = ProcessingSettings.Load(store).Options;
        Assert.True(expected == CleanupStyles.Current(CleanupChoice.LocalModel, options), name);
        Assert.Equal(expected.Options() with { TrustModel = true }, options);
    }

    [Fact]
    public void MigratedTidyRunsTheRules()
    {
        const string raw = "Um, call acme, no, I mean Bob.";
        Assert.NotEqual(new CleanupOutcome.Unchanged(raw), CleanupPipeline.Process(raw, CleanupOptions.AllOff.Migrated(), new RuleCleaner(), []));
        Assert.Equal(TidyOptions, CleanupOptions.AllOff.Migrated());
        Assert.Equal(new CleanupOptions(punctuation: true, polish: true, spoken: true), new CleanupOptions(fillers: false, polish: true).Migrated());
        Assert.Equal(CleanupOptions.Standard.Migrated(), CleanupOptions.Standard.Migrated().Migrated()); // idempotent
    }

    [Fact]
    public void ASavedFaithfulLabelRestoresAsTidy()
    {
        Assert.Equal(CleanupStyle.Tidy, CleanupStyles.FromLabel("Faithful"));
        Assert.Equal(CleanupStyle.Natural, CleanupStyles.FromLabel("Natural"));
        Assert.Equal(CleanupStyle.Tidy, CleanupStyles.FromLabel("Tidy"));
        Assert.Null(CleanupStyles.FromLabel(null));
        Assert.Null(CleanupStyles.FromLabel("Strict"));
    }

    [Fact]
    public void SearchFindsTheCleanupStyleNotTheOldSwitches()
    {
        foreach (var word in new[] { "filler", "tidy", "faithful", "punctuation", "numbers" }) Assert.True(SettingsSearchKeywords.Matches("Cleanup style", word), word);
        Assert.False(SettingsSearchKeywords.Matches("Remove filler words", "filler"));
        Assert.False(SettingsSearchKeywords.Matches("Cleanup style", ""));
    }

    [Fact]
    public void SavedModeCannotRunCloudFeaturesOnALocalModelWithoutLevels()
    {
        using var _ = LocalCleanupModels.Use(PlainModel.Profile); // a model without levels on its route
        var mode = new WritingMode
        {
            Options = CleanupOptions.Standard with { Polish = true, Professional = true },
            Tone = Tone.Casual,
            Instructions = "Rewrite as an email",
            Transform = ModeTransform.Email,
            ScreenContext = true,
        };
        var context = new ScreenContext { Selected = "Fixture selection" };
        var saved = DictationStyle.ForMode(mode, CleanupOptions.Standard, false, context);
        Assert.Same(context, saved.Context);
        var effective = CleanupChoice.LocalModel.EffectiveStyle(saved);
        Assert.Equal(CleanupOptions.Standard, effective.Options);
        Assert.Equal(Tone.Casual, effective.Tone);
        Assert.Empty(effective.Instructions);
        Assert.Null(effective.Transform);
        Assert.Null(effective.Context);
        Assert.False(effective.UsesEngine);
        Assert.Same(saved, CleanupChoice.CustomAPI.EffectiveStyle(saved));
    }

    [Fact]
    public void ALocalModelWithoutLevelsShowsNaturalAndKeepsTheSavedCloudLevel()
    {
        using var _ = LocalCleanupModels.Use(PlainModel.Profile); // a model without levels on its route
        var saved = CleanupOptions.Standard with { Polish = true, Professional = true, TrustModel = true };
        Assert.Equal(CleanupStyle.Natural, CleanupStyles.Current(CleanupChoice.LocalModel, saved));
        Assert.Equal(CleanupOptions.Standard, CleanupChoice.LocalModel.EffectiveOptions(saved));
        Assert.Equal(CleanupStyle.Professional, CleanupStyles.Current(CleanupChoice.CustomAPI, saved));
        Assert.Equal(saved, CleanupChoice.CustomAPI.EffectiveOptions(saved));
        Assert.Equal(CleanupStyle.Tidy, CleanupStyles.Current(CleanupChoice.LocalModel, TidyOptions));
    }
}
