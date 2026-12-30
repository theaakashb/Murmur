using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Murmur.Core;

namespace Murmur.App;

/// <summary>Kept meeting audio in the detail: the player bar, Delete Audio and the play button of each line (MeetingPlayerBar and LinePlayButton in app/MeetingsUI.swift).</summary>
internal sealed partial class MeetingsView
{
    /// <summary>What follows the audio in the detail now shown. Playing runs these and never redraws the page.</summary>
    readonly List<Action> playback = [];

    void RefreshPlayback() { foreach (var refresh in playback) refresh(); }

    /// <summary>A bare play button that turns into Pause while <paramref name="plays"/> is true.</summary>
    Button PlayButton(Func<bool> plays, Action play, string playName, string pauseName, double size)
    {
        var icon = new FontIcon { Glyph = "\uE768", FontSize = size, Style = MurmurStyle.Style("MurmurAccentIcon") };
        var button = MurmurStyle.Named(new Button
        {
            Content = icon, Width = size * 2 + 4, Height = size * 2, MinWidth = 0, MinHeight = 0, Padding = new Thickness(0), BorderThickness = new Thickness(0), VerticalAlignment = VerticalAlignment.Center,
            Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent)
        }, playName);
        ToolTipService.SetToolTip(button, playName);
        bool shown = false;
        button.Click += (_, _) => { if (plays()) Recorder.Player.Pause(); else play(); };
        playback.Add(() =>
        {
            if (plays() == shown) return;
            shown = !shown;
            icon.Glyph = shown ? "\uE769" : "\uE768";
            AutomationProperties.SetName(button, shown ? pauseName : playName);
            ToolTipService.SetToolTip(button, shown ? pauseName : playName);
        });
        return button;
    }

    /// <summary>The element with the line's play button before it; the element alone when the meeting has no audio.</summary>
    FrameworkElement WithPlay(Meeting m, MeetingLine line, FrameworkElement element)
    {
        if (!Recorder.Kept.ContainsKey(m.Id)) return element;
        var play = PlayButton(() => Recorder.Player.Plays(m.Id, line.Start, line.End), () => Recorder.Play(m.Id, line.Start), "Play from " + MeetingExport.Clock(line.Start), "Pause", 10);
        element.VerticalAlignment = VerticalAlignment.Center;
        return new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Top, Children = { play, element } };
    }

    /// <summary>Play, pause and a slider for the whole meeting, then what the audio takes on disk and how to delete it.</summary>
    void PlayerSection(StackPanel panel, Meeting m)
    {
        if (!Recorder.Kept.ContainsKey(m.Id)) return;
        var player = Recorder.Player;
        bool Loaded() => player.Meeting == m.Id;
        var play = PlayButton(() => Loaded() && player.IsPlaying, () => Recorder.Play(m.Id), "Play the meeting’s audio", "Pause the meeting’s audio", 16);
        var slider = MurmurStyle.Named(new Slider { MaxWidth = 360, IsThumbToolTipEnabled = false, VerticalAlignment = VerticalAlignment.Center }, "Position in the meeting’s audio");
        var clock = Mono("");
        clock.VerticalAlignment = VerticalAlignment.Center;
        bool following = false;
        slider.ValueChanged += (_, e) => { if (!following && Math.Abs(e.NewValue - player.Time) > 0.05) player.Seek(e.NewValue); };
        void Follow()
        {
            double time = Loaded() ? player.Time : 0, length = Loaded() && player.Seconds > 0 ? player.Seconds : m.Seconds;
            following = true;
            slider.Maximum = Math.Max(1, Math.Max(length, time));
            slider.Value = time;
            slider.IsEnabled = Loaded();
            following = false;
            clock.Text = $"{MeetingExport.Clock(time)} / {MeetingExport.Clock(length)}";
        }
        Follow();
        playback.Add(Follow);
        var bar = new Grid { ColumnSpacing = 12, ColumnDefinitions = { new ColumnDefinition { Width = GridLength.Auto }, new ColumnDefinition { MaxWidth = 360 }, new ColumnDefinition { Width = GridLength.Auto } }, Children = { play, slider, clock } };
        Grid.SetColumn(slider, 1); Grid.SetColumn(clock, 2);
        panel.Children.Add(bar);

        var size = Lede("");
        size.VerticalAlignment = VerticalAlignment.Center;
        void Size() => size.Text = $"Audio kept on this PC · {HistoryCap.Megabytes(Recorder.Kept.GetValueOrDefault(m.Id))}";
        Size();
        playback.Add(Size); // smaller once it is compressed
        panel.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Children = { size, Btn("Delete Audio…", () => _ = ConfirmDeleteAudio(m), plain: true) } });
    }

    async Task ConfirmDeleteAudio(Meeting m)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = root(), Title = "Delete this meeting’s audio?", Content = new TextBlock { Text = "The transcript and notes stay. This cannot be undone.", TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = "Delete Audio", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close
        };
        if (await MurmurStyle.Named(dialog, "Delete this meeting’s audio").ShowAsync() == ContentDialogResult.Primary) Recorder.DeleteAudio(m.Id);
    }
}
