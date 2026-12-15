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
            foreach (var anySwitchOn in new[] { false, true })
                Assert.Equal(route == CleanupChoice.CustomAPI && anySwitchOn, ProviderFieldGating.ShowCleanupFields(route, anySwitchOn));
    }

    [Fact]
    public void EverySwitchOffHidesTheCleanupRoute()
    {
        Assert.False(ProviderFieldGating.ShowCleanupRoute(anySwitchOn: false));
        Assert.True(ProviderFieldGating.ShowCleanupRoute(anySwitchOn: true));
    }
}
