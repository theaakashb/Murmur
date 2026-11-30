using Murmur.Core;

namespace Murmur.Core.Tests;

/// <summary>Ports of the Undo preconditions in app/check_controller.swift (recoveryRangeIsIntact, replacementCounts, caretAfter).</summary>
public sealed class ModeRecoveryTests
{
    [Fact]
    public void TheSpanIsReplacedOnlyWhileItIsExactlyWhereItWasInserted()
    {
        Assert.True(ModeRecovery.RangeIsIntact("abc Hello def", 4, 5, "Hello"));
        Assert.False(ModeRecovery.RangeIsIntact("abc Hellp def", 4, 5, "Hello")); // an edited span
        Assert.False(ModeRecovery.RangeIsIntact("abc", 4, 5, "Hello"));          // a shortened field
        Assert.False(ModeRecovery.RangeIsIntact("abc Hello def", -1, 5, "Hello"));
        Assert.False(ModeRecovery.RangeIsIntact("abc Hello def", 4, 4, "Hello"));  // the length is the inserted text's
    }

    [Fact]
    public void OnlyAVerifiedPasteCountsAsReplaced()
    {
        Assert.True(ModeRecovery.ReplacementCounts(InsertionStatus.Verified));
        Assert.False(ModeRecovery.ReplacementCounts(InsertionStatus.Unverified));
        Assert.False(ModeRecovery.ReplacementCounts(InsertionStatus.Failed));
    }

    [Fact]
    public void AFailedPasteLeavesNoSelectedSpan() => Assert.Equal((9, 0), ModeRecovery.CaretAfter(4, 5));
}
