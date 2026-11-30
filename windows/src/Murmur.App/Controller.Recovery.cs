using System.Diagnostics;
using Murmur.Core;
using Murmur.Platform;

namespace Murmur.App;

/// <summary>The changes chip and Undo (app/Controller+Recovery.swift: ModeRecovery, offerModeRecovery, revertToRaw, replaceInserted).</summary>
internal sealed partial class Controller
{
    /// <summary>Where verified inserted text sits, so Undo replaces exactly it (UTF-16 offsets in <see cref="Value"/>, the field's text after the paste).</summary>
    sealed record RecoveryAnchor(FocusProbe.LearningTarget Target, string Value, int Location, int Length);

    /// <summary><paramref name="Mine"/> is the text before cleanup but after dictionary spellings: what Undo puts back.</summary>
    sealed record Recovery(string EntryId, string Mine, string Inserted, int Changes, bool UsedMode, RecoveryAnchor? Anchor, RecoveryStage Stage);

    Recovery? recovery;      // UI thread
    bool reverting;          // UI thread
    volatile bool revertOffered; // read by the hook thread: Ctrl+Win+Z is swallowed only while true

    /// <summary>After the paste is verified (worker thread): the span's place, when the field reads back the pasted text exactly where the caret was.</summary>
    static RecoveryAnchor? AnchorFor(LearningStart? start, string text)
    {
        if (start?.Before is not { } before || text.Length == 0) return null;
        int at = before.Selection.Location;
        for (int i = 0; i < 6; i++)
        {
            if (i > 0) Thread.Sleep(50);
            if (start.Target.Read() is { } after && ModeRecovery.RangeIsIntact(after.Value, at, text.Length, text)) return new(start.Target, after.Value, at, text.Length);
        }
        return null;
    }

    /// <summary>After any insertion that changed the words: the chip with Undo (8 s) and the words before cleanup.</summary>
    void OfferChanges(HistoryEntry saved, string inserted, RecoveryAnchor? anchor)
    {
        var mine = saved.Cleanup?.Input ?? saved.RawText;
        var changes = WordDiff.ChangeCount(mine, inserted.Trim());
        if (changes == 0) return;
        recovery = new Recovery(saved.Id, mine, inserted, changes, saved.WritingModeID is not null, anchor, RecoveryStage.Offer);
        bubble.ShowRecovery(RecoveryStage.Offer, changes, recovery.UsedMode);
        revertOffered = true; // after ShowRecovery: showing it closes the previous chip
    }

    /// <summary>Ctrl+Win+Z and the chip's Undo: puts the words before cleanup back over exactly the inserted text. Anything unreadable or changed since insertion leaves the field alone.</summary>
    void RevertToRaw()
    {
        if (recovery is not { Stage: RecoveryStage.Offer } r || IsBusy || reverting) return;
        reverting = true; revertOffered = false;
        var text = WordDiff.RevertText(r.Mine, r.Inserted);
        Task.Run(() => { try { return ReplaceInserted(r, text); } catch (Exception) { return false; } })
            .ContinueWith(t => ui.TryEnqueue(() => FinishRevert(r, text, t.Result)));
    }

    void FinishRevert(Recovery r, string text, bool replaced)
    {
        reverting = false;
        if (replaced)
        {
            lastText = text;
            try { if (s.History.Entries().FirstOrDefault(e => e.Id == r.EntryId) is { } entry) s.History.Update(entry with { FinalText = text }); } catch (Exception) { }
        }
        TestEvents.Emit("revert", ("status", replaced ? "replaced" : "copy"));
        if (recovery?.EntryId != r.EntryId) return; // the chip went away meanwhile
        recovery = r with { Stage = replaced ? RecoveryStage.Reverted : RecoveryStage.Copy };
        bubble.ShowRecovery(recovery.Stage, r.Changes, r.UsedMode, copyText: text);
    }

    /// <summary>Worker thread. Selects the recorded range and pastes over it, only if the same focused field still holds the verified value;
    /// nothing else is ever touched. Only an exact readback counts as replaced.</summary>
    bool ReplaceInserted(Recovery r, string text)
    {
        if (r.Anchor is not { } a || a.Target.Read() is not { } now || now.Value != a.Value) return false;
        EndLearning(); // the revert is not a correction to learn from
        bool Selected() => a.Target.Read() is { } f && f.Value == a.Value && f.Selection.Location == a.Location && f.Selection.Length == a.Length;
        void Collapse() { var (at, none) = ModeRecovery.CaretAfter(a.Location, a.Length); a.Target.Select(at, none); }
        if (!a.Target.Select(a.Location, a.Length) || !Selected()) { Collapse(); return false; }
        var result = s.Paste.Paste(text, stillTarget: Selected);
        // A failed paste must not leave the dictated span selected, where the next keystroke would delete it.
        if (!result.Pasted) { Collapse(); return false; }
        var expected = a.Value[..a.Location] + text + a.Value[(a.Location + a.Length)..];
        for (int i = 0; i < 20; i++)
        {
            Thread.Sleep(25);
            if (a.Target.Read() is { } after && after.Value == expected) return ModeRecovery.ReplacementCounts(InsertionStatus.Verified);
        }
        return ModeRecovery.ReplacementCounts(InsertionStatus.Unverified);
    }
}
