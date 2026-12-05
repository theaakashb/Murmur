using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Murmur.Core;

namespace Murmur.App;

/// <summary>The Terms, the model licences and the acceptance line (words: GuideText; the owner's final text replaces the placeholders there).</summary>
internal static class TermsDialogs
{
    /// <summary>Murmur's blue for the dialog's default button, not the Windows accent colour.</summary>
    static ContentDialog Blue(ContentDialog d)
    {
        var accent = new Microsoft.UI.Xaml.Media.SolidColorBrush(Windows.UI.Color.FromArgb(255, 77, 111, 240));
        foreach (var key in new[] { "AccentButtonBackground", "AccentButtonBackgroundPointerOver", "AccentButtonBackgroundPressed" }) d.Resources[key] = accent;
        return d;
    }

    /// <summary>The dialog text scrolls inside what the window leaves (title and buttons need about 200 px), so it stays readable at the smallest window.</summary>
    static double Fit(XamlRoot? root) => root is null ? 420 : Math.Clamp(root.Size.Height - 220, 120, 520);

    public static StackPanel TermsContent(Action? openLicences = null)
    {
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(MurmurStyle.Text(GuideText.TermsIntro, "MurmurDescription"));
        foreach (var (heading, body) in GuideText.TermsBody)
        {
            var t = new TextBlock { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, Style = MurmurStyle.Style("MurmurDescription") };
            t.Inlines.Add(new Run { Text = heading + " ", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
            var at = body.IndexOf(GuideText.LicencesToken, StringComparison.Ordinal);
            if (at < 0 || openLicences is null) t.Inlines.Add(new Run { Text = body });
            else
            {
                t.Inlines.Add(new Run { Text = body[..at] });
                var link = new Hyperlink { Foreground = new Microsoft.UI.Xaml.Media.SolidColorBrush(Windows.UI.Color.FromArgb(255, 77, 111, 240)) };
                link.Inlines.Add(new Run { Text = GuideText.LicencesToken });
                link.Click += (_, _) => openLicences();
                t.Inlines.Add(link);
                t.Inlines.Add(new Run { Text = body[(at + GuideText.LicencesToken.Length)..] });
            }
            panel.Children.Add(t);
        }
        return panel;
    }

    /// <summary>The model list, the Liquid AI note and the full licence and attribution text of every downloadable model, as the download confirmations show them (the CC BY attributions stay reachable from here).</summary>
    public static StackPanel LicencesContent(AppServices s)
    {
        var panel = new StackPanel { Spacing = 8 };
        foreach (var line in GuideText.LicenceList) panel.Children.Add(MurmurStyle.Text(line, "MurmurDescription"));
        panel.Children.Add(MurmurStyle.Text(GuideText.LfmNote, "MurmurCaption"));
        panel.Children.Add(MurmurStyle.Text(GuideText.LicencesAttribution, "MurmurCaption"));
        foreach (var slot in new[] { s.SpeechSlot, s.TdtSlot, s.WhisperSlot, s.CleanupSlot })
            if (slot.License is { } license)
            {
                var t = new TextBlock { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, Style = MurmurStyle.Style("MurmurCaption"), Margin = new Thickness(0, 6, 0, 0) };
                t.Inlines.Add(new Run { Text = slot.Facts.DisplayName + "\n", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
                t.Inlines.Add(new Run { Text = slot.Facts.LicenseNotice ?? ModelFacts.LicenseText(license) });
                panel.Children.Add(t);
            }
        return panel;
    }

    static async Task Show(XamlRoot? root, string title, UIElement body, string close = "Close", string? primary = null)
    {
        if (root is null) return;
        var dialog = new ContentDialog { XamlRoot = root, Title = title, Content = new ScrollViewer { Content = body, MaxHeight = Fit(root), Padding = new Thickness(0, 0, 12, 0) }, CloseButtonText = close, PrimaryButtonText = primary ?? "", DefaultButton = ContentDialogButton.None };
        await Blue(MurmurStyle.Named(dialog, title)).ShowAsync();
    }

    /// <summary>One dialog at a time in WinUI: the licence link closes the Terms and opens the list.</summary>
    public static async Task ShowTerms(XamlRoot? root, AppServices s)
    {
        if (root is null) return;
        bool licences = false;
        ContentDialog? dialog = null;
        dialog = new ContentDialog { XamlRoot = root, Title = GuideText.TermsTitle, Content = new ScrollViewer { Content = TermsContent(() => { licences = true; dialog!.Hide(); }), MaxHeight = Fit(root), Padding = new Thickness(0, 0, 12, 0) }, CloseButtonText = "Close", DefaultButton = ContentDialogButton.None };
        await Blue(MurmurStyle.Named(dialog, GuideText.TermsTitle)).ShowAsync();
        if (licences) await ShowLicences(root, s);
    }
    public static Task ShowLicences(XamlRoot? root, AppServices s) => Show(root, GuideText.LicencesTitle, LicencesContent(s));
    public static Task ShowSources(XamlRoot? root) => Show(root, GuideText.SourcesTitle, MurmurStyle.Text(GuideText.SourcesBody, "MurmurDescription"), GuideText.SourcesClose);

    /// <summary>"By continuing, you accept the Terms and model licences." with both as links.</summary>
    public static TextBlock AcceptLine(Func<XamlRoot?> root, AppServices s, double size = 12)
    {
        var t = new TextBlock { TextWrapping = TextWrapping.Wrap, FontSize = size, Style = MurmurStyle.Style("MurmurCaption") };
        t.FontSize = size;
        Hyperlink Link(string text, Func<Task> open) { var h = new Hyperlink { Foreground = new Microsoft.UI.Xaml.Media.SolidColorBrush(Windows.UI.Color.FromArgb(255, 77, 111, 240)) }; h.Inlines.Add(new Run { Text = text }); h.Click += async (_, _) => await open(); return h; }
        t.Inlines.Add(new Run { Text = GuideText.TermsAcceptBefore });
        t.Inlines.Add(Link(GuideText.TermsLink, () => ShowTerms(root(), s)));
        t.Inlines.Add(new Run { Text = GuideText.TermsAcceptMiddle });
        t.Inlines.Add(Link(GuideText.LicencesLink, () => ShowLicences(root(), s)));
        t.Inlines.Add(new Run { Text = GuideText.TermsAcceptAfter });
        return t;
    }

    /// <summary>Before any model download that does not come from the guide: the acceptance, once. False when the user declines.</summary>
    public static async Task<bool> Ensure(XamlRoot? root, AppServices s)
    {
        var guide = new WelcomeGuide(s.Settings);
        if (guide.TermsAccepted) return true;
        if (root is null) return false;
        // One dialog at a time in WinUI, so the Terms and licences open inside this one.
        var body = new StackPanel { Spacing = 10, Children = { MurmurStyle.Text(GuideText.TermsAcceptPlain, "MurmurDescription"),
            new Expander { Header = GuideText.TermsTitle, Content = TermsContent(), HorizontalAlignment = HorizontalAlignment.Stretch },
            new Expander { Header = GuideText.LicencesTitle, Content = LicencesContent(s), HorizontalAlignment = HorizontalAlignment.Stretch } } };
        var dialog = new ContentDialog { XamlRoot = root, Title = GuideText.TermsTitle, Content = new ScrollViewer { Content = body, MaxHeight = Fit(root) }, PrimaryButtonText = GuideText.Accept, CloseButtonText = GuideText.NotNow, DefaultButton = ContentDialogButton.Primary };
        if (await Blue(MurmurStyle.Named(dialog, GuideText.TermsTitle)).ShowAsync() != ContentDialogResult.Primary) return false;
        guide.AcceptTerms(DateTimeOffset.UtcNow);
        return true;
    }
}
