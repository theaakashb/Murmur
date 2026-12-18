// Ports app/check_voice_edit_trigger.swift. Key codes are Windows virtual keys; the chord model is EditChord (key code + modifier bits).
using Murmur.Core;

namespace Murmur.Core.Tests;

public class VoiceEditTriggerTests
{
    const int Ctrl = 2, Alt = 4, Win = 8, Relevant = Ctrl | Alt | Win | 1;
    const int E = 0x45, R = 0x52, D = 0x44, Z = 0x5A, V = 0x56, C = 0x43, Space = 0x20, RightAlt = 0xA5;

    [Fact]
    public void SelectionRule()
    {
        Assert.True(EditTrigger.CapturesKey(false, "some words"));
        Assert.False(EditTrigger.CapturesKey(false, null));
        Assert.False(EditTrigger.CapturesKey(false, ""));
        Assert.False(EditTrigger.CapturesKey(false, " \n\t"));
        Assert.False(EditTrigger.CapturesKey(true, "some words"));
    }

    [Fact]
    public void CtrlEKeepsWorkingWithoutASelection()
    {
        var binding = new EditChord(E, Ctrl);
        bool selected = false;
        var capture = new EditShortcutCapture();
        EditKeyAction Press(int key, int mods, bool down, bool repeat = false) =>
            capture.Handle(binding, new(key, mods), Relevant, down, repeat, () => EditTrigger.CapturesKey(false, selected ? "text" : null));

        Assert.Equal(EditKeyAction.Pass, Press(E, Ctrl, true));
        Assert.Equal(EditKeyAction.Pass, Press(E, Ctrl, false));

        selected = true;
        Assert.Equal(EditKeyAction.Press, Press(E, Ctrl, true));
        Assert.Equal(EditKeyAction.Swallow, Press(E, Ctrl, true, repeat: true));
        Assert.Equal(EditKeyAction.Release, Press(E, 0, false)); // released even after Control is let go
        Assert.Equal(EditKeyAction.Pass, Press(E, 0, false));

        Assert.Equal(EditKeyAction.Pass, Press(E, Ctrl | Alt, true));
        Assert.Equal(EditKeyAction.Pass, Press(R, Ctrl, true));

        selected = false;
        Assert.Equal(EditKeyAction.Pass, Press(E, Ctrl, true));
        capture.Reset();
        Assert.Equal(EditKeyAction.Pass, capture.Handle(binding, new(E, Ctrl), Relevant, true, false, () => EditTrigger.CapturesKey(true, "text")));
    }

    static string? Refusal(int key, int mods, EditChord? dictation) => EditShortcut.EditRefusal(new(key, mods), dictation, Relevant,
        c => c.Modifiers == 0 ? "Pick a key with a modifier." : null,
        new Dictionary<EditChord, string> { [new(Z, Ctrl | Win)] = "Undo", [new(V, Ctrl | Win)] = "Paste", [new(C, Ctrl | Win)] = "Copy" });

    // Ports the VoiceEditTrigger checks in app/check_voice_edit_trigger.swift: the setting decodes to same-key (default), Off, or a
    // recorded separate shortcut, and only a separate shortcut binds a recorded key.
    const string SeparateSpec = "custom:69:1"; // Ctrl+E, the stored form Settings records
    static EditChord? Parse(string spec) => spec == SeparateSpec ? new EditChord(E, Ctrl) : null;

    [Fact]
    public void TheSettingDecodesToSameKeyOffOrASeparateShortcut()
    {
        var same = VoiceEditTrigger.Decode(EditTrigger.SameKey, Parse);
        var off = VoiceEditTrigger.Decode(EditTrigger.Off, Parse);
        var separate = VoiceEditTrigger.Decode(SeparateSpec, Parse);
        Assert.Equal((VoiceEditMode.SameKey, (EditChord?)null), (same.Mode, same.SeparateShortcut));
        Assert.True(same.IsOn && same.UsesDictationKey, "same-key: the dictation key edits a selection and otherwise dictates");
        Assert.Equal((VoiceEditMode.Off, (EditChord?)null), (off.Mode, off.SeparateShortcut));
        Assert.False(off.IsOn || off.UsesDictationKey, "off: no key triggers voice edit, the dictation key only dictates");
        Assert.Equal(VoiceEditMode.Separate, separate.Mode);
        Assert.Equal(new EditChord(E, Ctrl), separate.SeparateShortcut);
        Assert.True(separate.IsOn && !separate.UsesDictationKey, "separate: its own key edits, the dictation key only dictates");
        Assert.True(VoiceEditTrigger.Decode("old-or-unknown", Parse).UsesDictationKey && VoiceEditTrigger.Decode("", Parse).UsesDictationKey,
            "an unknown or old value falls back to the default");
    }

    [Fact]
    public void OffAndSameKeyBindNoSeparateKey()
    {
        var chord = new EditChord(E, Ctrl);
        foreach (var stored in new[] { EditTrigger.Off, EditTrigger.SameKey })
        {
            var capture = new EditShortcutCapture();
            // The recorded chord passes through even with a selection, and no voice edit press is seen.
            Assert.Equal(EditKeyAction.Pass, capture.Handle(VoiceEditTrigger.Decode(stored, Parse).SeparateShortcut, chord, Relevant, true, false, () => true));
        }
        // A separate shortcut is captured on a selection: the controller sees one edit press.
        Assert.Equal(EditKeyAction.Press, new EditShortcutCapture().Handle(VoiceEditTrigger.Decode(SeparateSpec, Parse).SeparateShortcut, chord, Relevant, true, false, () => true));
    }

    [Fact]
    public void WhichKeysCanBeTheSeparateShortcut()
    {
        var dictation = new EditChord(D, Ctrl | Alt);
        Assert.Null(Refusal(E, Ctrl, dictation));
        Assert.NotNull(Refusal(D, Ctrl | Alt, dictation));
        Assert.NotNull(Refusal(Space, Ctrl | Alt, new EditChord(Space, Ctrl | Alt)));
        Assert.NotNull(Refusal(Z, Ctrl | Win, dictation));
        Assert.True(Refusal(V, Ctrl | Win, dictation) is not null && Refusal(C, Ctrl | Win, dictation) is not null);
        Assert.True(Refusal(RightAlt, 0, dictation) is not null && Refusal(E, 0, dictation) is not null);
    }

    [Fact]
    public void DictationShortcutCannotCollideWithVoiceEdit()
    {
        var edit = new EditChord(E, Ctrl);
        Assert.NotNull(VoiceEditSettings.VoiceEditConflict(SeparateSpec, edit, Parse, Relevant));
        Assert.Null(VoiceEditSettings.VoiceEditConflict(SeparateSpec, new(R, Ctrl), Parse, Relevant)); // another key is no conflict
        Assert.Null(VoiceEditSettings.VoiceEditConflict(EditTrigger.SameKey, edit, _ => edit, Relevant));
        Assert.Null(VoiceEditSettings.VoiceEditConflict(EditTrigger.Off, edit, _ => edit, Relevant)); // with Off, no key conflicts with voice edit
    }
}
