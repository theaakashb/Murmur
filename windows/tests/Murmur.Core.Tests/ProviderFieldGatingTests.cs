using Murmur.Core;

namespace Murmur.Core.Tests;

public class ProviderFieldGatingTests
{
    [Theory]
    [InlineData(TranscriptionRoute.Local, false)]
    [InlineData(TranscriptionRoute.Cloud, true)]
    public void TranscriptionFieldsShowOnlyForTheCustomProviderRoute(TranscriptionRoute route, bool shown) =>
        Assert.Equal(shown, ProviderFieldGating.ShowTranscriptionFields(route));

    [Fact]
    public void CleanupFieldsShowOnlyForCustomApiAndNeverWhileEverySwitchIsOff()
    {
        foreach (var route in Enum.GetValues<CleanupChoice>())
            foreach (var usesRoute in new[] { false, true })
                Assert.Equal(route == CleanupChoice.CustomAPI && usesRoute, ProviderFieldGating.ShowCleanupFields(route, usesRoute));
    }

    [Fact]
    public void TidyHidesTheCleanupRoute()
    {
        Assert.False(ProviderFieldGating.ShowCleanupRoute(usesRoute: CleanupStyle.Tidy.Options().UsesRoute));
        Assert.True(ProviderFieldGating.ShowCleanupRoute(usesRoute: CleanupStyle.Natural.Options().UsesRoute));
    }
}
