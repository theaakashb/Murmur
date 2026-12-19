// Ports the cleanup-surface source checks in app/check_app_services.swift (checkSettingsSearch): users choose only a cleanup style, so no
// Windows settings page, mode editor, guide page or search result offers the five cleanup switches or a Local rules route, and dictation
// start preloads the Local model only through DictationStyle.PreloadsModel. Checked from the sources, so it runs on every CI host.
namespace Murmur.Core.Tests;

public class CleanupSurfacesTests
{
    static readonly string AppDir = Path.Combine(ModelTestSupport.RepoRoot(), "windows", "src", "Murmur.App");
    static string Source(string file) => File.ReadAllText(Path.Combine(AppDir, file));

    static readonly string[] Switches = ["Remove filler words", "Apply spoken corrections", "Format spoken lists", "Fix punctuation and capitalization", "Spoken commands and numbers"];

    [Fact]
    public void NoSurfaceShowsACleanupSwitchOrALocalRulesRoute()
    {
        var surfaces = string.Concat(new[] { "SettingsView.cs", "SettingsView.Writing.cs", "WelcomeWindow.cs", "HomeView.cs", "MainWindow.Search.cs", "Controller.Setup.cs" }.Select(Source));
        foreach (var title in Switches) Assert.DoesNotContain(title, surfaces);
        Assert.DoesNotContain("Prefs.CleanupFillers", surfaces); // a style writes every flag (CleanupStyles.Save), never one switch
        Assert.DoesNotContain("CleanupChoice.LocalRules", surfaces);
        Assert.DoesNotContain("\"Local rules\")", surfaces); // no route picker entry
    }

    [Fact]
    public void DictationStartPreloadsOnlyWhenTheDictationCanUseIt()
    {
        var controller = Source("Controller.cs");
        Assert.Contains("DictationStyle.PreloadsModel(", controller);
        Assert.DoesNotContain("(plan.Cleaner as LocalModelCleanupProvider)?.Prewarm()", controller);
        Assert.Contains("RoutePlan.ForDictation(", controller);
    }
}
