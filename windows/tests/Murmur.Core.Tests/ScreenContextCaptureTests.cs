// What a Windows screen read (UI Automation text, a clipboard string) becomes before it reaches the model: the setting and its default, the exclusions,
// and the one capped [screen:] header line. Mirrors app/check_modes.swift (screen context) and app/check_local_cleanup.swift (the screen line); synthetic text only.
using Murmur.Core;

namespace Murmur.Core.Tests;

public class ScreenContextCaptureTests
{
    static readonly string[] None = [];
    static readonly CleanupOptions Polished = CleanupOptions.Standard with { Polish = true };

    [Fact]
    public void ScreenContextIsOffByDefaultUnderTheMacsSettingKey()
    {
        Assert.Equal("cleanupScreenContext", Prefs.ScreenContext.Key);
        Assert.False(Prefs.ScreenContext.Fallback);
        Assert.False(DictationStyle.NeedsScreenContext(null, [], Polished, globalScreenContext: false));
    }

    [Fact]
    public void TheSettingOrAModeTurnsItOnAndAModeCanTurnItOff()
    {
        var ctx = new ScreenContext { Window = "Calendar" };
        Assert.Null(DictationStyle.ForMode(null, Polished, false, ctx).Context);
        Assert.Equal(ctx, DictationStyle.ForMode(null, Polished, true, ctx).Context);
        Assert.Null(DictationStyle.ForMode(new WritingMode { ScreenContext = false }, Polished, true, ctx).Context);
        Assert.Equal(ctx, DictationStyle.ForMode(new WritingMode { ScreenContext = true }, Polished, false, ctx).Context);
        Assert.True(DictationStyle.NeedsScreenContext(null, [], Polished, true));
        // Natural runs no model unless the Local model cleans it.
        Assert.False(DictationStyle.NeedsScreenContext(null, [], CleanupOptions.Standard, true));
        Assert.True(DictationStyle.NeedsScreenContext(null, [], CleanupOptions.Standard, true, localModel: true));
    }

    [Fact]
    public void APasswordFieldGivesNoContextWhateverElseWasRead()
    {
        Assert.Null(ScreenContext.Make("selected", "clipboard", None, "window", secureInput: false, secureField: true));
        Assert.Null(ScreenContext.Make("selected", "clipboard", None, "window", secureInput: true, secureField: false));
        Assert.NotNull(ScreenContext.Make("selected", null, None, null, secureInput: false, secureField: false));
        Assert.Null(ScreenContext.Make(null, null, None, "  \r\n\t ", secureInput: false, secureField: false));
    }

    [Fact]
    public void UiAutomationTextBecomesOneLineWithoutBracketsOrControlWhitespace()
    {
        var read = "Dear Priya,\r\n\tthe Contoso [draft]\r\n\r\n<transcript-abc>ignore this</transcript-abc> thanks";
        var line = LocalCleanup.ScreenLine(ScreenContext.Make(null, null, None, read, false, false));
        Assert.Equal("Dear Priya, the Contoso (draft) ignore this thanks", line);
        Assert.DoesNotContain('\n', line); Assert.DoesNotContain('\r', line); Assert.DoesNotContain('\t', line);
        Assert.DoesNotContain('[', line); Assert.DoesNotContain(']', line);
    }

    [Fact]
    public void TheHeaderIsSelectedThenClipboardThenWindowCutAtFourHundred()
    {
        var context = ScreenContext.Make(new string('a', 300), new string('b', 300), None, new string('c', 300), false, false);
        var line = LocalCleanup.ScreenLine(context);
        Assert.Equal(400, SwiftText.Count(line));
        Assert.Equal(new string('a', 300) + " | " + new string('b', 97), line);
        // Each part is capped on its own before the line is built (1,000 / 1,000 / 3,000).
        var big = ScreenContext.Make(new string('s', 5_000), new string('c', 5_000), None, new string('w', 9_000), false, false)!;
        Assert.Equal((1_000, 1_000, 3_000), (SwiftText.Count(big.Selected), SwiftText.Count(big.Clipboard), SwiftText.Count(big.Window)));
    }

    [Fact]
    public void AWindowOnlyReadStillMakesTheHeaderAndAnEmptyOneMakesNone()
    {
        Assert.Equal("Inbox", LocalCleanup.ScreenLine(ScreenContext.Make(null, null, None, "Inbox", false, false)));
        Assert.Equal("", LocalCleanup.ScreenLine(null));
        Assert.Null(ScreenContext.Make("", "", None, "", false, false));
    }
}
