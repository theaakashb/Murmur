// Ports the cleanup style checks in app/check_controller.swift and app/check_ui.swift.
using Murmur.Core;

namespace Murmur.Core.Tests;

public class CleanupStyleTests
{
    [Fact]
    public void GuideStartsFromTheSameSwitchesForPreviewAndApply()
    {
        var partial = CleanupOptions.AllOff with { Fillers = true };
        Assert.Equal(CleanupOptions.Standard, CleanupStyles.GuideBase(true, CleanupOptions.AllOff));
        Assert.Equal(CleanupOptions.AllOff, CleanupStyles.GuideBase(false, CleanupOptions.Standard));
        Assert.Equal(partial, CleanupStyles.GuideBase(true, partial));

        // A setting saved as Faithful (every switch off) loads from the store and previews Natural with the standard edits, which is what Use style applies.
        var store = new InMemorySettingsStore();
        new ProcessingSettings { Options = CleanupOptions.AllOff }.Save(store);
        var saved = ProcessingSettings.Load(store).Options;
        Assert.False(saved.AnyEnabled);
        var natural = CleanupStyles.Select(CleanupStyle.Natural, CleanupChoice.LocalRules, CleanupStyles.GuideBase(true, saved));
        Assert.Equal(CleanupOptions.Standard, natural.Options);
    }

    [Fact]
    public void ExplicitStyleSelectionMapsToFlagsAndRemembersTheProvider()
    {
        using var _ = LocalCleanupModels.Use(PlainModel.Profile); // a model without levels on its route
        var polish = CleanupStyles.Select(CleanupStyle.Polish, CleanupChoice.LocalRules, CleanupOptions.AllOff);
        Assert.Equal(CleanupChoice.CustomAPI, polish.Route);
        Assert.Equal(CleanupOptions.Standard with { Polish = true }, polish.Options);

        var natural = CleanupStyles.Select(CleanupStyle.Natural, CleanupChoice.CustomAPI, polish.Options);
        Assert.Equal(CleanupChoice.CustomAPI, natural.Route);
        Assert.Equal(CleanupOptions.Standard, natural.Options);

        var professional = CleanupStyles.Select(CleanupStyle.Professional, natural.Route, natural.Options);
        Assert.Equal(CleanupChoice.CustomAPI, professional.Route);
        Assert.True(professional.Options.Polish && professional.Options.Professional);

        // Natural keeps the switches it finds, and every switch off reads back as Natural, whatever it was called when saved.
        var off = CleanupStyles.Select(CleanupStyle.Natural, professional.Route, CleanupOptions.AllOff);
        Assert.Equal(CleanupOptions.AllOff, off.Options);
        Assert.Equal(CleanupStyle.Natural, CleanupStyles.Current(off.Route, off.Options));
        Assert.Equal(CleanupStyle.Natural, CleanupStyles.Current(off.Route, CleanupOptions.AllOff with { Polish = true }));
    }

    [Theory]
    [InlineData(CleanupChoice.LocalRules)]
    [InlineData(CleanupChoice.LocalModel)]
    public void SavedModeCannotRunCloudFeaturesOnALocalRoute(CleanupChoice local)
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
        var effective = local.EffectiveStyle(saved);
        Assert.Equal(CleanupOptions.Standard, effective.Options);
        Assert.Equal(Tone.Casual, effective.Tone);
        Assert.Empty(effective.Instructions);
        Assert.Null(effective.Transform);
        Assert.Null(effective.Context);
        Assert.False(effective.UsesEngine);
        Assert.Same(saved, CleanupChoice.CustomAPI.EffectiveStyle(saved));
    }

    [Theory]
    [InlineData(CleanupChoice.LocalRules)]
    [InlineData(CleanupChoice.LocalModel)]
    public void LocalRoutesUseNaturalAndKeepTheSavedCloudLevel(CleanupChoice local)
    {
        using var _ = LocalCleanupModels.Use(PlainModel.Profile); // a model without levels on its route
        var saved = CleanupOptions.Standard with { Polish = true, Professional = true, TrustModel = true };
        Assert.Equal(CleanupStyle.Natural, CleanupStyles.Current(local, saved));
        Assert.Equal(CleanupOptions.Standard, local.EffectiveOptions(saved));
        Assert.Equal(CleanupStyle.Professional, CleanupStyles.Current(CleanupChoice.CustomAPI, saved));
        Assert.Equal(saved, CleanupChoice.CustomAPI.EffectiveOptions(saved));
    }
}
