using Murmur.Platform;

namespace Murmur.Platform.Tests;

public sealed class RevertChordTests
{
    static KeyEvent Z(KeyModifiers modifiers, bool down = true) => new('Z', 0x2C, down, false, false, 0, 0, modifiers);

    [Fact]
    public void OnlyCtrlWinZMatches()
    {
        Assert.True(Chord.Revert.Matches(Z(KeyModifiers.Ctrl | KeyModifiers.Win)));
        Assert.False(Chord.Revert.Matches(Z(KeyModifiers.Ctrl)), "plain Ctrl+Z (undo) is never taken");
        Assert.False(Chord.Revert.Matches(Z(KeyModifiers.Ctrl | KeyModifiers.Win | KeyModifiers.Shift)), "Ctrl+Shift+Win+Z is another chord");
        Assert.False(Chord.Revert.Matches(Z(KeyModifiers.Ctrl | KeyModifiers.Alt)), "Ctrl+Alt+Z is AltGr+Z");
    }
}
