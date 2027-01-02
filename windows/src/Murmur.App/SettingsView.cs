using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Murmur.Core;
using Murmur.Platform;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace Murmur.App;

internal sealed partial class SettingsView
{
    public static readonly string[] Panes = ["General", "Dictation", "Writing", "Meetings", "Privacy & Storage", "Providers", "Updates"];
    static readonly Dictionary<string, string[]> Tabs = new() { ["Dictation"] = ["Recording", "Transcription", "Insertion"], ["Writing"] = ["Cleanup", "Modes", "Dictionary", "Cues", "Learning"] };
    static readonly Dictionary<string, string> Descriptions = new()
    {
        ["General"] = "Make Murmur feel at home on your PC.",
        ["Dictation"] = "Set up your voice-to-text workflow.",
        ["Writing"] = "Shape your text and keep your own voice.",
        ["Meetings"] = "Notes and transcripts for your calls.",
        ["Privacy & Storage"] = "Choose what Murmur saves on this PC, and for how long.",
        ["Updates"] = "Keep Murmur current, and choose whether it starts with Windows.",
        ["Providers"] = "Needed only for cloud routes. Stored in Windows Credential Manager.",
    };

    readonly AppServices s;
    readonly Controller controller;
    readonly Func<XamlRoot?> root;
    readonly Func<nint> hwnd;
    readonly Dictionary<string, StackPanel> panes = [];
    readonly List<Action> refreshNotes = [];
    readonly InfoBar status = MurmurStyle.Named(new InfoBar { IsClosable = true }, "Data operation status");
    readonly TextBlock historyCapWarning = MurmurStyle.Text("", "MurmurSettingLabel");
    readonly TextBlock title = new() { Style = MurmurStyle.Style("MurmurHeading") };
    readonly TextBlock description = MurmurStyle.Text("", "MurmurDescription");
    readonly Border tabHost = new() { Margin = new Thickness(0, 24, 0, 0) };
    readonly ContentControl content = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch, IsTabStop = false };
    readonly Dictionary<string, int> tabMemory = [];
    readonly Border introHost = new();
    Segmented? tabBar;
    StackPanel page = null!;
    string current = "";

    /// <summary>The pane area; the shell hosts it next to the Settings sidebar.</summary>
    public ScrollViewer View { get; }

    /// <summary>One built pane (the welcome guide reuses Transcription and Cleanup).</summary>
    public StackPanel Body(string pane) => panes[pane];

    internal SettingsView(AppServices services, Controller controller, Func<XamlRoot?> root, Func<nint> hwnd)
    {
        s = services;
        this.controller = controller;
        this.root = root;
        this.hwnd = hwnd;
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        description.Margin = new Thickness(0, 6, 0, 0);
        View = MurmurStyle.Named(new ScrollViewer
        {
            Content = new StackPanel { Padding = new Thickness(36, 28, 36, 32), Width = 772, HorizontalAlignment = HorizontalAlignment.Left, Children = { title, description, tabHost, introHost, content } }
        }, "Settings pane");
        controller.TipCards.Changed += RefreshTips;
        controller.HistoryCapWarningChanged += RefreshHistoryCapWarning;
        BuildPanes();
        Show("General");
    }

    void BuildPanes()
    {
        foreach (var old in panes.Values) old.Children.Clear(); // the status and the History warning move to the new pane
        panes.Clear(); refreshNotes.Clear(); refreshRules.Clear();
        BuildPane("General", BuildGeneral);
        BuildPane("Recording", BuildRecording);
        BuildPane("Transcription", BuildTranscription);
        BuildPane("Insertion", BuildInsertion);
        BuildPane("Cleanup", BuildCleanup);
        BuildPane("Modes", BuildModes);
        BuildPane("Dictionary", BuildDictionary);
        BuildPane("Cues", BuildCues);
        BuildPane("Learning", BuildLearning);
        BuildPane("Meetings", BuildMeetings);
        BuildPane("Privacy & Storage", BuildData);
        BuildPane("Providers", BuildKeys);
        BuildPane("Updates", BuildUpdates);
        UpdateModelRoutes();
    }

    /// <summary>After Delete All or Restore: every pane is built again, because the old controls still hold the replaced stores and would save them back.</summary>
    void Rebuild()
    {
        BuildPanes();
        content.Content = panes[shownPane!];
        View.UpdateLayout(); // so the button that asked for this can take the focus back
    }

    readonly Dictionary<ModelSlot, Border> modelCards = [];

    /// <summary>The card of a model whose row runs its own download. The row moves to a new card when the panes are built again: a new row would not hear a download the old one started.</summary>
    Border ModelCard(ModelSlot slot, Action<Action> release, Action changed, UIElement? note = null)
    {
        if (modelCards.TryGetValue(slot, out var old))
        {
            var row = old.Child;
            old.Child = null; // not through row.Parent: WinUI gives null for a pane that is not on screen
            return modelCards[slot] = MurmurStyle.Card(row);
        }
        var panel = new ModelRow(s, slot, controller, root, release, changed).Panel;
        if (note is not null) panel.Children.Insert(Math.Min(3, panel.Children.Count), note);
        return modelCards[slot] = MurmurStyle.Card(panel);
    }

    void BuildPane(string name, Action build)
    {
        page = new StackPanel();
        build();
        panes.Add(name, page);
    }

    /// <summary>Settings search: the first pane (and tab) whose labels contain the text, or null.</summary>
    public (string Pane, int Tab)? Find(string query)
    {
        query = query.Trim();
        if (query.Length == 0) return null;
        foreach (var pane in Panes)
        {
            var names = Tabs.TryGetValue(pane, out var t) ? t : [pane];
            for (int i = 0; i < names.Length; i++)
                if (pane.Contains(query, StringComparison.OrdinalIgnoreCase) || names[i].Contains(query, StringComparison.OrdinalIgnoreCase) || Texts(panes[names[i]]).Any(x => x.Contains(query, StringComparison.OrdinalIgnoreCase)))
                    return (pane, i);
        }
        return null;
    }

    /// <summary>Every setting row whose labels or description contain the text, for the search overlay (the Mac's SettingsSearch.matches): its label, and the pane and tab it is in. Rows that start with a sentence (description-only paragraphs) are left out.</summary>
    public List<(string Pane, int Tab, string Title, string Where)> Matches(string query)
    {
        var found = new List<(string, int, string, string)>();
        query = query.Trim();
        if (query.Length == 0) return found;
        foreach (var pane in Panes)
        {
            var names = Tabs.TryGetValue(pane, out var t) ? t : [pane];
            for (int i = 0; i < names.Length; i++)
                if (panes[names[i]] is Panel body)
                    foreach (var row in body.Children)
                        if (Texts(row).ToList() is { Count: > 0 } texts && texts[0].Length <= 60 && !texts[0].EndsWith('.')
                            && (texts.Any(x => x.Contains(query, StringComparison.OrdinalIgnoreCase)) || SettingsSearchKeywords.Matches(texts[0], query)))
                            found.Add((pane, i, texts[0], names.Length > 1 ? $"{pane} > {names[i]}" : pane));
        }
        return found;
    }

    // Walks the built (possibly never shown) tree by its logical children.
    static IEnumerable<string> Texts(object node)
    {
        switch (node)
        {
            case TextBlock { Text.Length: > 0 } text: yield return text.Text; break;
            case Panel panel: foreach (var child in panel.Children) foreach (var x in Texts(child)) yield return x; break;
            case Border { Child: { } c }: foreach (var x in Texts(c)) yield return x; break;
            case ContentControl { Content: { } c }: foreach (var x in Texts(c)) yield return x; break;
        }
    }

    /// <summary>After a search jump: scrolls to the first row whose label matches and tints it for a moment (the Mac scrolls to the setting; the tint says which one).</summary>
    public void Reveal(string query)
    {
        query = query.Trim();
        if (query.Length == 0 || content.Content is not Panel body) return;
        foreach (var row in body.Children.OfType<FrameworkElement>())
        {
            if (!Texts(row).Any(x => x.Contains(query, StringComparison.OrdinalIgnoreCase))) continue;
            if (row is Expander advanced) advanced.IsExpanded = true;
            var timer = s.UI.CreateTimer();
            timer.Interval = TimeSpan.FromMilliseconds(60);
            timer.IsRepeating = false;
            timer.Tick += (_, _) =>
            {
                row.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = true, VerticalAlignmentRatio = 0.2 });
                var wash = MurmurStyle.ThemeBrush("MurmurAccentWash", row);
                if (row is Grid g) g.Background = wash;
                else if (row is Panel p) p.Background = wash;
                else if (row is Border b) b.Background = wash;
                var fade = s.UI.CreateTimer();
                fade.Interval = TimeSpan.FromSeconds(2.5);
                fade.IsRepeating = false;
                fade.Tick += (_, _) => { if (row is Panel q) q.Background = null; else if (row is Border b2) b2.Background = null; };
                fade.Start();
            };
            timer.Start();
            return;
        }
    }

    public void Show(string pane, int tab = -1)
    {
        current = pane;
        title.Text = pane;
        description.Text = Descriptions[pane];
        if (Tabs.TryGetValue(pane, out var names))
        {
            int index = tab >= 0 ? tab : tabMemory.GetValueOrDefault(pane);
            tabHost.Child = tabBar = new Segmented(pane + " tabs", names, index, i => { tabMemory[pane] = i; ShowPane(names[i]); }, stretch: false);
            tabMemory[pane] = index;
            ShowPane(names[index]);
        }
        else { tabHost.Child = null; tabBar = null; ShowPane(pane); }
        RefreshTips();
    }

    /// <summary>Stop listening for tip and speech model changes (the window closed). A closed window raises no Unloaded, so its model rows would stay subscribed.</summary>
    public void Detach() { controller.TipCards.Changed -= RefreshTips; controller.HistoryCapWarningChanged -= RefreshHistoryCapWarning; speechRow?.Detach(); meetingRow?.Detach(); }

    ModelRow? speechRow;

    string? shownPane;

    /// <summary>The dots on the tabs and the intro line on a pane the user has not explored (PaneIntro in app/TipsUI.swift).</summary>
    void RefreshTips()
    {
        var tips = controller.TipCards;
        if (tabBar is not null && Tabs.TryGetValue(current, out var names))
            for (int i = 0; i < names.Length; i++) tabBar.SetDot(i, tips.HasDot(names[i]));
        introHost.Child = null;
        if (shownPane is { } pane && tips.HasIntro(pane) && TipPresenter.IntroText(pane, tips.Usage) is { } text)
        {
            var icon = new FontIcon { Glyph = "", FontSize = 14, Style = MurmurStyle.Style("MurmurMutedIcon"), VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 2, 0, 0) };
            var heading = MurmurStyle.Text(text.Title, "MurmurSettingLabel"); heading.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
            var got = MurmurStyle.Pill("Got It", () => tips.FinishIntro(pane), MurmurStyle.PillKind.Plain);
            var words = new StackPanel { Spacing = 3, Children = { heading, MurmurStyle.Text(text.Body, "MurmurDescription") } };
            var row = new Grid { ColumnSpacing = 10, ColumnDefinitions = { new ColumnDefinition { Width = GridLength.Auto }, new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } }, Children = { icon, words, got } };
            Grid.SetColumn(words, 1); Grid.SetColumn(got, 2);
            introHost.Child = new Border { Margin = new Thickness(0, 20, 0, 0), Padding = new Thickness(14), Style = MurmurStyle.Style("MurmurAccentCardFlat"), Child = row };
        }
    }

    void ShowPane(string pane)
    {
        if (!panes.TryGetValue(pane, out var body)) return;
        if (pane == "Modes") Render(body, RenderModes);
        if (pane == "Meetings") refreshKeptAudio?.Invoke();
        content.Content = body;
        shownPane = pane;
        controller.TipCards.Opened(pane);
        RefreshTips();
        View.ChangeView(null, 0, null, true);
    }

    void BuildGeneral()
    {
        SegmentedRow("Dictation indicator", "Where the recording indicator and its notices appear.",
            ["Top of the screen", "Bottom of the screen"], s.Settings.Get(Prefs.DictationIndicator) == DictationIndicator.Top ? 0 : 1,
            i => s.Settings.Set(Prefs.DictationIndicator, i == 0 ? DictationIndicator.Top : DictationIndicator.Bottom));
        Toggle("Show in taskbar", "Adds Murmur's window to the taskbar and Alt+Tab. The tray icon always stays, so you can reopen Murmur from it.", Prefs.ShowInDock, s.NotifyShowInTaskbarChanged);

        Heading("Tips");
        var enabled = MurmurStyle.Named(new ToggleSwitch { IsOn = controller.TipCards.Enabled, OnContent = null, OffContent = null, MinWidth = 0 }, "Show tips");
        enabled.Toggled += (_, _) => controller.TipCards.Enabled = enabled.IsOn;
        Row("Show tips", "Milestones, and now and then a tip about a feature you have not tried. At most one a day; everything is decided on this PC.", enabled);
        var reset = MurmurStyle.Named(new Button { Content = "Show Tips Again" }, "Show Tips Again");
        ToolTipService.SetToolTip(reset, "Brings back tips you dismissed and the dots on settings you have not opened.");
        reset.Click += (_, _) => { controller.TipCards.ShowAgain(); enabled.IsOn = controller.TipCards.Enabled; };
        reset.HorizontalAlignment = HorizontalAlignment.Left;
        page.Children.Add(reset);
    }

    bool speechFilesPresent, cleanupFilesPresent;
    int modelCheck;
    readonly List<Action> refreshRules = [];
    Segmented? styleTabs;
    void StyleChanged() { styleTabs?.Select((int)CleanupStyleNow); foreach (var refresh in refreshNotes) refresh(); }

    RouteSettings Routes => RouteSettings.Load(s.Settings);
    void SaveRoutes(Func<RouteSettings, RouteSettings> change) { change(Routes).Save(s.Settings); foreach (var refresh in refreshNotes) refresh(); }

    // ---- building blocks ----

    void Heading(string title)
    {
        var heading = MurmurStyle.Text(title, "MurmurSettingLabel");
        heading.FontSize = 14; heading.FontWeight = Microsoft.UI.Text.FontWeights.Medium;
        heading.Margin = new Thickness(0, page.Children.Count > 0 ? 28 : 8, 0, 8);
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level2);
        page.Children.Add(heading);
    }

    void Note(string text)
    {
        var note = MurmurStyle.Text(text);
        note.Margin = new Thickness(0, 8, 0, 8);
        page.Children.Add(note);
    }

    static Button Help(string text)
    {
        var tip = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, MaxWidth = 320 };
        // The Mac's questionmark.circle: a 16 px ring with a small ?.
        var mark = new TextBlock { Text = "?", FontSize = 11, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Style = MurmurStyle.Style("MurmurTabOff") };
        var ring = new Border { Width = 16, Height = 16, CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1.2), Style = MurmurStyle.Style("MurmurRuleTopStrong"), Child = mark };
        var help = new Button
        {
            Content = ring, Padding = new Thickness(4), MinWidth = 0, MinHeight = 0,
            Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
            Flyout = new Flyout { Content = tip }, VerticalAlignment = VerticalAlignment.Center
        };
        ToolTipService.SetToolTip(help, text);
        return MurmurStyle.Named(help, "About: " + text);
    }

    /// <summary>The Mac's row: label, (?) help, and the control at the right. A <paramref name="visible"/> description (privacy disclosures) also stays on screen under the label.</summary>
    void Row(string title, string? description, FrameworkElement control, bool visible = false)
    {
        var label = MurmurStyle.Text(title, "MurmurSettingLabel");
        label.VerticalAlignment = VerticalAlignment.Center; label.FontSize = 13;
        var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center, Children = { label } };
        var labels = new StackPanel { Spacing = 4, VerticalAlignment = VerticalAlignment.Center, Children = { line } };
        if (description is not null)
        {
            if (visible) labels.Children.Add(MurmurStyle.Text(description, "MurmurCaption"));
            else line.Children.Add(Help(description));
        }
        var grid = new Grid
        {
            ColumnSpacing = 16, MinHeight = 64, Padding = new Thickness(0, 8, 0, 8),
            ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } },
            Children = { labels, control }
        };
        Grid.SetColumn(control, 1);
        control.VerticalAlignment = VerticalAlignment.Center;
        page.Children.Add(grid);
    }

    /// <summary>A switch backed by a getter and setter instead of a boolean setting (a route choice).</summary>
    ToggleSwitch Toggle(string title, string description, Setting<bool>? setting, bool visible, Func<bool> get, Action<bool> set)
    {
        var toggle = MurmurStyle.Named(new ToggleSwitch { IsOn = get(), OnContent = null, OffContent = null, MinWidth = 0 }, title);
        toggle.Toggled += (_, _) => { if (toggle.IsOn != get()) set(toggle.IsOn); };
        Row(title, description, toggle, visible);
        return toggle;
    }

    ToggleSwitch Toggle(string title, string description, Setting<bool> setting, Action? changed = null, bool visible = false)
    {
        var toggle = MurmurStyle.Named(new ToggleSwitch { IsOn = s.Settings.Get(setting), OnContent = null, OffContent = null, MinWidth = 0 }, title);
        toggle.Toggled += (_, _) => { s.Settings.Set(setting, toggle.IsOn); changed?.Invoke(); };
        refreshRules.Add(() => toggle.IsOn = s.Settings.Get(setting));
        Row(title, description, toggle, visible);
        return toggle;
    }

    void Field(StackPanel fields, string header, string value, string placeholder, Action<string> save)
    {
        var box = MurmurStyle.Named(new TextBox { Header = header, Text = value, PlaceholderText = placeholder }, header);
        box.TextChanged += (_, _) => save(box.Text.Trim());
        fields.Children.Add(box);
    }

    static ComboBox Picker(string title, string[] items, int selected, Action<int> changed)
    {
        var box = MurmurStyle.Named(new ComboBox { Width = 208 }, title);
        foreach (var item in items) box.Items.Add(item);
        box.SelectedIndex = selected;
        box.SelectionChanged += (_, _) => { if (box.SelectedIndex >= 0) changed(box.SelectedIndex); };
        return box;
    }

    void Choice(string title, string? description, string[] items, int selected, Action<int> changed, bool visible = false) =>
        Row(title, description, Picker(title, items, selected, changed), visible);

    /// <summary>A label, then an underline-tab choice with its help text under it (the Mac's Cleanup style, indicator and route pickers).</summary>
    Segmented SegmentedRow(string title, string? help, string[] items, int selected, Action<int> changed, Func<int, string>? note = null)
    {
        Heading(title);
        var tabs = new Segmented(title, items, selected, i => { changed(i); foreach (var refresh in refreshNotes) refresh(); });
        var row = new Grid { ColumnSpacing = 4, ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition { Width = GridLength.Auto } }, Children = { tabs } };
        if (help is not null && note is not null) { var h = Help(help); Grid.SetColumn(h, 1); row.Children.Add(h); }
        page.Children.Add(row);
        if (note is not null)
        {
            var caption = MurmurStyle.Text(note(selected));
            caption.Margin = new Thickness(0, 8, 0, 0);
            refreshNotes.Add(() => caption.Text = note(tabs.SelectedIndex));
            page.Children.Add(caption);
        }
        else if (help is not null) { var caption = MurmurStyle.Text(help); caption.Margin = new Thickness(0, 8, 0, 0); page.Children.Add(caption); }
        return tabs;
    }

    // ---- routes ----

    string TranscriptionNote(TranscriptionRoute route)
    {
        if (route == TranscriptionRoute.Local) return speechFilesPresent ? "Audio stays on this PC. Downloading the model uses the network once. Dictation does not." : "Audio stays on this PC. Download the speech model on this page to use this.";
        var plan = RoutePlan.Make(Routes with { Transcription = route }, true, s.Key);
        return DisclosureText.Summary(plan, ProcessingStage.Transcription)
            ?? "Sends each recording to the address under Custom Provider. Nothing is sent until you enter an address and a model.";
    }

    string CleanupNote(CleanupChoice choice)
    {
        if (choice == CleanupChoice.LocalModel) return cleanupFilesPresent ? "Text stays on this PC." : "Text stays on this PC. Download the cleanup model on this page to use this.";
        var plan = RoutePlan.Make(Routes with { Cleanup = choice }, true, s.Key);
        return DisclosureText.Summary(plan, ProcessingStage.Cleanup)
            ?? "Sends the transcript text to the address under Custom Provider. Nothing is sent until you enter an address and a model.";
    }

    void BuildTranscription()
    {
        Heading("Speech recognition");
        // The model row follows the chosen languages: English uses Parakeet, others the model that covers them (PR #102).
        var speechHost = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        void ShowSpeechRow() { speechRow?.Detach(); speechRow = new ModelRow(s, controller.RequiredSpeechSlot, controller, root, go => { s.Local.Release(); go(); }, UpdateModelRoutes, required: true); speechHost.Content = MurmurStyle.Card(speechRow.Panel); }
        var picker = new DictationLanguagePicker(() => s.Settings.Get(Prefs.DictationLanguages), v => { s.Settings.Set(Prefs.DictationLanguages, v); ShowSpeechRow(); UpdateModelRoutes(); foreach (var refresh in refreshNotes) refresh(); }, () => Routes.Transcription == TranscriptionRoute.Local);
        refreshNotes.Add(picker.Refresh);
        refreshNotes.Add(() => picker.IsEnabled = !controller.IsBusy && !controller.SpeechModelDownloading);
        page.Children.Add(picker.Panel);
        ShowSpeechRow();
        page.Children.Add(speechHost);
        Toggle("Use GPU when available", "Accelerates live words and local cleanup.", Prefs.UseGpuWhenAvailable,
            LocalCleanupRunner.Shared.MemoryPressure, visible: true);
        Heading("Where transcription runs");
        string Runs() => Routes.Transcription == TranscriptionRoute.Local ? TranscriptionNote(TranscriptionRoute.Local) : "Audio is sent to your Custom Provider.";
        var runs = MurmurStyle.Text(Runs());
        runs.Margin = new Thickness(0, 8, 0, 0);
        page.Children.Add(runs);
        refreshNotes.Add(() => runs.Text = Runs());
        var body = page;
        var (advanced, advancedBody) = AdvancedSection("Transcription advanced settings", Routes.Transcription == TranscriptionRoute.Cloud);
        body.Children.Add(advanced);
        page = advancedBody;
        var custom = Toggle("Use a Custom Provider for transcription", "Sends audio to your own OpenAI-compatible endpoint instead of transcribing on this PC.", null, visible: true,
            get: () => Routes.Transcription == TranscriptionRoute.Cloud,
            set: on => SaveRoutes(r => r with { Transcription = on ? TranscriptionRoute.Cloud : TranscriptionRoute.Local }));
        refreshNotes.Add(() => { custom.IsEnabled = !controller.SpeechModelDownloading; custom.IsOn = Routes.Transcription == TranscriptionRoute.Cloud; });
        var providerSection = new StackPanel();
        advancedBody.Children.Add(providerSection);
        page = providerSection;
        BuildProvider(transcription: true);
        var disclosure = MurmurStyle.Text("");
        disclosure.Margin = new Thickness(0, 8, 0, 0);
        providerSection.Children.Add(disclosure);
        page = body;
        void RefreshProvider()
        {
            providerSection.Visibility = ProviderFieldGating.ShowTranscriptionFields(Routes.Transcription) ? Visibility.Visible : Visibility.Collapsed;
            disclosure.Text = TranscriptionNote(TranscriptionRoute.Cloud);
            if (providerSection.Visibility == Visibility.Visible) advanced.IsExpanded = true;
        }
        refreshNotes.Add(RefreshProvider);
        RefreshProvider();
    }

    /// <summary>The Mac's "▸ Advanced" disclosure (advancedButton): the Custom Provider settings live inside; it opens by itself while the provider is in use. Build its rows with <c>page</c> pointed at the returned body.</summary>
    static (Expander Box, StackPanel Body) AdvancedSection(string name, bool open)
    {
        var body = new StackPanel { Spacing = 4 };
        var box = MurmurStyle.Named(new Expander { Header = "Advanced", Content = body, IsExpanded = open, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch, Margin = new Thickness(0, 24, 0, 0) }, name);
        return (box, body);
    }

    CleanupOptions SavedCleanupOptions => ProcessingSettings.Load(s.Settings).Options;
    CleanupStyle CleanupStyleNow => CleanupStyles.Current(Routes.Cleanup, SavedCleanupOptions);

    /// <summary>Users choose only a style; it writes every cleanup flag (<see cref="CleanupStyles.Select"/>).</summary>
    void SetCleanupStyle(CleanupStyle style)
    {
        var (route, options) = CleanupStyles.Select(style, Routes.Cleanup);
        options.Save(s.Settings);
        if (route != Routes.Cleanup) SaveRoutes(r => r with { Cleanup = route });
    }

    /// <summary>Where Natural, Polish and Professional run: the Local model, or the Custom Provider chosen under Advanced. Tidy covers the removed Local rules route.</summary>
    string RunsOnNote(CleanupChoice route) => route == CleanupChoice.CustomAPI
        ? "Your Custom Provider, set up under Advanced. " + CleanupNote(CleanupChoice.CustomAPI)
        : "Local model (this PC), unless you choose a Custom Provider under Advanced. " + CleanupNote(CleanupChoice.LocalModel);

    void BuildCleanup()
    {
        // Polish and Professional run on the Local model too, so the style tabs carry no gating or cloud icon. There are no cleanup switches:
        // every style runs all five edits.
        styleTabs = SegmentedRow("Cleanup style", null, Enum.GetValues<CleanupStyle>().Select(x => x.Label()).ToArray(), (int)CleanupStyleNow,
            i =>
            {
                SetCleanupStyle((CleanupStyle)i);
                foreach (var refresh in refreshRules) refresh();
                StyleChanged();
            }, i => ((CleanupStyle)Math.Max(0, i)).Help());

        var body = page;
        var routeSection = new StackPanel();
        body.Children.Add(routeSection);
        page = routeSection;
        // Tidy never uses a route, so the section is hidden then; the stored route waits for the other styles.
        Heading("Cleanup runs on");
        var runsOn = MurmurStyle.Text(RunsOnNote(Routes.Cleanup));
        runsOn.Margin = new Thickness(0, 8, 0, 0);
        routeSection.Children.Add(runsOn);
        var naturalHelp = MurmurStyle.Text("");
        routeSection.Children.Add(naturalHelp);
        var modelCard = ModelCard(s.CleanupSlot, go => { LocalCleanupRunner.Shared.Shutdown(); go(); }, UpdateModelRoutes);
        routeSection.Children.Add(modelCard);
        page = body;
        page.Children.Add(new Border { Height = 1, Margin = new Thickness(0, 16, 0, 8), Style = MurmurStyle.Style("MurmurRuleLine") });
        var screenContext = Toggle("Use screen context", "AI cleanup also gets the selected text, the clipboard and the focused window’s text, as reference for spelling names and terms. Never read in password fields or from clipboard items marked private. Not used by Tidy. Modes can turn it on or off.", Prefs.ScreenContext);
        Note("Website modes use the focused page in Edge, Chrome, Brave, Vivaldi, Opera, Arc, or Firefox when Windows can read it. App matching still works in other browsers and when the page is unavailable.");
        var (advanced, advancedBody) = AdvancedSection("Cleanup advanced settings", Routes.Cleanup == CleanupChoice.CustomAPI);
        body.Children.Add(advanced);
        page = advancedBody;
        var custom = Toggle("Use a Custom Provider for cleanup", "Sends cleanup to your own OpenAI-compatible endpoint instead of the choice above.", null, visible: true,
            get: () => Routes.Cleanup == CleanupChoice.CustomAPI,
            set: on => { SaveRoutes(r => r with { Cleanup = on ? CleanupChoice.CustomAPI : CleanupChoice.LocalModel }); StyleChanged(); });
        var providerSection = new StackPanel();
        advancedBody.Children.Add(providerSection);
        page = providerSection;
        BuildProvider(transcription: false);
        page = body;
        void RefreshGating()
        {
            var route = Routes.Cleanup;
            var style = CleanupStyleNow;
            routeSection.Visibility = advanced.Visibility = ProviderFieldGating.ShowCleanupRoute(SavedCleanupOptions.UsesRoute) ? Visibility.Visible : Visibility.Collapsed;
            providerSection.Visibility = ProviderFieldGating.ShowCleanupFields(route, SavedCleanupOptions.UsesRoute) ? Visibility.Visible : Visibility.Collapsed;
            if (providerSection.Visibility == Visibility.Visible) advanced.IsExpanded = true;
            custom.IsOn = route == CleanupChoice.CustomAPI;
            runsOn.Text = RunsOnNote(route);
            modelCard.Visibility = route == CleanupChoice.LocalModel ? Visibility.Visible : Visibility.Collapsed;
            // Screen context reaches Polish and Professional, and Natural on the Local model.
            screenContext.IsEnabled = style.NeedsModel() || (style == CleanupStyle.Natural && route == CleanupChoice.LocalModel);
            naturalHelp.Visibility = style == CleanupStyle.Natural ? Visibility.Visible : Visibility.Collapsed;
            naturalHelp.Text = route == CleanupChoice.LocalModel ? "Natural runs the Local model’s one cleanup under Murmur’s guard."
                : "On this route Natural uses built-in rules on this PC. Choose Polish or Professional to use the AI model.";
        }
        refreshNotes.Add(RefreshGating);
        RefreshGating();
    }

    void BuildLearning()
    {
        Toggle("Learn from my corrections", "After a dictation, Murmur watches only that pasted text for about a minute. If you fix a word, such as a name, it can learn the spelling for next time. It never reads password fields, and nothing leaves this PC.", Prefs.LearningEnabled, controller.LearningSettingChanged, visible: true);
        Toggle("Learn only from readable fields", "Murmur first reads the text box through Windows accessibility. If an app does not allow that, it can instead follow the keys you type into it, in memory only, for that one dictation: keys are never saved, logged or sent. Turn this on to use accessibility only.", Prefs.ReadableLearning, visible: true);
    }

    /// <summary>Refreshes whether the model files are installed, for the route notes. The check runs off the UI thread.</summary>
    void UpdateModelRoutes()
    {
        int check = ++modelCheck;
        _ = Task.Run(() =>
        {
            var speechInstalled = s.Local.ModelFilesPresent;
            var cleanupInstalled = LocalCleanupRunner.InstalledStatus() is null;
            s.UI.TryEnqueue(() =>
            {
                if (check != modelCheck) return;
                speechFilesPresent = speechInstalled;
                cleanupFilesPresent = cleanupInstalled;
                foreach (var refresh in refreshNotes) refresh();
            });
        });
    }

    void BuildProvider(bool transcription)
    {
        var fields = new StackPanel { Spacing = 12 };
        var routes = Routes;
        if (transcription)
        {
            Field(fields, "Transcription API base URL", routes.CustomTranscriptionAPIBaseURL, RouteSettings.PlaceholderAPIURL, v => SaveRoutes(x => x with { CustomTranscriptionAPIBaseURL = v }));
            Field(fields, "Transcription model name", routes.CustomTranscriptionModel, RouteSettings.PlaceholderModel, v => SaveRoutes(x => x with { CustomTranscriptionModel = v }));
        }
        else
        {
            Field(fields, "Cleanup API base URL", routes.CustomAPIBaseURL, RouteSettings.PlaceholderAPIURL, v => SaveRoutes(x => x with { CustomAPIBaseURL = v }));
            Field(fields, "Cleanup model name", routes.CustomAPIModel, RouteSettings.PlaceholderModel, v => SaveRoutes(x => x with { CustomAPIModel = v }));
            string[] efforts = ["", "minimal", "low", "medium", "high"];
            var effort = Picker("Reasoning effort", efforts.Select(e => e.Length == 0 ? "None" : e).ToArray(), Math.Max(0, Array.IndexOf(efforts, routes.CustomAPIReasoningEffort)), i => SaveRoutes(x => x with { CustomAPIReasoningEffort = efforts[i] }));
            effort.Header = "Reasoning effort";
            fields.Children.Add(effort);
        }

        fields.Children.Add(MurmurStyle.Text("Any OpenAI-compatible server. A server on this PC (127.0.0.1) needs no key and sends nothing off the PC. Manage keys under Providers.", "MurmurCaption"));
        page.Children.Add(MurmurStyle.Named(fields, transcription ? "Custom transcription provider" : "Custom cleanup provider"));
    }

    void BuildKeys()
    {
        Heading("API Keys");
        Note("API keys stay on this PC, outside settings and History.");
        KeyRow("Custom transcription key", ProviderID.CustomTranscription, () => Routes.CustomTranscriptionAPIBaseURL);
        KeyRow("Custom cleanup key", ProviderID.CustomCleanup, () => Routes.CustomAPIBaseURL);
    }

    /// <param name="also">A second provider that shares this key and address (Meetings' "same provider" switch); saved, checked and removed together.</param>
    void KeyRow(string header, ProviderID provider, Func<string> address, ProviderID? also = null)
    {
        var box = MurmurStyle.Named(new PasswordBox { PlaceholderText = "Enter API key" }, header);
        var result = MurmurStyle.Text("", "MurmurCaption");
        AutomationProperties.SetLiveSetting(result, AutomationLiveSetting.Polite);
        void Refresh() { try { result.Text = s.Credentials.Exists(provider) && (also is not { } other || s.Credentials.Exists(other)) ? "A key is saved." : KeyText.None; } catch (CredentialException) { result.Text = KeyText.Unreadable; } }
        Refresh();
        var save = MurmurStyle.Named(new Button { Content = "Save" }, "Save " + header);
        save.Click += (_, _) =>
        {
            if (APIKey.Create(box.Password) is not { } key) { result.Text = KeyText.Invalid; return; }
            try
            {
                CustomAPIKeyBinding.Save(key, address(), s.Settings, s.Credentials, provider);
                if (also is { } second) CustomAPIKeyBinding.Save(key, address(), s.Settings, s.Credentials, second);
                box.Password = ""; result.Text = KeyText.Saved;
            }
            catch (ProviderException e) { result.Text = e.Error.UserMessage; }
            catch (CredentialException) { result.Text = KeyText.StoreFailed; }
        };
        var validate = MurmurStyle.Named(new Button { Content = "Validate" }, "Validate " + header);
        validate.Click += async (_, _) =>
        {
            APIKey? key = APIKey.Create(box.Password);
            try { key ??= CustomAPIKeyBinding.Read(address(), s.Settings, s.Credentials, provider); }
            catch (Exception e) when (e is CredentialException or ProviderException) { result.Text = KeyText.Unreadable; return; }
            result.Text = KeyText.Checking;
            result.Text = await KeyCheck.RunAsync(provider, key, address());
        };
        var remove = MurmurStyle.Named(new Button { Content = "Remove" }, "Remove " + header);
        remove.Click += (_, _) =>
        {
            try
            {
                foreach (var id in also is { } second ? new[] { provider, second } : [provider])
                { s.Credentials.Delete(id); CustomAPIKeyBinding.Clear(s.Settings, id); }
                result.Text = KeyText.Removed;
            }
            catch (CredentialException) { result.Text = KeyText.RemoveFailed; }
        };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { save, validate, remove } };
        page.Children.Add(MurmurStyle.Card(new StackPanel
        {
            Spacing = 8, Children = { MurmurStyle.Text(header, "BodyStrongTextBlockStyle"), box, result, buttons }
        }));
    }

    void BuildRecording()
    {
        Heading("Shortcut");
        var spec = s.Settings.Get(Prefs.Shortcut);
        string[] labels = ["Right Ctrl", "Right Alt", "Right Shift", "Custom key"];
        int preset = Array.IndexOf(ShortcutSpec.Presets, spec);
        var presets = Picker("Dictation shortcut", labels, preset >= 0 ? preset : spec.StartsWith("custom:") ? 3 : 0, i =>
        {
            if (i >= ShortcutSpec.Presets.Length) return;
            s.Settings.Set(Prefs.Shortcut, ShortcutSpec.Presets[i]);
            controller.ReloadShortcuts();
        });
        Row("Dictation shortcut", "Hold the shortcut to record and release to stop. Escape cancels.", presets);
        var record = MurmurStyle.Named(new Button { Content = "Record key" }, "Record custom dictation key");
        var recorded = MurmurStyle.Text(spec.StartsWith("custom:") ? ShortcutSpec.Label(spec) : "", "MurmurCaption");
        record.Click += async (_, _) =>
        {
            record.IsEnabled = false;
            recorded.Text = "Press a key (Esc cancels)…";
            var vk = await controller.RecordNextKey();
            string? conflict = vk == 0 ? null : VoiceEditSettings.VoiceEditConflict(s.Settings.Get(Prefs.VoiceEditShortcut), new EditChord(vk, 0), spec => VoiceEditBinding.Parse(spec, 0), 0);
            if (vk != 0 && conflict is null)
            {
                s.Settings.Set(Prefs.Shortcut, ShortcutSpec.Custom(vk));
                controller.ReloadShortcuts();
                presets.SelectedIndex = 3;
            }
            var current = s.Settings.Get(Prefs.Shortcut);
            recorded.Text = conflict ?? (current.StartsWith("custom:") ? ShortcutSpec.Label(current) : "");
            record.IsEnabled = true;
        };
        presets.SelectionChanged += (_, _) => { if (presets.SelectedIndex is >= 0 and < 3) recorded.Text = ""; };
        Row("Custom key", null, new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { recorded, record } });
        BuildVoiceEdit();
        Toggle("Press once to start, again to stop", "Holding still works: release to stop. Off means hold to record.", Prefs.PressToToggle);

        Heading("Audio");
        List<AudioDevice> devices = [];
        try { devices = [.. AudioCapture.ListDevices()]; } catch (Exception) { /* no audio service: only the default is offered */ }
        var device = s.Settings.Get(Prefs.InputDeviceUID);
        var picker = Picker("Microphone", ["System default", .. devices.Select(d => d.Name)],
            Math.Max(0, devices.FindIndex(d => d.Id == device) + 1), i => s.Settings.Set(Prefs.InputDeviceUID, i == 0 ? "" : devices[i - 1].Id));
        picker.IsEnabled = devices.Count > 0;
        Row("Microphone", "Choose the audio input Murmur uses for dictation.", picker);
        Toggle("Start and stop sounds", "Play a short sound when recording starts or stops.", Prefs.RecordingSounds);

        Heading("Live words");
        page.Children.Add(ModelCard(s.LiveWordsSlot, go => go(), UpdateModelRoutes));
        Toggle("Show live words while speaking", "Shows the words in the indicator as you speak. Needs the live words download.", Prefs.LiveWords);
        Toggle("Show live words on cloud routes", "Also shows live words while transcription runs in the cloud. Off by default.", Prefs.LiveWordsOnCloud);
    }

    void BuildInsertion()
    {
        Toggle("Insert at the cursor", "When off, the dictation is saved and shown with a Copy button. Ctrl+Win+Shift+V pastes the last dictation.", Prefs.AutomaticInsertion);
        Toggle("Add a leading space when needed", "Separates dictation from existing text at the cursor.", Prefs.IntelligentLeadingSpace);
    }

    Button restore = null!, delete = null!;

    void BuildData()
    {
        Heading("Transcript history");
        Choice("Keep history", HistoryModes.OffDisclosure, ["Save on this PC", "Off"],
            s.Settings.Get(Prefs.HistoryMode) == HistoryMode.On ? 0 : 1,
            i => { s.Settings.Set(Prefs.HistoryMode, i == 0 ? HistoryMode.On : HistoryMode.Off); s.ApplyHistoryMode(); controller.Meetings.SetPersists(i == 0); }, visible: true);
        var retentions = Enum.GetValues<HistoryRetention>();
        ComboBox keepFor = null!;
        keepFor = Picker("Keep transcripts for", retentions.Select(r => r.Label()).ToArray(), Array.IndexOf(retentions, s.Settings.Get(Prefs.Retention)), async i =>
        {
            if (!await ChooseRetention(retentions[i])) keepFor.SelectedIndex = Array.IndexOf(retentions, s.Settings.Get(Prefs.Retention));
        });
        Row("Keep transcripts for", null, keepFor);
        historyCapWarning.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        page.Children.Add(historyCapWarning);
        RefreshHistoryCapWarning();

        Heading("Your data");
        var backup = MurmurStyle.Named(new Button { Content = "Back Up…" }, "Back up Murmur data");
        backup.Click += async (_, _) => await Backup();
        restore = MurmurStyle.Named(new Button { Content = "Restore…" }, "Restore Murmur backup");
        restore.Click += async (_, _) => await Restore();
        delete = MurmurStyle.Named(new Button { Content = "Delete All Data…" }, "Delete all Murmur data");
        delete.Click += async (_, _) => await DeleteAll();
        Row("Backup and restore", "Save History, the dictionary and settings to a Murmur Backup folder. API keys and audio are excluded. Restore keeps your current provider routes and History time limit.", new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 8, Children = { restore, backup }
        }, visible: true);
        Row("Delete all data", "Deletes History, settings and credentials from this PC. Downloaded models stay.", delete, visible: true);
        page.Children.Add(status);
    }

    /// <summary>Asks first when the new period would delete something (app/Controller.swift applySettings). False: nothing changed.</summary>
    async Task<bool> ChooseRetention(HistoryRetention next)
    {
        if (next == s.Settings.Get(Prefs.Retention)) return true; // also the picker going back after Cancel
        int transcripts, expiredMeetings;
        try
        {
            transcripts = s.Store.Expired(next).Count;
            expiredMeetings = next.Cutoff(DateTime.UtcNow) is { } cutoff ? controller.Meetings.Expired(cutoff).Count : 0;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or RetentionError or StoreError)
        {
            ShowStatus("Could not review History. The retention period was not changed.", false);
            await Task.Yield(); // the picker is still reporting this choice
            return false;
        }
        if (transcripts + expiredMeetings > 0 && !await Confirm(HistoryText.ExpiryQuestion(transcripts, expiredMeetings), HistoryText.ExpiryDetail, "Apply and Delete")) return false;
        s.Settings.Set(Prefs.Retention, next);
        controller.PurgeExpired();
        return true;
    }

    void RefreshHistoryCapWarning()
    {
        historyCapWarning.Text = controller.HistoryCapWarning ?? "";
        historyCapWarning.Visibility = controller.HistoryCapWarning is null ? Visibility.Collapsed : Visibility.Visible;
    }

    void ShowStatus(string message, bool succeeded)
    {
        status.Severity = succeeded ? InfoBarSeverity.Success : InfoBarSeverity.Error;
        status.Message = message;
        status.IsOpen = true;
    }

    async Task<string?> PickFolder()
    {
        var picker = new FolderPicker { SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
        picker.FileTypeFilter.Add("*");
        InitializeWithWindow.Initialize(picker, hwnd());
        return (await picker.PickSingleFolderAsync())?.Path;
    }

    async Task<bool> Confirm(string title, string body, string action)
    {
        var dialog = new ContentDialog { XamlRoot = root(), Title = title, Content = new TextBlock { Text = body, TextWrapping = TextWrapping.Wrap }, PrimaryButtonText = action, CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close };
        return await MurmurStyle.Named(dialog, title).ShowAsync() == ContentDialogResult.Primary;
    }

    async Task Backup()
    {
        if (await PickFolder() is not { } parent) return;
        try { DataBackup.Export(s.Locations, s.Settings.Snapshot(), Path.Combine(parent, "Murmur Backup")); ShowStatus("Backup saved in the Murmur Backup folder.", true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or RetentionError or StoreError) { ShowStatus("Backup failed: " + e.Message, false); }
    }

    async Task Restore()
    {
        if (await PickFolder() is not { } folder) return;
        if (!File.Exists(Path.Combine(folder, DataBackup.SettingsFile)) && Directory.Exists(Path.Combine(folder, "Murmur Backup"))) folder = Path.Combine(folder, "Murmur Backup");
        try
        {
            var backup = DataBackup.ReadSettings(folder);
            if (!await Confirm("Restore this backup?", HistoryText.RestoreDetail(s.Settings.Get(Prefs.Retention)), "Restore")) return;
            var current = s.Settings.Snapshot();
            var merged = DataBackup.Merged(backup, current);
            DataBackup.Restore(folder, s.Locations);
            foreach (var key in current.Keys.Where(k => !merged.ContainsKey(k))) s.Settings.Remove(key);
            foreach (var (key, value) in merged) s.Settings.Set(key, value);
            s.History.ClearSessionOnly(); s.ReopenData(); controller.ResetMeetings(); controller.ReloadShortcuts();
            Rebuild();
            restore.Focus(FocusState.Programmatic);
            ShowStatus("Backup restored.", true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or RetentionError or StoreError) { ShowStatus("Restore failed: " + e.Message, false); }
    }

    async Task DeleteAll()
    {
        if (!await Confirm(DeleteAllDataText.Title, DeleteAllDataText.Body, "Delete all")) return;
        var report = DataWipe.DeleteAllData(s.Locations, () =>
        {
            var removed = new List<string>();
            foreach (var provider in new[] { ProviderID.CustomTranscription, ProviderID.CustomCleanup, ProviderID.CustomAPI })
            {
                if (s.Credentials.Exists(provider)) removed.Add(provider.DisplayName());
                s.Credentials.Delete(provider);
                CustomAPIKeyBinding.Clear(s.Settings, provider);
            }
            s.Credentials.DeleteAll();
            return removed;
        }, s.Settings);
        s.History.ClearSessionOnly();
        s.ReopenData();
        controller.ResetMeetings();
        controller.TipCards.Reset();
        Rebuild();
        delete.Focus(FocusState.Programmatic);
        ShowStatus(report.Succeeded ? "All Murmur data was deleted." : "Some data could not be deleted: " + string.Join(" ", report.Failures), report.Succeeded);
    }
}
