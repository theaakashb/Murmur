// Port of the pure parts of app/Controller+Recovery.swift: the changes chip's stages and the checks that keep "Undo" from touching anything it should not.
namespace Murmur.Core;

/// <summary>The chip's stage: the offer ("N changes" and Undo), the copy fallback ("Copy original"), or the result ("Undone").</summary>
public enum RecoveryStage { Offer, Copy, Reverted }

public static class ModeRecovery
{
    /// <summary>The field is replaced only when it still holds the inserted text at the recorded range (UTF-16 offsets, as the Mac's NSRange).</summary>
    public static bool RangeIsIntact(string value, int location, int length, string inserted) =>
        location >= 0 && length == inserted.Length && location + length <= value.Length && string.CompareOrdinal(value, location, inserted, 0, length) == 0;

    /// <summary>Only a verified paste counts as replaced.</summary>
    public static bool ReplacementCounts(InsertionStatus status) => status == InsertionStatus.Verified;

    /// <summary>An empty selection at the end of the span: nothing selected for the next keystroke to delete.</summary>
    public static (int Location, int Length) CaretAfter(int location, int length) => (location + length, 0);
}
