using Murmur.Platform;

namespace Murmur.Platform.Tests;

/// <summary>The mechanics Undo relies on, against real Notepad with synthetic text: select the recorded span through UI Automation, then paste over exactly it.</summary>
[Collection("Browser desktop")]
public sealed class RevertDesktopTests
{
    [InputFact]
    public void SelectingTheSpanAndPastingReplacesExactlyIt()
    {
        using var notepad = new NotepadWindow();
        var target = FocusProbe.LearningTarget.Capture(out _);
        Assert.NotNull(target);
        var paste = new ClipboardPaste();
        Assert.True(paste.Paste("Hello there. ").Pasted);
        Thread.Sleep(700);
        var before = target!.Read();
        Assert.NotNull(before);
        int at = before!.Selection.Location - "Hello there. ".Length;
        Assert.True(at >= 0);

        Assert.True(target.Select(at, 13));
        var selected = target.Read();
        Assert.Equal((at, 13), (selected!.Selection.Location, selected.Selection.Length));
        Assert.Equal(before.Value, selected.Value);

        Assert.True(paste.Paste("hi there.", stillTarget: () => target.Read() is { } f && f.Selection.Length == 13).Pasted);
        Thread.Sleep(700);
        var after = target.Read();
        Assert.Equal(before.Value[..at] + "hi there." + before.Value[(at + 13)..], after!.Value);

        Assert.True(target.Select(after.Value.Length, 0)); // the caret goes back after a failed paste
        Assert.Equal(0, target.Read()!.Selection.Length);
        paste.FlushRestore();
    }
}
