using System.Text;
using Murmur.Core;
using Murmur.Platform;
using Xunit.Abstractions;

namespace Murmur.Platform.Tests;

/// <summary>Screen context reads against real windows (synthetic text only) and the clipboard's private-item rules. Needs the interactive desktop.</summary>
[Collection("Browser desktop")]
public sealed class ScreenTextTests(ITestOutputHelper output)
{
    static string Field(string initial, string setup = "") =>
        $"$t = New-Object Windows.Forms.TextBox; $t.Multiline = $true; $t.Text = '{initial}'; $t.Dock = 'Fill'; $f.Controls.Add($t); $f.Add_Shown({{ $t.Focus(); {setup} }})";

    [InputFact]
    public void ThePasswordFlagBlocksTheReadEvenIfTheStartCaptureSaidOtherwise()
    {
        using var window = LearningTests.ScriptWindow.Open(
            "$t = New-Object Windows.Forms.TextBox; $t.UseSystemPasswordChar = $true; $t.Text = 'synthetic-secret-123'; $t.Dock = 'Top'; $f.Controls.Add($t); $f.Add_Shown({ $t.Focus() })");
        var focus = FocusProbe.Capture(readText: false);
        Assert.True(focus is { IsPassword: true });
        Assert.Null(FocusProbe.ReadScreenText(focus));
        // The field may have been something else when the dictation began: the read checks the focus it actually reads.
        Assert.Null(FocusProbe.ReadScreenText(focus! with { IsPassword = false }));
    }

    [InputFact]
    public void AFieldGivesItsSelectionAndTheTextBeforeTheCaret()
    {
        using var window = LearningTests.ScriptWindow.Open(Field("Meet Priya Raman at Contoso"));
        // A WinForms text box is a classic Edit control: no text pattern, so the read takes its value and EM_GETSEL. Select "Priya Raman" (5..16) with EM_SETSEL.
        var start = FocusProbe.Capture(readText: false);
        Assert.NotNull(start);
        Assert.NotEqual(0, start!.WindowHandle);
        SendMessage(start.WindowHandle, 0xB1, 5, 16);
        FocusInfo? focus = null; ScreenText? read = null;
        for (int i = 0; i < 20 && read is not { Selected.Length: > 0 }; i++)
        {
            Thread.Sleep(100);
            focus = FocusProbe.Capture(readText: false);
            read = FocusProbe.ReadScreenText(focus);
        }
        output.WriteLine($"controlType={focus?.ControlType} selected={read?.Selected.Length} window={read?.Window.Length}");
        Assert.NotNull(read);
        Assert.Equal("Priya Raman", read!.Selected);
        Assert.StartsWith("Meet ", read.Window);
        Assert.Contains(" at Contoso", read.Window);
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern nint SendMessage(nint hwnd, uint msg, nint wParam, nint lParam);

    [InputFact]
    public void OtherAppsAndMurmurItselfAreNotRead()
    {
        using var window = LearningTests.ScriptWindow.Open(Field("synthetic note"));
        var focus = FocusProbe.Capture(readText: false)!;
        Assert.NotNull(FocusProbe.ReadScreenText(focus));
        Assert.Null(FocusProbe.ReadScreenText(focus with { IsMurmur = true }));
        Assert.Null(FocusProbe.ReadScreenText(focus with { ProcessId = focus.ProcessId + 4 }));
        Assert.Null(FocusProbe.ReadScreenText(null));
    }

    // ---- the clipboard part

    static byte[] Text(string s) => Encoding.Unicode.GetBytes(s + "\0");
    static readonly byte[] Zero = new byte[4], One = [1, 0, 0, 0];

    [SessionFact]
    public void PlainClipboardTextIsReadAndCapped()
    {
        ClipboardPaste.SetFormats((13, Text("synthetic copied words")));
        Assert.Equal("synthetic copied words", ClipboardPaste.ReadTextForContext());
        ClipboardPaste.SetFormats((13, Text(new string('x', 6_000))));
        Assert.Equal(4_000, ClipboardPaste.ReadTextForContext()!.Length);
        ClipboardPaste.SetFormats((13, Text("history on")), (ClipboardPaste.History, One), (ClipboardPaste.Cloud, One));
        Assert.Equal("history on", ClipboardPaste.ReadTextForContext());
    }

    [SessionFact]
    public void PrivateClipboardItemsAreNeverRead()
    {
        ClipboardPaste.SetFormats((13, Text("synthetic-password")), (ClipboardPaste.Exclude, Zero));
        Assert.Null(ClipboardPaste.ReadTextForContext());
        ClipboardPaste.SetFormats((13, Text("synthetic-password")), (ClipboardPaste.History, Zero));
        Assert.Null(ClipboardPaste.ReadTextForContext());
        ClipboardPaste.SetFormats((13, Text("synthetic-password")), (ClipboardPaste.Cloud, Zero));
        Assert.Null(ClipboardPaste.ReadTextForContext());
        ClipboardPaste.SetFormats((13, Text("staged dictation")), (ClipboardPaste.Owner, Text("token")));
        Assert.Null(ClipboardPaste.ReadTextForContext());
        ClipboardPaste.SetFormats((ClipboardPaste.History, One));
        Assert.Null(ClipboardPaste.ReadTextForContext());
    }
}
