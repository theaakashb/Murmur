// What the guide will download on this route, and how big it is: from the real manifest sizes, never a typed-in figure.
namespace Murmur.Core;

public static class GuideDownloads
{
    /// <summary>Total bytes still to fetch: the speech model unless it is cloud-only or already here, plus the cleanup model only on a route that runs on it
    /// (<see cref="WelcomeGuide.DownloadsCleanupModel"/>) and only if it is not already here. Zero means nothing to download.</summary>
    public static long Pending(CleanupChoice cleanupRoute, bool english, bool speechNeeded, bool speechPresent, long speechBytes, bool cleanupPresent, long cleanupBytes) =>
        (speechNeeded && !speechPresent ? speechBytes : 0) + (WelcomeGuide.DownloadsCleanupModel(cleanupRoute, english) && !cleanupPresent ? cleanupBytes : 0);
}
