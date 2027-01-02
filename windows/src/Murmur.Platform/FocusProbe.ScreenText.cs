using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using Murmur.Core;

namespace Murmur.Platform;

/// <summary>What the focused window shows, for screen context. Selected is the focused field's selection; Window is the text just before the caret
/// followed by the window's other visible text. Neither is stored or logged: the app hands them to <see cref="ScreenContext.Make"/> and drops them.</summary>
public sealed record ScreenText(string Selected, string Window);

public static partial class FocusProbe
{
    const int TextControl = 50020, FocusedCharactersBefore = 600, FocusedCharactersAfter = 400, MaxWalkNodes = 2_000;
    const int StartEndpoint = 0, EndEndpoint = 1, CharacterUnit = 0;
    static readonly TimeSpan WalkBudget = TimeSpan.FromMilliseconds(500);

    /// <summary>
    /// Reads the focused field's selection and the visible text of the foreground window through UI Automation (the Windows counterpart of the Mac's
    /// focusedSelectedText and focusedWindowText). Null when nothing may be read: no focus, a password field (<c>UIA_IsPasswordPropertyId</c>) or no answer whether it is one,
    /// Murmur's own window, or focus that moved to another app since <paramref name="expected"/> (the start-of-dictation capture). Call from a worker thread.
    /// </summary>
    public static ScreenText? ReadScreenText(FocusInfo? expected, CancellationToken ct = default)
    {
        if (expected is not { IsPassword: false, IsMurmur: false }) return null;
        try
        {
            if (Automation.Value is not { } uia || uia.GetFocusedElement(out var focused) != 0 || focused is null) return null;
            return ReadScreenText(uia, focused, expected, GetForegroundWindow(), () => uia.GetFocusedElement(out var now) == 0 ? now : null, ct);
        }
        catch (Exception e) when (e is COMException or InvalidCastException or InvalidOperationException) { return null; }
    }

    /// <summary>The read itself, on a given focused element and its window. <paramref name="currentFocus"/> answers where the focus is now, for the check after the walk.</summary>
    static ScreenText? ReadScreenText(IUIAutomation uia, IUIAutomationElement focused, FocusInfo expected, nint window,
        Func<IUIAutomationElement?> currentFocus, CancellationToken ct)
    {
        try
        {
            int pid = Prop<int>(focused, ProcessIdProp);
            if (pid == 0 || pid != expected.ProcessId || pid == Environment.ProcessId || IsPassword(focused) != false) return null;

            var (selected, near) = ReadField(focused);
            var text = new StringBuilder(near);
            var started = Stopwatch.GetTimestamp();
            bool InBudget() => !ct.IsCancellationRequested && Stopwatch.GetElapsedTime(started) < WalkBudget;

            if (window != 0 && GetWindowThreadProcessId(window, out uint owner) != 0 && owner == (uint)pid && text.Length < ScreenContext.WindowLimit
                && uia.ElementFromHandle(window, out var root) == 0 && root is not null && uia.get_ControlViewWalker(out var walker) == 0 && walker is not null)
                WalkVisibleText(uia, walker, root, focused, ProcessName(pid), text, ScreenContext.WindowLimit, InBudget);

            // The user may have moved to a password field while the walk ran: re-check the focus before anything leaves.
            if (currentFocus() is not { } after || Prop<int>(after, ProcessIdProp) != pid || IsPassword(after) != false) return null;
            return new ScreenText(selected, text.ToString());
        }
        catch (Exception e) when (e is COMException or InvalidCastException or InvalidOperationException) { return null; }
    }

    /// <summary>The focused field's selection and its text around the caret. With a text pattern: the selection range and the ranges either side of it.
    /// Without one (classic Win32 edit controls): the value, with the selection from EM_GETSEL; a field with neither gives its value's start, or nothing.</summary>
    static (string Selected, string Near) ReadField(IUIAutomationElement element)
    {
        if (element.GetCurrentPattern(TextPatternId, out var provider) == 0 && provider is ILearningTextPattern pattern)
        {
            if (pattern.GetSelection(out var ranges) == 0 && ranges is not null && ranges.get_Length(out int n) == 0 && n >= 1
                && ranges.GetElement(0, out var selection) == 0 && selection is not null)
            {
                // Chromium's ranges run on into the page around a field: keep both ends inside the field's own document range.
                pattern.get_DocumentRange(out var field);
                var picked = selection.GetText(ScreenContext.SelectedLimit, out var chosen) == 0 ? chosen ?? "" : "";
                return (picked, Around(selection, field, FocusedCharactersBefore, backwards: true) + Around(selection, field, FocusedCharactersAfter, backwards: false));
            }
            // No caret to anchor on: the start of the document.
            return ("", pattern.get_DocumentRange(out var document) == 0 && document is not null && document.GetText(FocusedCharactersBefore, out var head) == 0 ? head ?? "" : "");
        }
        var value = Prop<string>(element, ValueValueProp) ?? "";
        if (EditSelection(element, value.Length) is var (start, end))
            return (value[start..Math.Min(end, start + ScreenContext.SelectedLimit)],
                value[Math.Max(0, start - FocusedCharactersBefore)..start] + value[end..Math.Min(value.Length, end + FocusedCharactersAfter)]);
        return ("", value[..Math.Min(value.Length, FocusedCharactersBefore)]);
    }

    const uint EmGetSel = 0xB0, SmtoAbortIfHung = 2;
    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW")] static extern nint SendMessageTimeout(nint hwnd, uint msg, nint wParam, nint lParam, uint flags, uint timeoutMs, out nint result);

    /// <summary>A classic Edit or RichEdit control's selection (UI Automation exposes none without a text pattern). Cheap, bounded, and null for anything else
    /// or for a value past what EM_GETSEL's two 16-bit halves can report.</summary>
    static (int Start, int End)? EditSelection(IUIAutomationElement element, int valueLength)
    {
        int hwnd = Prop<int>(element, NativeWindowHandleProp);
        if (valueLength > 0xFFFF || hwnd == 0 || Prop<string>(element, ClassNameProp) is not { } cls
            || !cls.Contains("EDIT", StringComparison.OrdinalIgnoreCase) // Edit, RICHEDIT50W, WindowsForms10.EDIT.app.…
            || SendMessageTimeout(hwnd, EmGetSel, 0, 0, SmtoAbortIfHung, 200, out var packed) == 0) return null;
        int start = (int)(packed & 0xFFFF), end = (int)((packed >> 16) & 0xFFFF);
        return start <= end && end <= valueLength ? (start, end) : null;
    }

    /// <summary>Up to <paramref name="characters"/> right before the selection (<paramref name="backwards"/>) or right after it, never beyond <paramref name="field"/>.</summary>
    static string Around(IUIAutomationTextRange selection, IUIAutomationTextRange? field, int characters, bool backwards)
    {
        if (selection.Clone(out var copy) != 0 || copy is not ILearningTextRange range) return "";
        // Collapse the clone onto the selection's near edge, then grow its other end away from the selection.
        int collapse = backwards ? EndEndpoint : StartEndpoint, grow = backwards ? StartEndpoint : EndEndpoint;
        if (range.MoveEndpointByRange(collapse, selection, backwards ? StartEndpoint : EndEndpoint) != 0
            || range.MoveEndpointByUnit(grow, CharacterUnit, backwards ? -characters : characters, out _) != 0) return "";
        if (field is not null && range.CompareEndpoints(grow, field, grow, out int outside) == 0 && (backwards ? outside < 0 : outside > 0)
            && range.MoveEndpointByRange(grow, field, grow) != 0) return "";
        return range.GetText(characters, out var text) == 0 ? text ?? "" : "";
    }

    /// <summary>Depth-first, in reading order, over Text and Edit nodes: a node's name (Text) or value (Edit). Password fields, off-screen subtrees,
    /// a browser's address bar and the focused field itself (read above) are skipped. Bounded by node count and time so a large page cannot stall a dictation.</summary>
    static void WalkVisibleText(IUIAutomation uia, IUIAutomationTreeWalker walker, IUIAutomationElement root, IUIAutomationElement focused,
        string processName, StringBuilder into, int limit, Func<bool> inBudget)
    {
        var browser = BrowserPage.Supported(processName);
        var stack = new Stack<IUIAutomationElement>();
        stack.Push(root);
        for (int seen = 0; stack.TryPop(out var node) && seen < MaxWalkNodes && into.Length < limit && inBudget(); seen++)
        {
            // Siblings are pushed lazily: this node's next sibling goes back first so it is visited after the children.
            if (walker.GetNextSiblingElement(node, out var sibling) == 0 && sibling is not null && !ReferenceEquals(node, root)) stack.Push(sibling);
            if (IsPassword(node) != false || Prop<bool>(node, IsOffscreenProp)) continue;
            int type = Prop<int>(node, ControlTypeProp);
            string? text = null;
            if (type == TextControl) text = Prop<string>(node, NameProp);
            else if (type == EditControl && !(browser is { } family && IsAddressBar(node, family)) && !(uia.CompareElements(node, focused, out int same) == 0 && same != 0))
                text = Prop<string>(node, ValueValueProp);
            if (!string.IsNullOrWhiteSpace(text)) into.Append(into.Length == 0 ? "" : "\n").Append(text);
            if (walker.GetFirstChildElement(node, out var child) == 0 && child is not null) stack.Push(child);
        }
        if (into.Length > limit) into.Length = limit;
    }
}
