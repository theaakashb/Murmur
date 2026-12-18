namespace Murmur.Core;

/// <summary>Which model finished downloading.</summary>
public enum ModelNoticeKind { Speech, Cleanup }

/// <summary>Where a click on a model notification goes: the Welcome window or Home after a download, the model's Settings row after an app update.</summary>
public enum ModelNoticeTarget { Welcome, Home, Models }

/// <summary>What to do with a ready notice now that a model finished: show it, hold it while the welcome guide is on screen, or stay silent.</summary>
public enum NoticeAction { Ignore, Post, Deferred }

/// <summary>A finished download's ready notice, waiting to be shown.</summary>
public sealed record ModelNotice(ModelNoticeKind Kind, string ModelName, string Shortcut);

/// <summary>The words and the decisions of the Welcome model steps and the download-complete notification, in one place so the copy is easy to change.
/// Windows only: the Mac has no download notification, and its Speech model step is a "Download…" button plus the size line (app/WelcomeGuideView.swift:25, :192-196).</summary>
public static class OnboardingText
{
    // ---- the download-complete notification (a mock-up pending the user's approval) ----
    public const string NoticeTitle = "Murmur is ready";
    public const string NoticeButton = "Open Murmur";

    public static string NoticeBody(ModelNoticeKind kind, string modelName, string shortcut) => kind == ModelNoticeKind.Speech
        ? $"{modelName} finished downloading. Hold {shortcut} to start dictating."
        : $"{modelName} finished downloading. Cleanup is on.";

    /// <summary>A notice shows only after a finished download (a failed or cancelled one carries an error), and only while the user
    /// is not looking at a Murmur window. While the welcome guide is on screen it is held and shown when the guide leaves the
    /// screen: the guide sends people to other apps and already shows model readiness, so a toast there would land mid-onboarding.
    /// The guide being on screen, not whether it was finished, is the gate.</summary>
    public static NoticeAction NoticeActionFor(ModelDownloadError? error, bool murmurIsForeground, bool guideShowing)
    {
        if (error is not null || murmurIsForeground) return NoticeAction.Ignore;
        return guideShowing ? NoticeAction.Deferred : NoticeAction.Post;
    }

    /// <summary>The Welcome window if it is open, else Home.</summary>
    public static ModelNoticeTarget NoticeTarget(bool welcomeOpen) => welcomeOpen ? ModelNoticeTarget.Welcome : ModelNoticeTarget.Home;

    // ---- the model update notice (app/ModelReady.swift updateTitle/updateBody, app/Controller+Models.swift announceModelUpdates) ----
    public const string UpdateTitle = "Model update available";
    public const string UpdateButton = "Open Settings";

    /// <summary>After an app update that pins new models the user had installed: they must download them again.</summary>
    public static string UpdateBody(IReadOnlyList<string> models)
    {
        var names = models.Count < 3 ? string.Join(" and ", models) : string.Join(", ", models.Take(models.Count - 1)) + " and " + models[^1];
        return $"This version of Murmur uses a new {names}. Click to download it in Settings.";
    }

    /// <summary>Once per app build: only when the old model is still on disk, the pinned one is not installed and the model is the chosen route.</summary>
    public static bool AnnouncesUpdate(bool oldModelOnDisk, bool newModelReady, bool chosen, string build, string noticedBuild) =>
        oldModelOnDisk && !newModelReady && chosen && build != noticedBuild;
}

/// <summary>Holds ready notices that finish while the welcome guide is on screen and releases them when the guide closes or
/// minimizes (the Mac's ModelReady.NoticeGate, without permissions: Windows has no notification ask). A notice that finishes
/// after Finish Later, with the guide closed but unfinished, is not held and posts at once.</summary>
public sealed class NoticeGate
{
    readonly List<ModelNotice> pending = [];
    public IReadOnlyList<ModelNotice> Pending => pending;

    /// <summary>Records a finished download and says what to do now.</summary>
    public NoticeAction Arrive(ModelNotice notice, ModelDownloadError? error, bool murmurIsForeground, bool guideShowing)
    {
        var action = OnboardingText.NoticeActionFor(error, murmurIsForeground, guideShowing);
        if (action == NoticeAction.Deferred) pending.Add(notice);
        return action;
    }

    /// <summary>After the guide leaves the screen: every notice that waited shows now. The user may be looking at Murmur at that
    /// moment, so the guide is the only gate.</summary>
    public IReadOnlyList<ModelNotice> GuideClosed()
    {
        var waiting = pending.ToArray();
        pending.Clear();
        return waiting;
    }
}
