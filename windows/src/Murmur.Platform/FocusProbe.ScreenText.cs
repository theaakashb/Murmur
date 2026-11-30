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
    const int TextControl = 50020, FocusedCharactersBefore = 600, MaxWalkNodes = 2_000;
    const int StartEndpoint = 0, EndEndpoint = 1, CharacterUnit = 0;
    static readonly TimeSpan WalkBudget = TimeSpan.FromMilliseconds(500);

    /// <summary>
    /// Reads the focused field's selection and the visible text of the foreground window through UI Automation (the Windows counterpart of the Mac's
    /// focusedSelectedText and focusedWindowText). Null when nothing may be read: no focus, a password field (<c>UIA_IsPasswordPropertyId</c>),
    /// Murmur's own window, or focus that moved to another app since <paramref name="expected"/> (the start-of-dictation capture). Call from a worker thread.
    /// </summary>
    public static ScreenText? ReadScreenText(FocusInfo? expected, CancellationToken ct = default)
    {
        if (expected is not { IsPassword: false, IsMurmur: false }) return null;
        try
        {
            if (Automation.Value is not { } uia || uia.GetFocusedElement(out var focused) != 0 || focused is null) return null;
            int pid = Prop<int>(focused, ProcessIdProp);
            if (pid == 0 || pid != expected.ProcessId || pid == Environment.ProcessId || Prop<bool>(focused, IsPasswordProp)) return null;

            var selected = ReadFocusedSelection(focused, ScreenContext.SelectedLimit);
            var window = new StringBuilder(NearCaret(focused, FocusedCharactersBefore));
            var started = Stopwatch.GetTimestamp();
            bool InBudget() => !ct.IsCancellationRequested && Stopwatch.GetElapsedTime(started) < WalkBudget;

            var hwnd = GetForegroundWindow();
            if (hwnd != 0 && GetWindowThreadProcessId(hwnd, out uint owner) != 0 && owner == (uint)pid && window.Length < ScreenContext.WindowLimit
                && uia.ElementFromHandle(hwnd, out var root) == 0 && root is not null && uia.get_ControlViewWalker(out var walker) == 0 && walker is not null)
                WalkVisibleText(uia, walker, root, focused, ProcessName(pid), window, ScreenContext.WindowLimit, InBudget);

            // The user may have moved to a password field while the walk ran: re-check the focus before anything leaves.
            if (uia.GetFocusedElement(out var after) != 0 || after is null || Prop<int>(after, ProcessIdProp) != pid || Prop<bool>(after, IsPasswordProp)) return null;
            return new ScreenText(selected, window.ToString());
        }
        catch (Exception e) when (e is COMException or InvalidCastException or InvalidOperationException) { return null; }
    }

    static string ReadFocusedSelection(IUIAutomationElement element, int limit)
    {
        if (element.GetCurrentPattern(TextPatternId, out var provider) != 0 || provider is not ILearningTextPattern pattern) return "";
        if (pattern.GetSelection(out var ranges) != 0 || ranges is null || ranges.get_Length(out int n) != 0 || n < 1) return "";
        return ranges.GetElement(0, out var range) == 0 && range is not null && range.GetText(limit, out var text) == 0 ? text ?? "" : "";
    }

    /// <summary>Up to <paramref name="characters"/> of the focused field's text ending at the caret (or at the selection's start). A field without a
    /// text pattern gives the start of its value instead; a field with neither gives nothing.</summary>
    static string NearCaret(IUIAutomationElement element, int characters)
    {
        if (element.GetCurrentPattern(TextPatternId, out var provider) == 0 && provider is ILearningTextPattern pattern)
        {
            if (pattern.GetSelection(out var ranges) == 0 && ranges is not null && ranges.get_Length(out int n) == 0 && n >= 1
                && ranges.GetElement(0, out var selection) == 0 && selection is not null && selection.Clone(out var before) == 0 && before is ILearningTextRange tail
                && tail.MoveEndpointByRange(EndEndpoint, selection, StartEndpoint) == 0
                && tail.MoveEndpointByUnit(StartEndpoint, CharacterUnit, -characters, out _) == 0
                && tail.GetText(characters, out var text) == 0)
                return text ?? "";
            // No caret to anchor on: the start of the document.
            if (pattern.get_DocumentRange(out var document) == 0 && document is not null && document.GetText(characters, out var head) == 0) return head ?? "";
            return "";
        }
        return Prop<string>(element, ValueValueProp) is { } value ? value[..Math.Min(value.Length, characters)] : "";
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
            if (Prop<bool>(node, IsPasswordProp) || Prop<bool>(node, IsOffscreenProp)) continue;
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
