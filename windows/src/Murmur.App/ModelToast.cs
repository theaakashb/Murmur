using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;
using Microsoft.UI.Dispatching;
using Murmur.Core;

namespace Murmur.App;

/// <summary>The "Murmur is ready" Windows notification after a model download, and the "Model update available" one after an app update (Windows only; wording and decisions are Murmur.Core's OnboardingText).
/// The app is unpackaged: Register() gives it a notification identity (registry entries under HKCU) and a COM activator, so a click while Murmur runs arrives as
/// NotificationInvoked. A click after Murmur quit starts a new process; the single-instance mutex in App.Launch ends any second process before it registers.</summary>
internal sealed class ModelToast
{
    readonly DispatcherQueue queue;
    readonly Action<ModelNoticeTarget> open;
    readonly Func<bool> welcomeOpen;
    readonly Func<bool> guideShowing;
    readonly NoticeGate gate = new();
    bool registered;

    internal ModelToast(DispatcherQueue queue, Func<bool> welcomeOpen, Func<bool> guideShowing, Action<ModelNoticeTarget> open)
    {
        this.queue = queue; this.welcomeOpen = welcomeOpen; this.guideShowing = guideShowing; this.open = open;
    }

    /// <summary>Registers for notifications. The click's target when this process was itself started by a notification click (Murmur was not running), else null.</summary>
    internal ModelNoticeTarget? Start()
    {
        try
        {
            AppNotificationManager.Default.NotificationInvoked += (_, e) => queue.TryEnqueue(() => open(Target(e.Arguments)));
            AppNotificationManager.Default.Register();
            registered = true;
            var activation = Microsoft.Windows.AppLifecycle.AppInstance.GetCurrent().GetActivatedEventArgs();
            return activation.Kind == Microsoft.Windows.AppLifecycle.ExtendedActivationKind.AppNotification
                ? Target((activation.Data as AppNotificationActivatedEventArgs)?.Arguments) : null;
        }
        catch (Exception e) { CrashLog.Write(e); return null; }
    }

    ModelNoticeTarget Target(IDictionary<string, string>? arguments) =>
        arguments?.TryGetValue("action", out var action) == true && action == "models" ? ModelNoticeTarget.Models : OnboardingText.NoticeTarget(welcomeOpen());

    /// <summary>After an app update that pins a new model the user had installed (OnboardingText.AnnouncesUpdate): a click opens the model's Settings row.</summary>
    internal void Update(IReadOnlyList<string> models)
    {
        if (!registered) return;
        try
        {
            var logo = new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "murmur-logo.png"));
            var notification = new AppNotificationBuilder()
                .AddArgument("action", "models")
                .AddText(OnboardingText.UpdateTitle)
                .AddText(OnboardingText.UpdateBody(models))
                .SetAppLogoOverride(logo, AppNotificationImageCrop.Default)
                .AddButton(new AppNotificationButton(OnboardingText.UpdateButton).AddArgument("action", "models"))
                .BuildNotification();
            AppNotificationManager.Default.Show(notification);
            TestEvents.Emit("model-update-notice", ("models", models.Count));
        }
        catch (Exception e) { CrashLog.Write(e); }
    }

    /// <summary>Called for every finished download; shows nothing unless OnboardingText says so. A notice that finishes while
    /// the welcome guide is on screen is held and shown by <see cref="GuideClosed"/>.</summary>
    internal void Finished(ModelNoticeKind kind, string modelName, ModelDownloadError? error, string shortcut)
    {
        if (!registered) return;
        var notice = new ModelNotice(kind, modelName, shortcut);
        if (gate.Arrive(notice, error, Native.ForegroundIsThisProcess(), guideShowing()) == NoticeAction.Post) Show(notice);
    }

    /// <summary>The welcome guide left the screen (closed or minimized): show the notices it held back.</summary>
    internal void GuideClosed()
    {
        if (!registered) return;
        foreach (var notice in gate.GuideClosed()) Show(notice);
    }

    void Show(ModelNotice notice)
    {
        try
        {
            var logo = new Uri(Path.Combine(AppContext.BaseDirectory, "Assets", "murmur-logo.png"));
            var notification = new AppNotificationBuilder()
                .AddArgument("action", "open")
                .AddText(OnboardingText.NoticeTitle)
                .AddText(OnboardingText.NoticeBody(notice.Kind, notice.ModelName, notice.Shortcut))
                .SetAppLogoOverride(logo, AppNotificationImageCrop.Default)
                .AddButton(new AppNotificationButton(OnboardingText.NoticeButton).AddArgument("action", "open"))
                .BuildNotification();
            AppNotificationManager.Default.Show(notification);
        }
        catch (Exception e) { CrashLog.Write(e); }
    }

    /// <summary>On quit: stops this process receiving clicks. The registry entries stay for the next start; the uninstall hook removes them.</summary>
    internal void Stop()
    {
        if (!registered) return;
        try { AppNotificationManager.Default.Unregister(); } catch (Exception) { }
        registered = false;
    }

    /// <summary>The Velopack uninstall hook: removes the registration (registry keys and activator) and any notification left in the Action Center.</summary>
    internal static void RemoveAll()
    {
        try { AppNotificationManager.Default.RemoveAllAsync().AsTask().Wait(5000); } catch (Exception) { }
        try { AppNotificationManager.Default.UnregisterAll(); } catch (Exception) { }
        // Windows keeps per-app notification counters under this key after unregistering; uninstall leaves nothing behind.
        // The key is the app's AUMID, which Velopack sets to velopack.<packId>.
        try { Microsoft.Win32.Registry.CurrentUser.DeleteSubKeyTree(@"Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\velopack.MurmurApp", throwOnMissingSubKey: false); } catch (Exception) { }
    }
}
