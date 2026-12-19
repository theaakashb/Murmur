using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Shapes;
using Murmur.Core;
using Murmur.Platform;
using Windows.UI;

namespace Murmur.App;

/// <summary>The first-run guide: four pages (Your writing, First words, Your voice, Everywhere), the drawing and a speech-model line in the left pane.
/// Its words are GuideText's, its sums OnboardingPace's, its saved state WelcomeGuide's. Windows has no Accessibility or Input Monitoring permission,
/// so the fourth page checks the hold-to-talk key instead.</summary>
internal sealed class WelcomeWindow : Window
{
    /// <summary>Raised after the guide minimizes itself (the "try it in your app" step): it is off screen, so a ready notice it held back shows now.</summary>
    internal Action? Minimized;
    readonly AppServices s;
    readonly Controller controller;
    readonly WelcomeGuide guide;
    readonly Grid left = new() { Padding = new Thickness(24) };
    readonly Grid right = new() { Padding = new Thickness(32, 24, 32, 24) };
    readonly Windows.UI.ViewManagement.UISettings system = new();
    readonly Microsoft.UI.Xaml.DispatcherTimer poll = new() { Interval = TimeSpan.FromMilliseconds(300) };
    readonly Microsoft.UI.Xaml.DispatcherTimer typing = new() { Interval = TimeSpan.FromMilliseconds(60) };
    readonly CancellationTokenSource closed = new();
    readonly ModelRow speechRow, cleanupRow;
    readonly Dictionary<CleanupStyle, string> previews = [];
    // The user's own previews came out the same, so page 3 shows the sample sentence as each style writes it instead.
    readonly Dictionary<CleanupStyle, string> samplePreviews = [];
    bool previewsSame, previewing;
    readonly Grid root;

    GuidePage page;
    bool heard, sample, cheer, sayStage, realDone, modelsStarted, waitingReal;
    int tries;
    int? typed;
    SetupDictation? dictation, real;
    Pace? latest;
    string? app;
    CleanupStyle? style;
    string snapshot = "";
    IReadOnlyList<string>? installed; bool scanning;
    // The celebration (the mock's burst, wave, title rise and bar growth): set when a win lands, played by the next Render, and never when the system turns animations off.
    bool fresh, wave, play;
    int burstN;
    TextBlock? titleBlock;
    readonly List<(Border Fill, bool Said)> raceFills = [];
    Canvas? burstCanvas;
    Rectangle[] markBars = [];
    TextBlock? boxText;
    // Visual checks only (a throwaway MURMUR_DATA_DIR plus MURMUR_WELCOME_STATE, like MURMUR_THEME): a state of the mock's gallery, shown without driving it.
    ModelState? presetModel, presetCleanup; bool? presetMic, presetListening; IReadOnlyList<string>? presetInstalled;

    readonly Action<string, string>? openSettings;
    bool ownSpeedShown;

    internal WelcomeWindow(AppServices services, Controller controller, Action<string, string>? openSettings = null)
    {
        s = services;
        this.openSettings = openSettings;
        this.controller = controller;
        guide = new WelcomeGuide(s.Settings);
        page = guide.ResumePage(heard: false);
        if (page != guide.Page) guide.Page = page;
        if (page == GuidePage.Voice) heard = sample = true; // resumed here: no dictation is kept, the sample sentences stand in
        style = guide.Style;
        app = guide.App;
        Title = "Welcome to Murmur";
        var caption = new TitleBar { Title = "Welcome to Murmur" };
        AutomationProperties.SetName(caption, "Welcome title bar");
        var body = new Grid { ColumnDefinitions = { new ColumnDefinition { Width = new GridLength(5, GridUnitType.Star) }, new ColumnDefinition { Width = new GridLength(7, GridUnitType.Star) } } };
        body.Children.Add(new Border { Child = left, Style = MurmurStyle.Style("MurmurSidebarPane") });
        Grid.SetColumn(right, 1);
        body.Children.Add(right);
        root = new Grid { RowDefinitions = { new RowDefinition { Height = GridLength.Auto }, new RowDefinition() }, Style = MurmurStyle.Style("MurmurWindowRoot"), Children = { caption, body } };
        Grid.SetRow(body, 1);
        Content = root;
        MurmurStyle.SetTitleBar(this, caption);
        MurmurStyle.SetInitialSize(this, 1000, 680);
        // The two downloads the guide starts in the background: the same rows (and confirmation dialogs) as Settings.
        speechRow = new ModelRow(s, controller.RequiredSpeechSlot, controller, Root, go => { s.Local.Release(); go(); }, () => { }, required: true);
        cleanupRow = new ModelRow(s, s.CleanupSlot, controller, Root, go => { LocalCleanupRunner.Shared.Shutdown(); go(); }, () => { });
        controller.SetupDictated += OnDictated;
        controller.ShortcutPressed += OnKeyPressed;
        s.DataReopened += OnWiped;
        poll.Tick += (_, _) => Poll();
        typing.Tick += (_, _) => TypeNext();
        poll.Start();
        Closed += (_, _) =>
        {
            poll.Stop(); typing.Stop(); closed.Cancel();
            dictation = real = null; latest = null; previews.Clear(); samplePreviews.Clear(); // nothing said outlives the window
            controller.CancelGuideDictation(); // only the dictation the guide itself started (page 2); first, while the capture flags still hold, so it is delivered nowhere
            controller.SetupDictated -= OnDictated; controller.ShortcutPressed -= OnKeyPressed; s.DataReopened -= OnWiped;
            controller.SetupShowing = false; controller.SetupCapture = false;
            speechRow.Detach(); cleanupRow.Detach(); installed = null; AppScanner.Forget(); // nothing is inserted into another app, and the scanned names are dropped
        };
        root.ActualThemeChanged += (_, _) => Render();
        if (Environment.GetEnvironmentVariable("MURMUR_DATA_DIR") is { Length: > 0 } && int.TryParse(Environment.GetEnvironmentVariable("MURMUR_WELCOME_PLAY"), out var playAfter))
        {
            var once = new Microsoft.UI.Xaml.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(playAfter) };
            once.Tick += (_, _) => { once.Stop(); fresh = wave = true; burstN = page == GuidePage.Everywhere ? 34 : 18; Render(); };
            once.Start();
        }
        Preset(Environment.GetEnvironmentVariable("MURMUR_DATA_DIR") is { Length: > 0 } ? Environment.GetEnvironmentVariable("MURMUR_WELCOME_STATE") : null);
        Enter();
        Render();
    }

    void Preset(string? code)
    {
        if (string.IsNullOrEmpty(code) || code.Length < 2) return;
        keySeen = true; modelsStarted = true; presetModel = ModelState.Ready; guide.AcceptTerms(DateTimeOffset.UtcNow);
        guide.Pick(new[] { GuideUse.Messages, GuideUse.Notes }); guide.First = GuideUse.Messages;
        var u = UseText;
        void Heard(int seconds, int tryCount)
        {
            dictation = new SetupDictation(u.Sample[0], u.Sample[0], seconds); latest = OnboardingPace.Measure(u.Sample[0], seconds, guide.OwnWpm); landed = WelcomeGuide.Receive(latest.Value, tryCount);
            heard = cheer = true; tries = tryCount;
        }
        switch (code[0])
        {
            case '1' when code is "1t" or "1l":
                page = GuidePage.Writing;
                var open = new Microsoft.UI.Xaml.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(900) };
                open.Tick += (_, _) => { open.Stop(); _ = code == "1t" ? TermsDialogs.ShowTerms(Root(), s) : TermsDialogs.ShowLicences(Root(), s); };
                open.Start();
                break;
            case '1': page = GuidePage.Writing; if (code == "1a") guide.Pick([]); guide.Details = code == "1c"; break;
            case '2':
                presetCleanup = ModelState.Wait; page = GuidePage.FirstWords; guide.Details = code == "2f";
                switch (code)
                {
                    case "2b": presetListening = true; break;
                    case "2c" or "2d" or "2e" or "2f": Heard(8, 1); break;
                    case "2g": Heard(26, 1); break;
                    case "2s":
                        dictation = new SetupDictation("Okay.", "Okay.", 1); latest = OnboardingPace.Measure("Okay.", 1, guide.OwnWpm); landed = WelcomeGuide.Receive(latest.Value, 0);
                        heard = cheer = true; tries = 0; break;
                    case "2h": Heard(26, 2); break;
                    case "2i": presetModel = ModelState.Wait; break;
                    case "2j": presetMic = true; break;
                    case "2k": presetModel = ModelState.Failed; break;
                    case "2l": presetModel = ModelState.Idle; break;
                    case "2p": presetModel = ModelState.Paused; guide.Details = true; break;
                    case "2q": presetModel = ModelState.Wait; guide.Details = true; break;
                }
                break;
            case '3':
                page = GuidePage.Voice; Heard(8, 1); if (code == "3b") style = CleanupStyle.Natural;
                previewFailed = code == "3f";
                if (code == "3g")
                {
                    dictation = new SetupDictation("Hi, Sam, how are you?", "Hi, Sam, how are you?", 3);
                    previews[CleanupStyle.Tidy] = "Hi, Sam, how are you?"; previews[CleanupStyle.Natural] = "Hi Sam, how are you?"; previews[CleanupStyle.Polish] = "Hi Sam, how are you!"; previews[CleanupStyle.Professional] = "hi sam, how are you";
                    previewsSame = true;
                    foreach (var st in Enum.GetValues<CleanupStyle>()) samplePreviews[st] = u.Sample[(int)st + 1];
                }
                presetCleanup = code == "3c" ? ModelState.Wait : code == "3d" ? ModelState.Failed : code == "3e" ? ModelState.Ready : code == "3f" ? ModelState.Ready : null;
                break;
            default:
                presetCleanup = ModelState.Ready; page = GuidePage.Everywhere; Heard(code == "4h" ? 26 : 8, code == "4h" ? 2 : 1); style = CleanupStyle.Natural; guide.Details = code == "4g";
                presetInstalled = new[] { "Slack", "Microsoft Teams", "Notion", "Obsidian", "Notepad" };
                if (code != "4a") app = "Notion";
                presetLink = code != "4n";
                if (code is "4m" or "4n") { sayStage = true; app = code == "4n" ? GuideText.AnyApp : "Notion"; }
                if (code is "4e" or "4f" or "4g" or "4h") sayStage = true;
                if (code == "4e") waitingReal = true;
                if (code is "4f" or "4g" or "4h") { realDone = true; real = new SetupDictation(u.Sample[3], u.Sample[3], 8); }
                break;
        }
    }

    XamlRoot? Root() => Content.XamlRoot;
    bool Motion => system.AnimationsEnabled;
    bool KeyUsable => !string.IsNullOrWhiteSpace(Key);
    string Key => ShortcutSpec.Label(s.Settings.Get(Prefs.Shortcut));
    bool CloudOnly => RouteSettings.Load(s.Settings).Transcription != TranscriptionRoute.Local && MeetingRoute.Load(s.Settings) == MeetingTranscription.Cloud && !controller.RequiredSpeechSlot.Row.IsReady;
    bool EnglishModel => (DictationLanguages.Create(s.Settings.Get(Prefs.DictationLanguages)) ?? DictationLanguages.English).LocalModel == LocalSpeechModel.ParakeetEnglish;
    bool LocalAudio => RouteSettings.Load(s.Settings).Transcription == TranscriptionRoute.Local;
    GuideUse First => guide.First;
    IReadOnlyList<GuideUse> Uses => guide.Uses;
    GuideUseText UseText => GuideText.For(First);
    ModelSlot Speech => controller.RequiredSpeechSlot;
    bool MicBlocked => presetMic ?? MicrophonePrivacy.Read() == MicrophonePrivacy.State.Blocked;
    IReadOnlyList<CleanupStyle> Styles => WelcomeGuide.UsableStyles(RouteSettings.Load(s.Settings).Cleanup, presetCleanup is null ? s.CleanupSlot.Row.IsReady : presetCleanup == ModelState.Ready, EnglishModel);

    // ---- model state: what page two and the left pane say ----
    enum ModelState { Ready, Wait, Failed, Idle, Paused }
    ModelState Model => presetModel ?? (CloudOnly || Speech.Row.IsReady ? ModelState.Ready : Speech.Row.IsWorking ? ModelState.Wait : Speech.Status.Kind == ModelStatusKind.NotDownloaded ? ModelState.Idle : Speech.Status.Error == ModelDownloadError.Cancelled ? ModelState.Paused : ModelState.Failed);
    ModelState Cleanup => presetCleanup ?? (s.CleanupSlot.Row.IsReady ? ModelState.Ready : s.CleanupSlot.Row.IsWorking ? ModelState.Wait : s.CleanupSlot.Status.Kind == ModelStatusKind.NotDownloaded ? ModelState.Idle : s.CleanupSlot.Status.Error == ModelDownloadError.Cancelled ? ModelState.Paused : ModelState.Failed);
    int CleanupPercent => presetCleanup is not null ? 38 : (int)Math.Round((s.CleanupSlot.Row.Progress ?? 0) * 100);
    /// <summary>The cleanup model matters only when Polish and Professional could come from it: English, and not already on a model route.</summary>
    bool WantsCleanupModel => WelcomeGuide.DownloadsCleanupModel(RouteSettings.Load(s.Settings).Cleanup, EnglishModel);
    int Percent => presetModel is { } m ? 64 : (int)Math.Round((Speech.Row.Progress ?? 0) * 100);
    bool Listening => presetListening ?? controller.Listening;

    // Percentages are not part of the page's shape: they update the meters in place, so a download never rebuilds the page under the user's hands.
    string Snapshot() => $"{Listening}|{controller.IsBusy}|{Model}|{MicBlocked}|{Styles.Count}|{Speech.Status.Kind}|{Cleanup}";

    TextBlock? speechMeterText, cleanupMeterText;
    ProgressBar? speechBar, cleanupBar;
    bool animating, editing, pendingRender;

    void UpdateMeters()
    {
        var speech = Model == ModelState.Ready ? 100 : Percent;
        if (speechMeterText is not null) speechMeterText.Text = GuideText.Meter(speech, Model == ModelState.Failed, Model == ModelState.Idle, Model == ModelState.Paused);
        if (speechBar is not null) speechBar.Value = speech;
        var cleanup = Cleanup == ModelState.Ready ? 100 : CleanupPercent;
        if (cleanupMeterText is not null) cleanupMeterText.Text = GuideText.CleanupMeter(cleanup, Cleanup == ModelState.Failed, Cleanup == ModelState.Idle, Cleanup == ModelState.Paused);
        if (cleanupBar is not null) cleanupBar.Value = cleanup;
    }

    void FlushRender() { if (pendingRender && !animating && !editing) { pendingRender = false; Render(); } }

    void Poll()
    {
        var now = Snapshot();
        if (now == snapshot) { UpdateMeters(); return; }
        snapshot = now;
        pendingRender = true; // a field being edited or a celebration running is never rebuilt; it is drawn when they end
        FlushRender();
    }

    // ---- moving between pages ----
    void Enter()
    {
        if (page != GuidePage.FirstWords) controller.CancelGuideDictation(); // leaving page 2 drops the guide's own dictation instead of inserting it elsewhere
        controller.SetupCapture = page == GuidePage.FirstWords; // only a dictation the guide itself started is diverted (Controller)
        controller.SetupShowing = page == GuidePage.Everywhere;
        // No model download before the user has continued past page one (that Continue is the acceptance).
        if (page != GuidePage.Writing && !modelsStarted && guide.TermsAccepted) { modelsStarted = true; _ = StartModels(); }
    }

    async Task StartModels(bool speechOnly = false)
    {
        try
        {
            if (!CloudOnly && !Speech.Row.IsReady && !Speech.InFlight && Speech.Row.Actions.Contains(ModelRowAction.Download)) await speechRow.StartDownload();
            if (!speechOnly && WantsCleanupModel && !s.CleanupSlot.Row.IsReady && !s.CleanupSlot.InFlight && s.CleanupSlot.Row.Actions.Contains(ModelRowAction.Download)) await cleanupRow.StartDownload();
        }
        catch (Exception) { /* a refused dialog or download leaves the row's own error; the page shows Retry Download */ }
    }

    /// <summary>Tells Narrator (and other screen readers) what just changed; a no-op without one.</summary>
    void Announce(string text)
    {
        try { FrameworkElementAutomationPeer.FromElement(root)?.RaiseNotificationEvent(AutomationNotificationKind.ActionCompleted, AutomationNotificationProcessing.ImportantMostRecent, text, "murmur-guide"); } catch (Exception) { }
    }

    void Go(GuidePage next)
    {
        page = next; guide.Page = next;
        typing.Stop(); typed = null; waitingReal = false; previewFailed = false;
        Enter();
        Render();
        Announce(GuideText.Steps[(int)next]);
    }

    // ---- the first dictation ----
    void StartListening()
    {
        if (controller.IsBusy) return; // somebody else's dictation is running: never touch it or divert it into the guide
        heard = false; sample = false; cheer = false; dictation = null; latest = null; noResult = false; landed = null; NewDictation();
        controller.StartGuideDictation(); // page 2 is already capturing (Enter); only this dictation is diverted
        Render();
    }

    bool noResult, previewFailed, keySeen, presetLink;

    void OnKeyPressed() => s.UI.TryEnqueue(() => { if (keySeen) return; keySeen = true; if (page == GuidePage.Everywhere) Render(); });
    FirstTry? landed;   // how the try was received when it landed: a later change of own speed never flips it into coaching
    int dictationId;    // late previews of an earlier dictation are dropped

    void NewDictation() { dictationId++; previews.Clear(); samplePreviews.Clear(); previewing = false; previewsSame = false; previewFailed = false; }

    /// <summary>Delete All or Restore with the guide open: nothing said is kept, and a page that needs it goes back to the first words.</summary>
    void OnWiped() => s.UI.TryEnqueue(() =>
    {
        ResetFirstWords(); ownSpeedShown = false;
        if (page > GuidePage.FirstWords) { page = GuidePage.FirstWords; Enter(); }
        Render();
    });

    void OnDictated(SetupDictation d) => s.UI.TryEnqueue(() =>
    {
        if (d.Final.Length == 0) { noResult = true; Render(); Announce(GuideText.NoResult); return; }
        noResult = false;
        if (page == GuidePage.FirstWords && !heard) Landed(d);
        else if (page == GuidePage.Everywhere && sayStage && !realDone && d.Final.Length > 0) { real = d; realDone = true; waitingReal = false; fresh = wave = true; burstN = 34; Render(); Announce(titleBlock?.Text ?? ""); }
    });

    void Landed(SetupDictation d)
    {
        dictation = d; heard = true; sample = false; cheer = false;
        latest = OnboardingPace.Measure(d.Final, d.Seconds, guide.OwnWpm);
        tries = WelcomeGuide.CountTry(latest.Value, tries);
        landed = WelcomeGuide.Receive(latest.Value, tries);
        NewDictation(); ownSpeedShown = false;
        if (!Motion) { cheer = true; Render(); return; }
        typed = 0; Render(); typing.Start();
    }

    void TypeNext()
    {
        var words = (dictation?.Final ?? "").Split(' ', StringSplitOptions.RemoveEmptyEntries);
        typed = (typed ?? 0) + 1;
        if (typed > words.Length) { typing.Stop(); typed = null; Cheer(); return; }
        if (boxText is not null) boxText.Text = string.Join(' ', words.Take(typed.Value));
    }

    /// <summary>The words have landed: the page celebrates (a slow first try gets the mark's wave but no burst).</summary>
    void Cheer()
    {
        cheer = true; fresh = true; wave = true;
        burstN = landed is FirstTry.Coach or FirstTry.TooShort ? 0 : 18;
        Render();
        Announce(titleBlock?.Text ?? "");
    }

    void UseSample() { heard = true; sample = true; cheer = false; dictation = null; latest = null; noResult = false; waitingReal = false; ownSpeedShown = false; landed = null; NewDictation(); Render(); }

    // ---- building blocks ----
    static TextBlock T(string text, double size, bool medium = false, string style = "MurmurSettingLabel", double top = 0)
    {
        var t = MurmurStyle.Text(text, style);
        t.FontSize = size; t.Margin = new Thickness(0, top, 0, 0);
        if (medium) t.FontWeight = Microsoft.UI.Text.FontWeights.Medium;
        return t;
    }

    /// <summary>The selection mark in Murmur's blue, not the Windows accent colour.</summary>
    static T Blue<T>(T control) where T : Control
    {
        var accent = new SolidColorBrush(Color.FromArgb(255, 77, 111, 240));
        foreach (var key in new[] { "CheckBoxCheckBackgroundFillChecked", "CheckBoxCheckBackgroundFillCheckedPointerOver", "CheckBoxCheckBackgroundFillCheckedPressed", "CheckBoxCheckBackgroundStrokeChecked", "CheckBoxCheckBackgroundStrokeCheckedPointerOver", "CheckBoxCheckBackgroundStrokeCheckedPressed",
            "RadioButtonOuterEllipseCheckedStroke", "RadioButtonOuterEllipseCheckedStrokePointerOver", "RadioButtonOuterEllipseCheckedStrokePressed", "RadioButtonOuterEllipseCheckedFill", "RadioButtonOuterEllipseCheckedFillPointerOver", "RadioButtonOuterEllipseCheckedFillPressed",
            "RadioButtonOuterEllipseStrokePointerOver" })
            control.Resources[key] = accent;
        return control;
    }

    static Brush? disabledText, disabledFill; // set per render from the live theme

    static Button Filled(string text, Action click, bool enabled = true)
    {
        var accent = new SolidColorBrush(Color.FromArgb(255, 77, 111, 240));
        var b = MurmurStyle.Named(new Button { Content = text, BorderThickness = new Thickness(0), Style = MurmurStyle.Style("AccentButtonStyle"), MinHeight = 36, Padding = new Thickness(18, 0, 18, 0), CornerRadius = new CornerRadius(18), IsEnabled = enabled }, text);
        foreach (var key in new[] { "AccentButtonBackground", "AccentButtonBackgroundPointerOver", "AccentButtonBackgroundPressed" }) b.Resources[key] = accent;
        var white = new SolidColorBrush(Microsoft.UI.Colors.White); // white on the accent in both themes, as the mock
        foreach (var key in new[] { "AccentButtonForeground", "AccentButtonForegroundPointerOver", "AccentButtonForegroundPressed" }) b.Resources[key] = white;
        // Disabled: the app's own muted text on its rule colour, readable in both themes.
        if (disabledText is not null) { b.Resources["AccentButtonForegroundDisabled"] = disabledText; b.Resources["AccentButtonBackgroundDisabled"] = disabledFill; }
        b.Click += (_, _) => click();
        return b;
    }

    static Button Outline(string text, Action click, bool plain = false, bool enabled = true)
    {
        var b = MurmurStyle.Named(new Button { Content = text, MinHeight = 36, Padding = new Thickness(18, 0, 18, 0), CornerRadius = new CornerRadius(18), IsEnabled = enabled }, text);
        if (plain) { b.BorderThickness = new Thickness(0); b.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent); }
        b.Click += (_, _) => click();
        return b;
    }

    /// <summary>The title, one short line and, behind Show details, the rest. The choice carries to the next pages.</summary>
    StackPanel Head(string title, string shortLine, string? more, bool sources = false, Func<UIElement[]>? lineParts = null)
    {
        var h = T(title, 34, true);
        AutomationProperties.SetHeadingLevel(h, AutomationHeadingLevel.Level1);
        titleBlock = h;
        if (play && fresh) { h.Opacity = 0; h.RenderTransform = new CompositeTransform { TranslateY = 10 }; }
        var panel = new StackPanel { Spacing = 8, Children = { h } };
        Panel line = new Grid { ColumnSpacing = 8, ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } } };
        if (lineParts is not null)
        {
            // Text, key chip and the rest wrap together inside the pane (a plain row would clip at the smallest window).
            var parts = lineParts();
            var rich = new RichTextBlock { FontSize = 14, IsTextSelectionEnabled = false, Foreground = ((TextBlock)parts[0]).Foreground, VerticalAlignment = VerticalAlignment.Center };
            var para = new Microsoft.UI.Xaml.Documents.Paragraph();
            para.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = ((TextBlock)parts[0]).Text + " " });
            para.Inlines.Add(new Microsoft.UI.Xaml.Documents.InlineUIContainer { Child = parts[1] });
            para.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = ((TextBlock)parts[2]).Text });
            rich.Blocks.Add(para);
            line.Children.Add(rich);
        }
        else if (shortLine.Length > 0) { var t = T(shortLine, 14, false, "MurmurDescription"); t.TextWrapping = TextWrapping.Wrap; t.VerticalAlignment = VerticalAlignment.Center; line.Children.Add(t); }
        if (!string.IsNullOrEmpty(more))
        {
            var toggle = new HyperlinkButton { Content = guide.Details ? GuideText.HideDetails : GuideText.ShowDetails, Padding = new Thickness(0) };
            toggle.Click += (_, _) => { guide.Details = !guide.Details; Render(); };
            if (line is Grid g) Grid.SetColumn(toggle, 1);
            line.Children.Add(toggle);
        }
        if (line.Children.Count > 0) panel.Children.Add(line);
        if (guide.Details && !string.IsNullOrEmpty(more))
        {
            panel.Children.Add(T(more, 13, false, "MurmurCaption"));
            if (sources)
            {
                var link = new HyperlinkButton { Content = GuideText.SourcesLink, Padding = new Thickness(0) };
                link.Click += async (_, _) => await TermsDialogs.ShowSources(Root());
                panel.Children.Add(link);
            }
        }
        return panel;
    }

    Border Box(string text, bool empty)
    {
        boxText = T(text, 16, false, empty ? "MurmurCaption" : "MurmurDescription");
        boxText.FontSize = 16;
        return new Border { Child = boxText, MinHeight = 96, Padding = new Thickness(14), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), BorderBrush = MurmurStyle.ThemeBrush("MurmurRule", root), Margin = new Thickness(0, 4, 0, 0) };
    }

    /// <summary>Two bars to scale: what was said and what typing takes.</summary>
    UIElement Race(string said, string typedLabel, double share, string saidValue, string typedValue, string alt)
    {
        share = Math.Clamp(share, 0.02, 1);
        var accent = MurmurStyle.ThemeBrush("MurmurAccent", root);
        var grid = new Grid { RowSpacing = 8, ColumnSpacing = 12, Margin = new Thickness(0, 12, 0, 0), ColumnDefinitions = { new ColumnDefinition { Width = new GridLength(150) }, new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } }, RowDefinitions = { new RowDefinition(), new RowDefinition() } };
        UIElement Track(Brush fill, double w, bool said)
        {
            var bar = new Border { Background = fill, CornerRadius = new CornerRadius(5), RenderTransformOrigin = new Windows.Foundation.Point(0, 0.5) };
            if (play && fresh) bar.RenderTransform = new ScaleTransform { ScaleX = 0 };
            raceFills.Add((bar, said));
            return new Grid { Height = 10, ColumnDefinitions = { new ColumnDefinition { Width = new GridLength(w, GridUnitType.Star) }, new ColumnDefinition { Width = new GridLength(Math.Max(0, 1 - w), GridUnitType.Star) } }, Children = { bar } };
        }
        void Row(int r, string label, Brush fill, double w, string value, bool said)
        {
            var l = T(label, 13, false, "MurmurCaption"); Grid.SetRow(l, r);
            var t = Track(fill, w, said); Grid.SetRow((FrameworkElement)t, r); Grid.SetColumn((FrameworkElement)t, 1);
            var v = T(value, 13, true, "MurmurCaption"); Grid.SetRow(v, r); Grid.SetColumn(v, 2);
            grid.Children.Add(l); grid.Children.Add(t); grid.Children.Add(v);
        }
        Row(0, said, accent, share, saidValue, true);
        Row(1, typedLabel, MurmurStyle.ThemeBrush("MurmurInk", root), 1, typedValue, false);
        AutomationProperties.SetName(grid, alt);
        return grid;
    }

    // ---- the left pane ----
    void BuildLeft()
    {
        left.Children.Clear(); left.RowDefinitions.Clear();
        left.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        left.RowDefinitions.Add(new RowDefinition());
        left.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var top = new StackPanel { Children = { T(GuideText.Phases[(int)page], 12, true, "MurmurTabOff"), T("murmur", 40, true, "MurmurSettingLabel", 16) } };
        var list = new StackPanel { Margin = new Thickness(0, 24, 0, 0) };
        for (int i = 0; i < GuideText.Steps.Length; i++)
        {
            bool current = i == (int)page;
            var row = new Grid { ColumnSpacing = 12, Height = 40, ColumnDefinitions = { new ColumnDefinition { Width = GridLength.Auto }, new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } } };
            var num = T($"{i + 1:00}", 13, false, "MurmurTabOff");
            var name = T(GuideText.Steps[i], 14, current); Grid.SetColumn(name, 1);
            num.VerticalAlignment = name.VerticalAlignment = VerticalAlignment.Center;
            row.Children.Add(num); row.Children.Add(name);
            if (i < (int)page) { var tick = new FontIcon { Glyph = "", FontSize = 12, Style = MurmurStyle.Style("MurmurAccentIcon") }; Grid.SetColumn(tick, 2); row.Children.Add(tick); }
            var bar = new Border { Height = 2, VerticalAlignment = VerticalAlignment.Bottom, Opacity = current ? 1 : 0, Style = MurmurStyle.Style("MurmurBubbleDot") };
            Grid.SetColumnSpan(bar, 3); row.Children.Add(bar);
            var button = MurmurStyle.Named(new Button { Content = row, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(0), CornerRadius = new CornerRadius(0), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0), IsEnabled = i <= (int)page }, GuideText.Steps[i]);
            if (current) AutomationProperties.SetAccessibilityView(button, AccessibilityView.Content);
            var target = (GuidePage)i;
            button.Click += (_, _) => Go(target);
            list.Children.Add(button);
        }
        top.Children.Add(list);
        left.Children.Add(top);

        // The paper waits faint, the voice ribbon appears when they speak, and the paper inks in when their words land.
        bool inked = heard || page > GuidePage.FirstWords, voiced = Listening || inked;
        BitmapIcon Layer(string file, string brush, double opacity) => new() { UriSource = new Uri($"ms-appx:///Assets/{file}"), ShowAsMonochrome = true, Foreground = MurmurStyle.ThemeBrush(brush, root), Opacity = opacity, Width = 250, Height = 250 };
        var art = new Grid { Width = 250, Height = 250, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, Children = { Layer("hero-ink.png", "MurmurInk", inked ? 1 : 0.26), Layer("hero-ribbon.png", "MurmurAccent", voiced ? 1 : 0) } };
        burstCanvas = new Canvas { IsHitTestVisible = false };
        art.Children.Add(burstCanvas);
        AutomationProperties.SetName(art, inked ? "A blue voice ribbon becomes ink lines on a curling sheet of paper." : voiced ? "A blue voice ribbon reaches a faint sheet of paper." : "A faint sheet of paper, waiting.");
        Grid.SetRow(art, 1);
        left.Children.Add(art);

        // The mark (five bars) and one small progress area: the speech model and, when it matters, the cleanup model.
        var mark = new Canvas { Width = 48, Height = 48, VerticalAlignment = VerticalAlignment.Top };
        var ink = MurmurStyle.ThemeBrush("MurmurInk", root);
        markBars = new (double X, double Y, double W, double H)[] { (14, 36, 9, 24), (29, 14, 9, 68), (44, 30, 9, 36), (59, 22, 9, 52), (74, 38, 9, 20) }
            .Select(r => new Rectangle { Width = r.W / 2, Height = r.H / 2, Fill = ink, RenderTransformOrigin = new Windows.Foundation.Point(0.5, 0.5), RenderTransform = new CompositeTransform() }).ToArray();
        for (int i = 0; i < markBars.Length; i++) { var r = new[] { (14, 36), (29, 14), (44, 30), (59, 22), (74, 38) }[i]; Canvas.SetLeft(markBars[i], r.Item1 / 2.0); Canvas.SetTop(markBars[i], r.Item2 / 2.0); mark.Children.Add(markBars[i]); }
        AutomationProperties.SetAccessibilityView(mark, AccessibilityView.Raw);
        var accent = MurmurStyle.ThemeBrush("MurmurAccent", root);
        var failed = Model == ModelState.Failed;
        var meters = new StackPanel { Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        speechMeterText = cleanupMeterText = null; speechBar = cleanupBar = null;
        StackPanel Meter(string text, double value, bool cleanup)
        {
            var label = T(text, 12, false, "MurmurCaption"); var bar = new ProgressBar { Maximum = 100, Value = value, Height = 2, Foreground = accent };
            if (cleanup) { cleanupMeterText = label; cleanupBar = bar; } else { speechMeterText = label; speechBar = bar; }
            return new() { Spacing = 5, Children = { label, bar } };
        }
        if (page != GuidePage.Writing) meters.Children.Add(Meter(GuideText.Meter(Model == ModelState.Ready ? 100 : Percent, failed, Model == ModelState.Idle, Model == ModelState.Paused), Model == ModelState.Ready ? 100 : Percent, false));
        if (page != GuidePage.Writing && WantsCleanupModel && modelsStarted) meters.Children.Add(Meter(GuideText.CleanupMeter(Cleanup == ModelState.Ready ? 100 : CleanupPercent, Cleanup == ModelState.Failed, Cleanup == ModelState.Idle, Cleanup == ModelState.Paused), Cleanup == ModelState.Ready ? 100 : CleanupPercent, true));
        if (page != GuidePage.Writing && PendingBytes() is > 0 and var pending) meters.Children.Add(T(GuideText.SizeLine(pending), 12, false, "MurmurCaption"));
        if (page != GuidePage.Writing && guide.Details && modelsStarted && (Model != ModelState.Ready || (WantsCleanupModel && Cleanup != ModelState.Ready)))
        {
            // Behind Show details: pause (cancel keeps the finished files) and resume from the same place, with no prompt.
            var working = Model == ModelState.Wait || Cleanup == ModelState.Wait;
            var control = new HyperlinkButton { Content = working ? GuideText.PauseDownloads : GuideText.ResumeDownloads, Padding = new Thickness(0), FontSize = 12 };
            control.Click += (_, _) => { if (working) PauseModels(); else _ = StartModels(); };
            meters.Children.Add(control);
        }
        AutomationProperties.SetLiveSetting(meters, AutomationLiveSetting.Polite);
        var baseRow = new Grid { ColumnSpacing = 14, Margin = new Thickness(0, 12, 0, 0), ColumnDefinitions = { new ColumnDefinition { Width = GridLength.Auto }, new ColumnDefinition() }, Children = { mark, meters } };
        Grid.SetColumn(meters, 1);
        var foot = new StackPanel { Spacing = 10 };
        foot.Children.Add(baseRow);
        if (page == GuidePage.Writing) foot.Children.Add(TermsDialogs.AcceptLine(Root, s));
        Grid.SetRow(foot, 2);
        left.Children.Add(foot);
    }

    // ---- the right pane ----
    void Render()
    {
        snapshot = Snapshot();
        play = Motion && (fresh || wave || burstN > 0);
        raceFills.Clear(); titleBlock = null;
        bool dark = root.ActualTheme == ElementTheme.Dark; // disabled label at least 3:1 on its fill: #B0B0B0 on #3A3A3A (5.3) dark, muted on rule light
        disabledText = dark ? new SolidColorBrush(Color.FromArgb(255, 0xB0, 0xB0, 0xB0)) : MurmurStyle.ThemeBrush("MurmurMuted", root);
        disabledFill = dark ? new SolidColorBrush(Color.FromArgb(255, 0x3A, 0x3A, 0x3A)) : MurmurStyle.ThemeBrush("MurmurRule", root);
        BuildLeft();
        right.Children.Clear(); right.RowDefinitions.Clear();
        right.RowDefinitions.Add(new RowDefinition());
        right.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var (content, nextLabel, nextEnabled, next, quiet) = page switch
        {
            GuidePage.Writing => PageWriting(),
            GuidePage.FirstWords => PageFirstWords(),
            GuidePage.Voice => PageVoice(),
            _ => PageEverywhere(),
        };
        right.Children.Add(MurmurStyle.Named(new ScrollViewer { Content = content, Padding = new Thickness(0, 0, 12, 0) }, "Welcome page"));
        var foot = new Grid { Margin = new Thickness(0, 24, 0, 0), ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } } };
        var nav = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (page > GuidePage.Writing) nav.Children.Add(Outline(GuideText.Back, () => Go(page - 1)));
        if (!(page == GuidePage.Everywhere && realDone)) nav.Children.Add(Outline(GuideText.FinishLater, Close, plain: true));
        foot.Children.Add(nav);
        var button = quiet ? Outline(nextLabel, next, enabled: nextEnabled) : Filled(nextLabel, next, nextEnabled);
        if (nextEnabled) button.KeyboardAccelerators.Add(new Microsoft.UI.Xaml.Input.KeyboardAccelerator { Key = Windows.System.VirtualKey.Enter });
        Grid.SetColumn(button, 1); foot.Children.Add(button);
        Grid.SetRow(foot, 1); right.Children.Add(foot);
        if (play) PlayMotion();
        fresh = wave = false; burstN = 0;
    }

    // ---- the celebration (private-handoff/onboarding-mock: pop, wave, won, grow) ----
    static void Animate(Storyboard sb, DependencyObject target, string property, double from, double to, double ms, double delayMs = 0, bool autoReverse = false, int repeat = 1)
    {
        var a = new DoubleAnimation { From = from, To = to, Duration = TimeSpan.FromMilliseconds(ms), BeginTime = TimeSpan.FromMilliseconds(delayMs), EasingFunction = new QuinticEase { EasingMode = EasingMode.EaseOut }, EnableDependentAnimation = true, AutoReverse = autoReverse };
        if (repeat > 1) a.RepeatBehavior = new RepeatBehavior(repeat);
        Storyboard.SetTarget(a, target); Storyboard.SetTargetProperty(a, property); sb.Children.Add(a);
    }

    void PlayMotion()
    {
        var sb = new Storyboard();
        if (fresh)
        {
            if (titleBlock?.RenderTransform is CompositeTransform rise)
            {
                Animate(sb, titleBlock, "Opacity", 0, 1, 700);
                Animate(sb, rise, "TranslateY", 10, 0, 700);
            }
            foreach (var (fill, said) in raceFills)
                if (fill.RenderTransform is ScaleTransform grow) Animate(sb, grow, "ScaleX", 0, 1, said ? 900 : 1600);
        }
        if (wave)
            for (int i = 0; i < markBars.Length; i++)
            {
                var a = new DoubleAnimation { From = 1, To = 0.4, Duration = TimeSpan.FromMilliseconds(320), BeginTime = TimeSpan.FromMilliseconds(80 * i), AutoReverse = true, RepeatBehavior = new RepeatBehavior(2), EnableDependentAnimation = true, EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut } };
                Storyboard.SetTarget(a, (CompositeTransform)markBars[i].RenderTransform); Storyboard.SetTargetProperty(a, "ScaleY"); sb.Children.Add(a);
            }
        if (burstN > 0 && burstCanvas is not null) Burst(sb, burstN);
        animating = true;
        sb.Completed += (_, _) => { animating = false; FlushRender(); };
        sb.Begin();
    }

    /// <summary>A burst of the mark's own bars in the drawing's two colours, from the paper. The same generator as the mock, so the same spread.</summary>
    void Burst(Storyboard sb, int n)
    {
        uint seed = (uint)n;
        double Next() { seed = unchecked(seed * 1664525 + 1013904223); return seed / 4294967296.0; }
        var blue = MurmurStyle.ThemeBrush("MurmurAccent", root); var ink = MurmurStyle.ThemeBrush("MurmurInk", root);
        for (int i = 0; i < n; i++)
        {
            double a = Next() * Math.PI * 2, d = 70 + Next() * (n > 20 ? 200 : 130), rot = Math.Round(Next() * 360), delay = Next() * 180;
            double x = Math.Round(Math.Cos(a) * d), y = Math.Round(Math.Sin(a) * d - 30);
            var t = new CompositeTransform { ScaleX = 0.3, ScaleY = 0.3, Rotation = rot };
            var bar = new Rectangle { Width = 4, Height = 16, RadiusX = 2, RadiusY = 2, Fill = i % 3 != 0 ? blue : ink, Opacity = 0, RenderTransform = t, RenderTransformOrigin = new Windows.Foundation.Point(0.5, 0.5) };
            Canvas.SetLeft(bar, 140 - 2); Canvas.SetTop(bar, 130 - 8);
            burstCanvas!.Children.Add(bar);
            var begin = TimeSpan.FromMilliseconds(delay);
            Animate(sb, t, "TranslateX", 0, x, 1300, delay); Animate(sb, t, "TranslateY", 0, y, 1300, delay);
            Animate(sb, t, "Rotation", rot, rot + 120, 1300, delay); Animate(sb, t, "ScaleX", 0.3, 1, 1300, delay); Animate(sb, t, "ScaleY", 0.3, 1, 1300, delay);
            var fade = new DoubleAnimationUsingKeyFrames { BeginTime = begin, EnableDependentAnimation = true };
            fade.KeyFrames.Add(new LinearDoubleKeyFrame { KeyTime = TimeSpan.Zero, Value = 0 });
            fade.KeyFrames.Add(new LinearDoubleKeyFrame { KeyTime = TimeSpan.FromMilliseconds(156), Value = 1 });
            fade.KeyFrames.Add(new LinearDoubleKeyFrame { KeyTime = TimeSpan.FromMilliseconds(845), Value = 1 });
            fade.KeyFrames.Add(new LinearDoubleKeyFrame { KeyTime = TimeSpan.FromMilliseconds(1300), Value = 0 });
            Storyboard.SetTarget(fade, bar); Storyboard.SetTargetProperty(fade, "Opacity"); sb.Children.Add(fade);
        }
    }

    (UIElement, string, bool, Action, bool) Pg(UIElement content, string label, bool enabled, Action next, bool quiet = false) => (content, label, enabled, next, quiet);

    // 1. Your writing
    (UIElement, string, bool, Action, bool) PageWriting()
    {
        var panel = new StackPanel { Spacing = 20, Children = { Head(GuideText.WritingTitle, GuideText.WritingShort, GuideText.WritingMore) } };
        var options = new StackPanel { Spacing = 8 };
        foreach (var use in Enum.GetValues<GuideUse>())
        {
            var t = GuideText.For(use);
            var text = new StackPanel { Children = { T(t.Pain, 15, true) } };
            if (guide.Details) text.Children.Add(T(t.Sub, 12, false, "MurmurCaption"));
            var box = Blue(MurmurStyle.Named(new CheckBox { Content = text, IsChecked = Uses.Contains(use), MinHeight = 44, Padding = new Thickness(8, 0, 0, 0) }, t.Pain));
            var pick = use;
            box.Click += (_, _) => { var list = Uses.ToList(); if (!list.Remove(pick)) list.Add(pick); guide.Pick(list); ResetFirstWords(); Render(); };
            options.Children.Add(box);
        }
        panel.Children.Add(options);
        return Pg(panel, GuideText.Continue, Uses.Count > 0, () => { guide.AcceptTerms(DateTimeOffset.UtcNow); Go(GuidePage.FirstWords); });
    }

    void ResetFirstWords() { heard = sample = cheer = false; tries = 0; dictation = null; latest = null; real = null; landed = null; app = null; guide.App = null; sayStage = realDone = waitingReal = false; NewDictation(); }

    // 2. First words
    (UIElement, string, bool, Action, bool) PageFirstWords()
    {
        var u = UseText;
        var ownSpeed = guide.OwnWpm is not null;
        var coach = cheer && !sample && landed == FirstTry.Coach;
        var tooShort = cheer && landed == FirstTry.TooShort;
        StackPanel top;
        if (coach) top = Head(GuideText.CoachTitle, "", GuideText.AudioStayed);
        else if (tooShort) top = Head(GuideText.TooShortTitle, GuideText.TooShortShort, null);
        else if (cheer && latest is { } p)
        {
            var win = p.Win;
            top = win ? Head(GuideText.WinTitle(p.Ratio, ownSpeed), "", GuideText.WinMore(p.WpmShown, ownSpeed) + "", sources: true)
                : Head(GuideText.AwardTitle(p.Spoken), "", LocalAudio ? GuideText.AudioStayed : null);
        }
        else if (sample) top = Head(GuideText.SayTitle, GuideText.SampleShort, null);
        else top = Head(GuideText.SayTitle, GuideText.SayShort, Model == ModelState.Ready ? (LocalAudio ? GuideText.SayMore : null) : GuideText.SayMoreModel);
        if (cheer && !coach && !tooShort && (latest is { Win: true } || ownSpeedShown)) { ownSpeedShown = true; top.Children.Add(OwnSpeedRow()); }

        var task = new StackPanel { Spacing = 10, Margin = new Thickness(0, 20, 0, 0) };
        if (Uses.Count > 1 && !heard && !Listening)
        {
            var chips = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { T(GuideText.StartWith, 13, false, "MurmurCaption") } };
            foreach (var use in Uses)
            {
                var radio = Blue(MurmurStyle.Named(new RadioButton { Content = GuideText.For(use).Name, GroupName = "start", IsChecked = use == First, MinWidth = 0 }, GuideText.For(use).Name));
                var pick = use;
                radio.Click += (_, _) => { guide.First = pick; Render(); };
                chips.Children.Add(radio);
            }
            AutomationProperties.SetName(chips, GuideText.StartWith);
            task.Children.Add(chips);
        }
        var labelRow = new Grid { ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } } };
        labelRow.Children.Add(T(u.To, 13, true, "MurmurCaption"));
        if (!heard && !Listening && openSettings is not null)
        {
            var lang = new HyperlinkButton { Content = GuideText.Language, Padding = new Thickness(0) };
            lang.Click += (_, _) => openSettings("Dictation", "Transcription");
            Grid.SetColumn(lang, 1); labelRow.Children.Add(lang);
        }
        task.Children.Add(labelRow);
        var shown = heard ? (typed is { } n ? string.Join(' ', (dictation?.Final ?? "").Split(' ', StringSplitOptions.RemoveEmptyEntries).Take(n)) : sample ? u.Sample[0] : dictation?.Final ?? "") : Listening ? GuideText.Listening : GuideText.Waiting;
        var boxed = Box(shown, !heard);
        AutomationProperties.SetLiveSetting(boxed, AutomationLiveSetting.Polite);
        task.Children.Add(boxed);
        if (cheer && !coach && latest is { Win: true } win2)
            task.Children.Add(Race(GuideText.Said, ownSpeed ? GuideText.Typed : GuideText.TypedAverage, win2.SaidShare, $"{win2.SaidSeconds} {GuideText.Seconds}", $"about {win2.TypedSeconds} {GuideText.Seconds}",
                $"Saying it took {win2.SaidSeconds} seconds. Typing it takes about {win2.TypedSeconds}."));
        task.Children.Add(SayRow(coach));

        bool ready = heard && (cheer || sample) && WelcomeGuide.CanContinue(GuidePage.FirstWords, usesChosen: Uses.Count > 0, heard: heard, tooShort: landed == FirstTry.TooShort, styleChosen: style is not null, realDone: real is not null);
        return Pg(new StackPanel { Children = { top, task } }, GuideText.Continue, ready, () => Go(GuidePage.Voice), quiet: coach);
    }

    UIElement OwnSpeedRow()
    {
        var box = new NumberBox { Minimum = OnboardingPace.MinOwnWpm, Maximum = OnboardingPace.MaxOwnWpm, Value = latest?.WpmShown ?? 0, Width = 90, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Hidden, ValidationMode = NumberBoxValidationMode.InvalidInputOverwritten };
        AutomationProperties.SetName(box, "Words a minute you type");
        box.GotFocus += (_, _) => editing = true;
        box.LostFocus += (_, _) => { editing = false; FlushRender(); };
        box.ValueChanged += (_, e) =>
        {
            if (double.IsNaN(e.NewValue) || double.IsNaN(e.OldValue) || !guide.Details || e.NewValue == e.OldValue || (guide.OwnWpm is null && Math.Round(e.NewValue) == (latest?.WpmShown ?? 0))) return; // built just now, re-committed, or still the average: store only a real change
            guide.OwnWpm = e.NewValue;
            if (dictation is { } d) latest = OnboardingPace.Measure(d.Final, d.Seconds, guide.OwnWpm);
            Render();
        };
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 6, 0, 0), Visibility = guide.Details ? Visibility.Visible : Visibility.Collapsed, Children = { T(GuideText.OwnSpeedBefore, 13, false, "MurmurCaption"), box, T(GuideText.OwnSpeedAfter, 13, false, "MurmurCaption") } };
        foreach (var c in row.Children.OfType<TextBlock>()) c.VerticalAlignment = VerticalAlignment.Center;
        return row;
    }

    UIElement SayRow(bool coach)
    {
        var sampleButton = Outline(GuideText.UseSample, UseSample);
        var panel = new StackPanel { Spacing = 10, Margin = new Thickness(0, 6, 0, 0) };
        void Alert(string text) { var bar = new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Warning, Message = text }; AutomationProperties.SetLiveSetting(bar, AutomationLiveSetting.Assertive); panel.Children.Add(bar); }
        StackPanel Buttons(params UIElement[] items) { var r = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 }; foreach (var i in items) r.Children.Add(i); return r; }
        if (noResult && !Listening) Alert(GuideText.NoResult);
        if (MicBlocked)
        {
            Alert(GuideText.MicDenied);
            panel.Children.Add(Buttons(Filled(GuideText.OpenSettings, () => _ = Windows.System.Launcher.LaunchUriAsync(new Uri("ms-settings:privacy-microphone"))), sampleButton));
        }
        else if (Model is ModelState.Failed or ModelState.Idle or ModelState.Paused)
        {
            Alert(Model == ModelState.Idle ? GuideText.ModelIdle : Model == ModelState.Paused ? GuideText.ModelPaused : GuideText.ModelFailed);
            panel.Children.Add(Buttons(Filled(Model == ModelState.Idle ? GuideText.StartDownload : Model == ModelState.Paused ? GuideText.ResumeDownload : GuideText.RetryDownload, () => { if (guide.TermsAccepted) _ = StartModels(speechOnly: true); }), sampleButton));
        }
        else if (Model == ModelState.Wait)
        {
            Alert(GuideText.ModelWait);
            panel.Children.Add(Buttons(Filled(GuideText.StartDictating, () => { }, enabled: false), sampleButton));
        }
        else if (Listening)
        {
            panel.Children.Add(Buttons(Filled(GuideText.Stop, controller.StopRecording), LevelBars()));
        }
        else
        {
            var label = heard && !sample ? GuideText.TryAgain : GuideText.StartDictating;
            panel.Children.Add(Buttons(heard && !coach ? Outline(label, StartListening, enabled: !controller.IsBusy) : Filled(label, StartListening, enabled: !controller.IsBusy)));
        }
        return panel;
    }

    // 3. Your voice
    (UIElement, string, bool, Action, bool) PageVoice()
    {
        var styles = Styles;
        style = WelcomeGuide.Visible(style, styles); if (style is null && guide.Style is not null && WelcomeGuide.Visible(guide.Style, styles) is null) guide.Style = null;
        var useSample = sample || dictation is null;
        var swapped = previewsSame && !useSample; // the user's own sentence came out the same in the styles: the sample sentence shows their difference
        var u = UseText;
        var panel = new StackPanel { Spacing = 16, Children = { Head(GuideText.VoiceTitle, GuideText.VoiceShort(useSample || swapped, styles.Count), GuideText.VoiceMore) } };
        if (swapped) panel.Children.Add(new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Informational, Message = GuideText.AlreadyClean });
        var list = new StackPanel { Spacing = 8 };
        foreach (var st in styles)
        {
            var text = useSample ? u.Sample[(int)st + 1] : swapped ? samplePreviews.GetValueOrDefault(st) ?? u.Sample[(int)st + 1] : previews.GetValueOrDefault(st);
            if (!useSample && !previews.ContainsKey(st)) LoadPreviews(styles); // also when a style became usable after the last pass
            var who = new StackPanel { Width = 150, Children = { T(GuideText.StyleName(st), 15, true) } };
            if (guide.Details) who.Children.Add(T(GuideText.Tone(st), 12, false, "MurmurCaption"));
            var row = new Grid { ColumnSpacing = 12, ColumnDefinitions = { new ColumnDefinition { Width = GridLength.Auto }, new ColumnDefinition() }, Children = { who } };
            var body = T(text ?? (previewFailed ? "—" : "…"), 14, false, "MurmurDescription"); Grid.SetColumn(body, 1); row.Children.Add(body);
            var radio = Blue(MurmurStyle.Named(new RadioButton { Content = row, GroupName = "style", IsChecked = style == st, MinHeight = 56, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch }, GuideText.StyleName(st)));
            var pick = st;
            radio.Click += (_, _) => { style = pick; guide.Style = pick; Render(); };
            list.Children.Add(radio);
        }
        panel.Children.Add(list);
        if (WantsCleanupModel && Cleanup != ModelState.Ready && !(style is { } st0 && st0.NeedsModel()))
        {
            var alert = new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Warning, Message = Cleanup switch { ModelState.Wait => GuideText.CleanupWait, ModelState.Idle => GuideText.CleanupIdle, ModelState.Paused => GuideText.CleanupPaused, _ => GuideText.CleanupFailed } };
            AutomationProperties.SetLiveSetting(alert, AutomationLiveSetting.Assertive);
            panel.Children.Add(alert);
            if (Cleanup != ModelState.Wait && guide.TermsAccepted) panel.Children.Add(Filled(Cleanup == ModelState.Idle ? GuideText.StartDownload : Cleanup == ModelState.Paused ? GuideText.ResumeDownload : GuideText.RetryDownload, () => _ = RetryCleanup()));
        }
        else if (previewFailed && !useSample)
        {
            var alert = new InfoBar { IsOpen = true, IsClosable = false, Severity = InfoBarSeverity.Warning, Message = GuideText.PreviewFailed };
            AutomationProperties.SetLiveSetting(alert, AutomationLiveSetting.Assertive);
            panel.Children.Add(alert);
            panel.Children.Add(Filled(GuideText.RetryPreview, () => { previewFailed = false; previews.Clear(); samplePreviews.Clear(); previewsSame = false; Render(); }));
        }
        return Pg(panel, GuideText.UseStyle(style), style is not null || previewFailed, () => { if (style is { } st) controller.ApplyCleanupStyle(st); Go(GuidePage.Everywhere); });
    }

    /// <summary>What is still to download on this route, from the real manifest sizes (zero when everything needed is here).</summary>
    long PendingBytes() => GuideDownloads.Pending(RouteSettings.Load(s.Settings).Cleanup, EnglishModel, speechNeeded: !CloudOnly, speechPresent: Model == ModelState.Ready,
        speechBytes: Speech.Downloader?.DownloadSize ?? 0, cleanupPresent: Cleanup == ModelState.Ready, cleanupBytes: s.CleanupSlot.Downloader?.DownloadSize ?? 0);

    void PauseModels()
    {
        controller.CancelRequiredSpeechModel();
        s.CleanupSlot.Downloader?.Cancel();
    }

    async Task RetryCleanup() { try { await cleanupRow.StartDownload(); } catch (Exception) { } }

    /// <summary>One preview pass for the offered styles: the user's sentence in each, then the sample sentence through the same route when
    /// theirs reads the same in more than one (see <see cref="WelcomeGuide.PreviewPass"/>). The results land together; a pass for an
    /// earlier dictation, picks or sample is dropped.</summary>
    void LoadPreviews(IReadOnlyList<CleanupStyle> styles)
    {
        if (dictation is not { } d || previewFailed || previewing) return;
        previewing = true;
        var id = dictationId;
        var u = UseText;
        var stored = styles.ToDictionary(st => st, st => u.Sample[(int)st + 1]);
        var ownProvider = WelcomeGuide.PreviewsThroughOwnProvider(RouteSettings.Load(s.Settings).Cleanup);
        _ = Task.Run(async () =>
        {
            async Task<string?> PreviewOne(string raw, CleanupStyle st)
            {
                // A Custom Provider that cannot answer is a failed preview (Retry); the local routes fall back to the text as it was.
                try { return await controller.PreviewStyleAsync(raw, st, closed.Token); }
                catch (Exception) { return ownProvider && st.NeedsModel() ? null : raw == d.Raw ? d.Final : raw; }
            }
            WelcomeGuide.PreviewOutcome<CleanupStyle>? outcome;
            try { outcome = await WelcomeGuide.PreviewPass(d.Raw, styles, u.Sample[0], stored, PreviewOne, () => Volatile.Read(ref dictationId) == id, closed.Token); }
            catch (Exception) { outcome = null; }
            s.UI.TryEnqueue(() =>
            {
                if (id != dictationId || closed.IsCancellationRequested) return;
                previewing = false;
                if (outcome is null) return;
                var swappedNow = outcome.Same && !previewsSame;
                previews.Clear(); foreach (var (k, v) in outcome.Previews) previews[k] = v;
                samplePreviews.Clear(); foreach (var (k, v) in outcome.SamplePreviews) samplePreviews[k] = v;
                previewsSame = outcome.Same; previewFailed = outcome.Failed;
                if (page == GuidePage.Voice) Render();
                if (swappedNow && page == GuidePage.Voice) Announce(GuideText.AlreadyClean);
            });
        });
    }

    // 4. Everywhere
    (UIElement, string, bool, Action, bool) PageEverywhere()
    {
        var named = app is { } a && a != GuideText.AnyApp;
        var target = named ? app! : GuideText.YourApp;
        var chosen = style ?? guide.Style ?? CleanupStyle.Polish;
        if (!Styles.Contains(chosen)) chosen = CleanupStyle.Tidy;
        var panel = new StackPanel { Spacing = 16 };
        if (realDone)
        {
            var day = GuidePreview.DayFigure(latest);
            var win = day is not null;
            var p = day ?? default;
            panel.Children.Add(win ? Head(GuideText.MinutesBack(p.MinutesBack), GuideText.DayShort, GuideText.DayMore(p.WpmShown), sources: true) : Head(GuideText.ThatWasYou, GuideText.TypedInto(target, GuideText.StyleName(chosen)), null));
            var task = new StackPanel { Spacing = 10, Children = { T(named ? app! : GuideText.FirstDictation, 13, true, "MurmurCaption"), Box(real?.Final ?? "", false) } };
            if (win) task.Children.Add(Race(GuideText.Said, GuideText.TypedAverage, p.DaySaidShare, $"{p.DaySaidMinutes} {GuideText.Minutes}", $"{p.DayTypedMinutes} {GuideText.Minutes}", $"A day of writing takes about {p.DaySaidMinutes} minutes to say and {p.DayTypedMinutes} to type."));
            panel.Children.Add(task);
            return Pg(panel, GuideText.Finish, true, () => { if (guide.Complete()) Close(); else Go(GuidePage.Writing); });
        }
        if (sayStage)
        {
            panel.Children.Add(Head(GuideText.NowSay(target), GuideText.HoldAndTalk(target, Key), GuideText.WindowStaysOpen, lineParts: () =>
            {
                var parts = new UIElement[] { T(GuideText.HoldBefore(target), 14, false, "MurmurDescription"), KeyChip(14), T(GuideText.HoldAfter, 14, false, "MurmurDescription") };
                foreach (var tb in parts.OfType<FrameworkElement>()) tb.VerticalAlignment = VerticalAlignment.Center;
                ((TextBlock)parts[0]).Text = ((TextBlock)parts[0]).Text.TrimEnd(); ((TextBlock)parts[2]).Text = GuideText.HoldAfter.TrimStart(' ');
                return parts;
            }));
            var launch = named ? LaunchTarget(app!) : null;
            var task = waitingReal
                ? (UIElement)new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Children = { LevelBars(), T(GuideText.WaitingFor(target), 14, true) } }
                : Filled(launch is not null ? GuideText.OpenApp + app : GuideText.GoToMyApp, () => { waitingReal = true; if (launch is not null) Launch(launch); Minimize(); Render(); });
            panel.Children.Add(task);
            return Pg(panel, GuideText.Finish, false, () => { });
        }
        panel.Children.Add(Head(app is null ? GuideText.WhereTitle : named ? GuideText.NowPut(app) : GuideText.UseAnywhere, GuideText.WhereShort, GuideText.WhereMore));
        if (installed is null && presetInstalled is null && !scanning) ScanApps();
        var apps = AppCandidates.Chips(Uses, c => (presetInstalled ?? installed) is { } seen && AppCandidates.Installed(c, seen), GuideText.AnyApp).ToList();
        if (app is { } picked && !apps.Contains(picked)) apps.Insert(apps.Count - 1, picked);
        var chips = new StackPanel { Spacing = 4 };
        StackPanel? line = null;
        foreach (var name in apps)
        {
            if (line is null || line.Children.Count == 3) chips.Children.Add(line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 });
            var radio = Blue(MurmurStyle.Named(new RadioButton { Content = name, GroupName = "app", IsChecked = app == name, MinWidth = 0 }, name));
            var pick = name;
            radio.Click += (_, _) => { app = pick; guide.App = pick; Render(); };
            line.Children.Add(radio);
        }
        AutomationProperties.SetName(chips, "First app");
        panel.Children.Add(chips);
        panel.Children.Add(ShortcutPermission());
        return Pg(panel, GuideText.Continue, app is not null, () => { sayStage = true; Render(); });
    }

    /// <summary>One local, read-only scan of what is installed, run once; its result only picks the chips and is never stored.</summary>
    void ScanApps()
    {
        scanning = true;
        _ = Task.Run(AppScanner.Names).ContinueWith(t => s.UI.TryEnqueue(() => { installed = t.IsCompletedSuccessfully ? t.Result : []; if (page == GuidePage.Everywhere && !closed.IsCancellationRequested) Render(); }));
    }

    /// <summary>The hold-to-talk key drawn as a key, as in the mock.</summary>
    Border KeyChip(double size)
    {
        var text = T(Key, size - 1, true); text.VerticalAlignment = VerticalAlignment.Center;
        var chip = new Border { Child = text, Padding = new Thickness(8, 1, 8, 1), Margin = new Thickness(0, 5, 0, -5), CornerRadius = new CornerRadius(6), BorderThickness = new Thickness(1, 1, 1, 2), BorderBrush = MurmurStyle.ThemeBrush("MurmurMuted", root), VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetName(chip, "Shortcut key " + Key);
        return chip;
    }

    /// <summary>Five blue level bars (the mock's listening and waiting marker) instead of a glyph string.</summary>
    UIElement LevelBars()
    {
        var accent = MurmurStyle.ThemeBrush("MurmurAccent", root);
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
        foreach (var h in new[] { 8, 14, 20, 14, 8 }) row.Children.Add(new Rectangle { Width = 4, Height = h, RadiusX = 2, RadiusY = 2, Fill = accent, VerticalAlignment = VerticalAlignment.Center });
        AutomationProperties.SetAccessibilityView(row, AccessibilityView.Raw);
        return row;
    }

    /// <summary>Windows has one thing to confirm instead of two permissions: the hold-to-talk key, with its reason behind an info button.</summary>
    UIElement ShortcutPermission()
    {
        var row = new Grid { ColumnSpacing = 12, Margin = new Thickness(0, 8, 0, 0), ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto }, new ColumnDefinition { Width = GridLength.Auto } } };
        var title = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, Children = { T(GuideText.ShortcutRow, 15, true), MurmurStyle.Info(GuideText.ShortcutWhy, "Why Murmur needs a shortcut") } };
        ((FrameworkElement)title.Children[0]).VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(title);
        var key = KeyChip(13);
        Grid.SetColumn(key, 1); row.Children.Add(key);
        var ready = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        if (keySeen && KeyUsable) ready.Children.Add(new FontIcon { Glyph = "\uE73E", FontSize = 12, Style = MurmurStyle.Style("MurmurAccentIcon") });
        ready.Children.Add(T(!KeyUsable ? GuideText.PickKey : keySeen ? GuideText.Ready : GuideText.PressKey2, 14, true));
        ready.VerticalAlignment = VerticalAlignment.Center;
        var change = Outline(GuideText.ChangeKey, async () =>
        {
            var vk = await controller.RecordNextKey();
            if (vk != 0) { s.Settings.Set(Prefs.Shortcut, ShortcutSpec.Custom(vk)); controller.ReloadShortcuts(); keySeen = false; }
            Render();
        }, plain: true);
        var right2 = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { ready, change } };
        Grid.SetColumn(right2, 2); row.Children.Add(right2);
        return row;
    }

    /// <summary>The Start menu shortcut of the chosen app, if the scan found one (the chips are short names, the shortcuts are the installed names).</summary>
    string? LaunchTarget(string chip)
    {
        if (presetLink) return "preset";
        var candidate = picksCandidates().FirstOrDefault(c => c.Name == chip);
        return AppCandidates.LaunchPath(candidate, chip, AppScanner.Links.Select(kv => (kv.Key, kv.Value)));

        IEnumerable<AppCandidate> picksCandidates() => (Uses.Count > 0 ? Uses : new List<GuideUse> { GuideUse.Messages }).SelectMany(AppCandidates.For);
    }

    /// <summary>Starts it as the Start menu would; nothing else is touched, and a failure just leaves the guide waiting for the user to open it themselves.</summary>
    static void Launch(string path)
    {
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(path) { UseShellExecute = true }); } catch (Exception) { }
    }

    void Minimize()
    {
        try { if (AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter p) p.Minimize(); } catch (Exception) { }
        Minimized?.Invoke();
    }
}
