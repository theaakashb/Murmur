using Murmur.Core;
using Murmur.Platform;
using H.NotifyIcon;
using H.NotifyIcon.Core;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Input;
using Windows.UI;

namespace Murmur.App;

/// <summary>Starts in the tray with no main window. One instance per data folder.</summary>
public partial class App : Application
{
    internal static TitleBarTheme CaptionTheme { get; private set; } = TitleBarTheme.UseDefaultAppMode;
    static Mutex? single; // the bubble demo's
    static SingleInstance? instance;
    /// <summary>Null until launch. Settings/tray bind to <c>Updater.UpdateReady</c>, <c>ReadyVersion</c>, <c>RestartToUpdate()</c> and <c>LoginItem</c>.</summary>
    internal static Updater? Updater { get; private set; }
    AppServices? services;
    Controller? controller;
    LiveMeetingPanel? liveMeetingPanel; // held for its refresh timer
    Bubble? bubble;
    TaskbarIcon? tray;
    readonly Windows.UI.ViewManagement.UISettings trayTheme = new(); // held so its change event keeps firing
    MainWindow? main;
    WelcomeWindow? welcome;
    ModelToast? toast;

    public App()
    {
        // The visual test override is available only with a throwaway data root.
        if (!string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("MURMUR_DATA_DIR")))
        {
            switch (Environment.GetEnvironmentVariable("MURMUR_THEME"))
            {
                case "light": RequestedTheme = ApplicationTheme.Light; CaptionTheme = TitleBarTheme.Light; break;
                case "dark": RequestedTheme = ApplicationTheme.Dark; CaptionTheme = TitleBarTheme.Dark; break;
            }
        }
        InitializeComponent();
        UnhandledException += (_, e) => { e.Handled = true; CrashLog.Write(e.Exception); TestEvents.Emit("error", ("stage", "app"), ("reason", "unhandled")); };
        // A background thread's exception still ends the process; this leaves its type and stack behind first (content-free).
        AppDomain.CurrentDomain.UnhandledException += (_, e) => { if (e.ExceptionObject is Exception x) CrashLog.Write(x); TestEvents.Emit("error", ("stage", "thread"), ("reason", "unhandled")); };
        TaskScheduler.UnobservedTaskException += (_, e) => { CrashLog.Write(e.Exception); e.SetObserved(); };
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        try { Launch(); }
        catch (UnauthorizedAccessException e)
        {
            // Mac parity: transcripts are never stored in a folder Murmur can't make private (PrivateFiles). Say so instead of crashing.
            CrashLog.Write(e);
            Native.MessageBoxW(IntPtr.Zero, "Murmur can't make its data folder private, so it won't store dictations there. Make sure your Windows account owns the folder:\n\n" + (Environment.GetEnvironmentVariable("MURMUR_DATA_DIR") is { Length: > 0 } d ? d : Murmur.Core.MurmurDataLocations.Root), "Murmur", 0x10);
            Exit();
        }
        catch (Exception e) { CrashLog.Write(e); throw; }
    }

    /// <summary>One name per data folder.</summary>
    internal static string InstanceName()
    {
        var dataDir = Environment.GetEnvironmentVariable("MURMUR_DATA_DIR");
        return string.IsNullOrWhiteSpace(dataDir) ? @"Local\Murmur.App" : @"Local\Murmur.App.Test." + Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(Path.GetFullPath(dataDir))))[..16];
    }

    void Launch()
    {
        // Development aid: --bubble-demo <state> <seconds> [light|dark] shows the real pill window for a while and exits. Its own mutex, no services, no data folder, no clipboard.
        var args0 = Environment.GetCommandLineArgs();
        var demoAt = Array.IndexOf(args0, "--bubble-demo");
        if (demoAt >= 0)
        {
            single = new Mutex(true, @"Local\Murmur.BubbleDemo", out var demoFirst);
            if (!demoFirst) Environment.Exit(0);
            string demoState = demoAt + 1 < args0.Length ? args0[demoAt + 1] : "all";
            double demoSeconds = demoAt + 2 < args0.Length && double.TryParse(args0[demoAt + 2], System.Globalization.CultureInfo.InvariantCulture, out var d) ? d : 5;
            bool? dark = demoAt + 3 < args0.Length ? args0[demoAt + 3] switch { "dark" => true, "light" => false, _ => null } : null;
            _ = DemoThenExit(new Bubble(DispatcherQueue.GetForCurrentThread()) { Demo = true, ForceDark = dark }, demoState, demoSeconds);
            return;
        }
        var dataDir = Environment.GetEnvironmentVariable("MURMUR_DATA_DIR");
        instance = new SingleInstance(InstanceName());
        if (!instance.IsFirst)
        {
            if (!instance.AskToOpen()) Native.MessageBoxW(IntPtr.Zero, "Murmur is already running, but Windows doesn't let this start bring it forward. Open it from its icon in the taskbar's notification area.", "Murmur", 0x40);
            Environment.Exit(0);
        }

        var queue = DispatcherQueue.GetForCurrentThread();
        services = new AppServices(queue);
        bubble = new Bubble(queue) { OpenHistory = OpenHistory };
        controller = new Controller(services, bubble);
        _ = new CallOfferPanel(services, controller, queue); // held by the controller's CallOffered event
        _ = new TipPanel(services, controller.TipCards, (pane, tab) => Main().ShowSettingsPane(pane, tab), () => Main().ShowHome()); // held by the presenter's events
        liveMeetingPanel = new LiveMeetingPanel(services, controller, queue);
        // Registered only here, after the single-instance check: a second process started by a notification click has already exited above, so it never takes over the clicks.
        toast = new ModelToast(queue, () => this.welcome is not null, GuideShowing, OpenFromToast);
        var startedByToast = toast.Start();
        controller.ModelDownloadFinished += (kind, model, error) => toast.Finished(kind, model, error, ShortcutSpec.Label(services.Settings.Get(Prefs.Shortcut)));
        AnnounceModelUpdate();

        // Open at login is opt-in: launch never registers Murmur, and the Settings → Updates toggle decides. A login item an
        // existing user already has stays in the registry and keeps showing as on.
        Updater = new Updater(Updater.ProductionSource(), () => services.Settings.Get(Prefs.UpdateChecks), () => controller.IsBusy, instance.RunsInAnotherSession, MayQuit, () => controller.Meetings.Shutdown());
        Updater.UpdateReady += version => TestEvents.Emit("update-ready", ("version", version));
        Updater.Start();

        var menu = new TrayMenu(OpenSettings, OpenHistory, Quit, () => { if (controller!.MeetingLive) controller.StopMeeting(); else controller.StartMeeting(); }, () => controller!.MeetingLive,
            () => { if (Updater?.RestartToUpdate() is { } message) bubble.ShowNotice(message, 5); }, () => Updater?.ReadyVersion);
        var showMenu = new XamlUICommand();
        showMenu.ExecuteRequested += (_, _) => menu.Show();
        tray = new TaskbarIcon
        {
            ToolTipText = "Murmur",
            LeftClickCommand = showMenu,
            RightClickCommand = showMenu,
        };
        TrayIcons.Keep(tray, queue, trayTheme);
        tray.TrayIcon.MessageWindow.KeyboardEventReceived += (_, e) =>
        {
            if (e.KeyboardEvent is KeyboardEvent.ContextMenu or KeyboardEvent.KeySelect)
                queue.TryEnqueue(() => menu.Show(fromKeyboard: true));
        };
        tray.ForceCreate();
        TestEvents.Emit("ready");
        if (services.DataProblem is { } problem) bubble.ShowError(problem, 8);
        // Development aid: open a window at launch (the tray menu is the normal way).
        var launchArgs = Environment.GetCommandLineArgs();
        if (launchArgs.Contains("--settings")) OpenSettings();
        if (launchArgs.Contains("--history")) OpenHistory();
        if (launchArgs.Contains("--home")) Main().ShowHome();
        if (launchArgs.Contains("--insights")) Main().ShowInsights();
        if (launchArgs.Contains("--meetings")) Main().ShowMeetings();
        // First launch, as on the Mac. A throwaway data folder (tests, the harness) never opens it unprompted: it would take the focus.
        var forced = launchArgs.Contains("--welcome");
        var welcome = forced || (string.IsNullOrWhiteSpace(dataDir) && new Murmur.Core.WelcomeGuide(services.Settings).OpensAtLaunch(services.Local.ModelFilesPresent));
        if (welcome) OpenWelcome();
        // Windows only: after Setup.exe a tray-only start looks like a failed install, so the first run opens Home (unless Welcome already shows).
        else if (startedByToast is { } target) OpenFromToast(target);
        else if (Program.JustInstalled && string.IsNullOrWhiteSpace(dataDir)) Main().ShowHome();
        if (launchArgs.Contains("--bubble")) bubble.ShowListening();
        if (launchArgs.Contains("--start-meeting")) controller.StartMeeting();
        // Murmur was opened again while it runs: same window as a click on the ready notification.
        instance.OnOpen(() => queue.TryEnqueue(() => OpenFromToast(OnboardingText.NoticeTarget(this.welcome is not null))));
    }

    static async Task DemoThenExit(Bubble pill, string state, double seconds)
    {
        try { await pill.DemoAsync(state, seconds); }
        catch (Exception e) { CrashLog.Write(e); }
        Environment.Exit(0);
    }

    // One shared window: Settings and History are pages inside it.
    MainWindow Main()
    {
        if (main is null) { main = new MainWindow(services!, controller!); main.Closed += (_, _) => main = null; }
        return main;
    }

    /// <summary>From Home ("Open" or "Replay Welcome Guide"): a finished guide starts over from page one; one still in progress keeps its place.</summary>
    public void ShowWelcome()
    {
        if (welcome is null && services is not null) { var guide = new Murmur.Core.WelcomeGuide(services.Settings); if (guide.CompletedVersion(alreadySetUp: false) >= Murmur.Core.WelcomeGuide.Version) guide.Replay(); }
        OpenWelcome();
    }

    /// <summary>Whether the welcome guide is on screen now: its window exists, is visible and is not minimized (the Mac's
    /// <c>window.isVisible &amp;&amp; !window.isMiniaturized</c>). Only then is a ready notice held back.</summary>
    bool GuideShowing()
    {
        if (welcome is null) return false;
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(welcome);
        return Native.IsWindowVisible(hwnd) && !Native.IsIconic(hwnd);
    }

    void OpenWelcome()
    {
        if (welcome is null)
        {
            welcome = new WelcomeWindow(services!, controller!, (pane, tab) => Main().ShowSettingsPane(pane, tab));
            welcome.Closed += (_, _) => { welcome = null; toast?.GuideClosed(); };
            // Closing, minimizing or hiding the guide takes it off screen; a notice it held back shows now.
            welcome.AppWindow.Changed += (_, _) => { if (!GuideShowing()) toast?.GuideClosed(); }; // a plain minimize sets neither change flag, so check every change
            welcome.Minimized += () => { if (!GuideShowing()) toast?.GuideClosed(); };
        }
        welcome.Activate();
    }

    /// <summary>A click on the "Murmur is ready" notification: the Welcome window if it is open, else Home; either one is restored if minimized.</summary>
    /// <summary>Mac parity (Controller+Models.swift announceModelUpdates): once per build, when the update pinned a new local cleanup model the user had
    /// installed and still uses. Only the cleanup model has retired folders on Windows.</summary>
    void AnnounceModelUpdate()
    {
        var slot = services!.CleanupSlot;
        bool chosen = RouteSettings.Load(services.Settings).Cleanup == CleanupChoice.LocalModel;
        if (!OnboardingText.AnnouncesUpdate(slot.RetiredFolders().Count > 0, slot.Status == ModelStatus.Ready, chosen, AppInfo.Version, services.Settings.Get(Prefs.ModelUpdateNoticeBuild))) return;
        services.Settings.Set(Prefs.ModelUpdateNoticeBuild, AppInfo.Version);
        toast!.Update(new[] { slot.Facts.DisplayName });   // an array, not a collection expression: CsWinRT1032 rejects those for IReadOnlyList in the published (trimmed) build
    }

    void OpenFromToast(ModelNoticeTarget target)
    {
        if (target == ModelNoticeTarget.Models) { var settings = Main(); settings.ShowSettingsPane("Writing", "Cleanup"); BringForward(settings); return; }
        // A notification click hands this process the right to take the foreground; Activate() alone can leave the window behind the app in front.
        if (target == ModelNoticeTarget.Welcome && welcome is not null) { BringForward(welcome); return; }
        var window = Main();
        window.ShowHome();
        BringForward(window);
    }

    static void BringForward(Window window)
    {
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(window);
        if (Native.IsIconic(hwnd)) Native.ShowWindow(hwnd, 9); // SW_RESTORE; on a maximized window it would shrink it
        window.Activate();
        Native.SetForegroundWindow(hwnd);
    }

    void OpenSettings() => Main().ShowSettings();

    void OpenHistory() => Main().ShowHistory();

    /// <summary>A meeting being recorded, or one that is not on disk, is at risk: ask first (MeetingRecorder.quitWarning on the Mac).</summary>
    bool MayQuit() => controller?.Meetings.QuitWarning() is not { } warning ||
        Native.MessageBoxW(IntPtr.Zero, warning.Detail + $"\n\nChoose Yes to {warning.Confirm.ToLowerInvariant()}, or No to go back.", warning.Title, 0x34 | 0x40000) == 6;

    void Quit()
    {
        if (!MayQuit()) return;
        controller?.Dispose();
        Updater?.ApplyOnExit();
        services?.Paste.FlushRestore();
        toast?.Stop();
        tray?.Dispose();
        Environment.Exit(0);
    }
}
