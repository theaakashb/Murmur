// Port of app/Meetings.swift.
using System.Globalization;
using System.Text;
using System.Text.Json.Serialization;

namespace Murmur.Core;

public sealed record MeetingLine(int Id, MeetingStream Stream, double Start, double End, string Text)
{
    public string? Shown { get; set; }
    public bool? LocalFallback { get; init; }
    public int? Speaker { get; set; }
    public double[][]? Words { get; set; }
    [JsonIgnore] public bool IsHidden => Shown == "";
    [JsonIgnore] public string VisibleText => Shown ?? Text;
}

public sealed partial record Meeting : IRetainedHistoryItem
{
    public required string Id { get; init; }
    [JsonConverter(typeof(SwiftDateConverter))] public required DateTime RecordedAt { get; init; }
    public required MeetingSource Source { get; set; }
    public double Seconds { get; set; }
    public List<MeetingLine> Lines { get; set; } = [];
    public string MyNotes { get; set; } = "";
    public List<double> Gaps { get; init; } = [];
    public bool Finished { get; set; }
    public string? TranscribedBy { get; init; }
    public MeetingNotes? Notes { get; set; }
    public MeetingNotes? LectureNotes { get; set; }
    public SpeakerSeparation? Speakers { get; set; }

    [JsonIgnore] public string Title => Notes?.Title ?? DefaultTitle;
    [JsonIgnore] public string DefaultTitle
    {
        get
        {
            var date = RecordedAt.ToLocalTime();
            var label = Source.MicOnly ? "Meeting notes" : Source.AllApps ? "Meeting" : $"Meeting with {Source.Name}";
            return $"{label}, {date:d} {date:t}";
        }
    }

    public bool Matches(string query, DateTime? from = null, DateTime? through = null, TimeZoneInfo? zone = null)
    {
        var date = TimeZoneInfo.ConvertTimeFromUtc(SwiftDate.Normalize(RecordedAt), zone ?? TimeZoneInfo.Local).Date;
        if (from is { } start && date < start.Date || through is { } end && date > end.Date) return false;
        query = SwiftText.TrimWhitespaceAndNewlines(query);
        if (query.Length == 0) return true;
        var needle = SearchText(query);
        var details = new[] { Notes, LectureNotes }.OfType<MeetingNotes>().SelectMany(notes =>
            new[] { notes.Title, notes.Summary }.Concat(notes.KeyPoints.Concat(notes.Decisions).Concat(notes.Actions)
                .Select(item => string.Join(" · ", new[] { item.Text, item.Owner, item.Due }.Where(value => !string.IsNullOrEmpty(value))))));
        return details.Concat(Lines.Select(line => line.VisibleText)).Concat([Title, Source.Name, MyNotes]).OfType<string>()
            .Any(text => SearchText(text).Contains(needle, StringComparison.Ordinal));
    }

    static string SearchText(string text)
    {
        // Invariant globalization does not implement CompareOptions.IgnoreNonSpace.
        var output = new StringBuilder(text.Length);
        foreach (int scalar in SwiftText.CanonicalDecomposition(SwiftText.Lowercased(text)))
        {
            var rune = new Rune(scalar);
            if (Rune.GetUnicodeCategory(rune) is not (UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark))
                output.Append(rune);
        }
        return output.ToString();
    }

    public void DropWordTimes() { foreach (var line in Lines) line.Words = null; }

    public void MarkNotesOutdated(bool meetingNotes = true)
    {
        if (LectureNotes is { } lecture) LectureNotes = lecture with { Outdated = true };
        if (meetingNotes && Notes is { } notes) Notes = notes with { Outdated = true };
    }

    public void Insert(MeetingStream stream, double start, double end, string text, bool localFallback = false, double[][]? words = null)
    {
        text = SwiftText.TrimWhitespaceAndNewlines(text);
        if (text.Length == 0) return;
        var line = new MeetingLine(Lines.Select(item => item.Id).DefaultIfEmpty().Max() + 1, stream, start, end, text)
        {
            LocalFallback = localFallback ? true : null,
            Words = words?.Length == MeetingEcho.Split(text).Length ? words : null,
        };
        int index = Lines.FindIndex(item => item.Start > start || item.Start == start && item.Stream == MeetingStream.Them && stream == MeetingStream.Me);
        Lines.Insert(index < 0 ? Lines.Count : index, line);
        Seconds = Math.Max(Seconds, end);
        MeetingEcho.Apply(Lines, start - MeetingEcho.Window - 30, end + MeetingEcho.Window + 30);
    }
}

public static class MeetingEcho
{
    public const int MinimumRun = 3;
    public const double Window = 3;
    internal static string[] Split(string text)
    {
        var words = new List<string>();
        int start = 0, index = 0;
        foreach (var c in SwiftText.Characters(text))
        {
            if (SwiftText.IsWhitespace(c))
            {
                if (start < index) words.Add(text[start..index]);
                start = index + c.Length;
            }
            index += c.Length;
        }
        if (start < index) words.Add(text[start..index]);
        return words.ToArray();
    }

    static string[] Words(string text) => Split(SwiftText.Lowercased(text))
        .Select(word => string.Concat(SwiftText.Characters(word).Where(c => SwiftText.IsLetter(c) || SwiftText.IsNumber(c)))).ToArray();

    public static string? Shown(string text, IEnumerable<string> them)
    {
        var mine = Words(text);
        var theirs = them.Select(Words).Where(words => words.Length > 0).ToArray();
        var hidden = new bool[mine.Length];
        for (int start = 0; start < mine.Length; start++)
        {
            if (mine[start].Length == 0) continue;
            foreach (var other in theirs)
            for (int j = 0; j < other.Length; j++)
            {
                int length = 0;
                while (start + length < mine.Length && j + length < other.Length &&
                    mine[start + length].Length > 0 && SwiftText.CharEquals(mine[start + length], other[j + length])) length++;
                if (length >= MinimumRun) Array.Fill(hidden, true, start, length);
            }
        }
        return hidden.Contains(true) ? string.Join(' ', Split(text).Where((_, index) => !hidden[index])) : null;
    }

    public static void Apply(IEnumerable<MeetingLine> lines, double from, double to)
    {
        var them = lines.Where(line => line.Stream == MeetingStream.Them).ToArray();
        foreach (var me in lines.Where(line => line.Stream == MeetingStream.Me && line.Start >= from && line.Start <= to))
            me.Shown = Shown(me.Text, them.Where(line => line.End >= me.Start - Window && line.Start <= me.End + Window).Select(line => line.Text));
    }
}

public sealed record ChunkText(string Text, bool LocalFallback = false, double[][]? Words = null);

public enum MeetingTranscription { Local, Cloud }
public abstract record MeetingCloudResult
{
    public sealed record Text(string Value) : MeetingCloudResult;
    public sealed record NoSpeech : MeetingCloudResult;
    public sealed record Failed : MeetingCloudResult;
}

public static class MeetingRoute
{
    public static MeetingTranscription Load(ISettingsStore settings) =>
        settings.Get("meetingTranscription") as string == "cloud" ? MeetingTranscription.Cloud : MeetingTranscription.Local;

    public static Func<string, CancellationToken, Task<ChunkText?>> Transcriber(
        Func<string, CancellationToken, Task<MeetingCloudResult>>? cloud, Func<string, CancellationToken, Task<ChunkText?>> local) =>
        async (path, token) =>
        {
            if (cloud is null) return await local(path, token).ConfigureAwait(false);
            return await cloud(path, token).ConfigureAwait(false) switch
            {
                MeetingCloudResult.Text text => new(text.Value),
                MeetingCloudResult.NoSpeech => new(""),
                _ => await local(path, token).ConfigureAwait(false) is { } fallback ? fallback with { LocalFallback = true } : null,
            };
        };

    public const double MegabytesPerStreamHour = 115.2;
    public static string CloudNote(string provider, string host) =>
        $"Meetings send all of their audio, including other participants’ voices, to {provider} at {host}: up to about 230 MB an hour with both streams. Long meetings can cost significantly. The price depends on the provider and model. If a part fails, it is transcribed on this PC instead and marked. The meeting stays on the cloud route.";
}

public sealed class StreamWatch(double now)
{
    public const double StallAfter = 3, RebuildEvery = 3;
    public enum Action { None, Stalled, Rebuild, Recovered }
    long lastCount;
    double lastProgress = now, lastRebuild = double.NegativeInfinity;
    public double? StalledSince { get; private set; }

    public (Action Kind, double After) Update(long count, double now, bool idle = false)
    {
        if (count > lastCount || idle)
        {
            lastCount = Math.Max(lastCount, count);
            lastProgress = now;
            if (StalledSince is not { } since) return (Action.None, 0);
            StalledSince = null;
            return (Action.Recovered, now - since);
        }
        if (now - lastProgress < StallAfter) return (Action.None, 0);
        if (StalledSince is not null) return (now - lastRebuild >= RebuildEvery ? Action.Rebuild : Action.None, 0);
        StalledSince = lastProgress;
        return (Action.Stalled, 0);
    }

    public void Rebuilt(double now) { lastCount = 0; lastRebuild = now; }
}

public sealed class MeterScale
{
    public const double Floor = 0.05, Decay = 0.97;
    double reference = Floor;
    public double Display(double level)
    {
        reference = Math.Max(level, Math.Max(reference * Decay, Floor));
        return Math.Min(1, Math.Sqrt(Math.Max(0, level) / reference));
    }
}

public static class MeetingLimits
{
    public const double TickInterval = 0.15, Cap = 3 * 3600, Warning = Cap - 600, AskEnded = 300, StopSilent = 600, Behind = 120, SilenceLevel = 0.02;
    public enum Action { None, WarnCap, StopCap, AskEnded, StopSilent }
    public static Action Check(double elapsed, double silentFor) =>
        elapsed >= Cap ? Action.StopCap : silentFor >= StopSilent ? Action.StopSilent :
        elapsed >= Warning ? Action.WarnCap : silentFor >= AskEnded ? Action.AskEnded : Action.None;
}

/// <summary>Watches the call's audio tap for silence (app/Meetings.swift SystemAudioWatch). A capture that Windows blocks can
/// yield zeros, but so does a call where nobody has spoken yet or that is muted, so silence alone cannot tell a blocked capture
/// from a quiet call: the notice states the condition and never switches the recording on its own. Once any non-zero sample has
/// arrived the capture clearly works, so the watch latches <see cref="Heard"/> for the rest of the meeting and does not arm
/// again after a tap rebuild (an output-device change such as a headset entering call mode).</summary>
public sealed class SystemAudioWatch
{
    /// <summary>Seconds of playing audio with no non-zero sample before the user is told.</summary>
    public const double SilenceAfter = 5;
    public const string NoAudioMessage = "No call audio yet. If someone in the call is talking, Windows may be blocking Murmur from capturing it, or record only your microphone.";
    public const string NoAudioWarning = "No call audio yet. If someone in the call is talking, Windows may be blocking Murmur from capturing it.";
    /// <summary>True when any non-zero sample has arrived in this meeting; latched for the whole meeting.</summary>
    public bool Heard { get; private set; }
    /// <summary>True while the tapped apps have played with no non-zero sample for <see cref="SilenceAfter"/> seconds.</summary>
    public bool NoAudio { get; private set; }
    double? unheardSince;

    /// <summary>Whether the call stream's stall-and-rebuild watch runs while <paramref name="problem"/> is shown. It runs
    /// whenever a tap exists, including while the "No call audio yet" notice shows: a quiet tap can still stall and must be
    /// rebuilt, or the notice would never clear.</summary>
    public static bool RunsStallWatch(string? problem) => problem is null || problem == NoAudioMessage;

    /// <summary>One update per recorder tick. Hearing a sample latches <see cref="Heard"/> and clears the notice for good;
    /// a pause resets the silence timer.</summary>
    public void Update(bool heardSignal, bool playing, double now)
    {
        if (heardSignal) Heard = true;
        if (Heard || !playing) { unheardSince = null; NoAudio = false; return; }
        var start = unheardSince ?? now;
        unheardSince = start;
        NoAudio = now - start >= SilenceAfter;
    }
}

public static class MeetingConsent
{
    public const int Version = 1;
    public const string Key = "meetingConsentVersion";
    /// <summary>Set only when the sheet was acknowledged with audio or transcript going to the Custom Provider.</summary>
    public const string CustomKey = "meetingConsentCustomVersion";
    /// <summary>Set only when the sheet was acknowledged with "Keep meeting audio" on.</summary>
    public const string AudioKey = "meetingConsentAudioVersion";
    public static bool IsConsent(string key) => key.StartsWith("meetingConsent", StringComparison.Ordinal);

    public static bool SendsToCustom(MeetingTranscription transcription, MeetingNotesRoute? notes) => transcription == MeetingTranscription.Cloud || notes == MeetingNotesRoute.CustomProvider;

    public static bool Needed(ISettingsStore settings, bool custom = false, bool keepsAudio = false)
    {
        bool Old(string key) => new Setting<int>(key, 0).Read(settings.Get(key)) < Version;
        return Old(Key) || custom && Old(CustomKey) || keepsAudio && Old(AudioKey);
    }

    public static void Acknowledge(ISettingsStore settings, bool custom = false, bool keepsAudio = false)
    {
        settings.Set(Key, Version);
        if (custom) settings.Set(CustomKey, Version);
        if (keepsAudio) settings.Set(AudioKey, Version);
    }

    public const string Title = "Before your first meeting notes";
    public const string Acknowledgement = "I'll let participants know";

    /// <summary>What the meeting's routes do with the audio and transcript; local routes say nothing leaves this PC.</summary>
    public static string Body(MeetingTranscription transcription, MeetingNotesRoute? notes, bool keepsAudio = false)
    {
        const string custom = "your custom API provider";
        bool cloud = transcription == MeetingTranscription.Cloud;
        var first = cloud ? $"sends both to {custom} to transcribe them" : "transcribes both on this PC";
        var second = notes != MeetingNotesRoute.CustomProvider ? "" : cloud ? " It also sends the transcript there to write notes." : $" When you stop, it sends the transcript to {custom} to write notes.";
        return $"Murmur records your microphone and the audio of the call or apps you choose, and {first}.{second}{(keepsAudio ? " The audio is kept on this PC with the meeting." : "")}"
            + " Recording other people may require their consent where you or they are. You are responsible for letting participants know.";
    }

    /// <summary>The text the live panel copies for the call's chat.</summary>
    public static string Notice(MeetingTranscription transcription, MeetingNotesRoute? notes, bool keepsAudio = false)
    {
        var clause = (transcription, notes == MeetingNotesRoute.CustomProvider) switch
        {
            (MeetingTranscription.Cloud, true) => "sends the audio and transcript to a custom API provider",
            (MeetingTranscription.Cloud, false) => "sends the audio to a custom API provider to transcribe it",
            (_, true) => "transcribes the audio on my PC and sends the transcript to a custom API provider to write notes",
            _ => "transcribes the audio on my PC",
        };
        return $"Heads up: I'm taking notes on this call with Murmur, which {clause}.{(keepsAudio ? " A recording of the audio is kept on my PC." : "")}";
    }

    public static string TranscribedWhere(MeetingTranscription transcription) =>
        transcription == MeetingTranscription.Cloud ? "sent to your custom API provider to be transcribed" : "transcribed on this PC";
}

public static class MeetingQuit
{
    public sealed record Warning(string Title, string Detail, string Confirm);
    /// <param name="sessionOnly">Meetings recorded while History was off, after it was turned on (<see cref="MeetingRecorder.SessionOnly"/>).</param>
    public static Warning? Check(bool recording, int unsaved, int sessionOnly = 0)
    {
        var stops = recording ? " The meeting recording now would also stop." : "";
        var confirm = unsaved + sessionOnly > 1 ? "Quit and Lose Them" : "Quit and Lose It";
        if (unsaved > 0)
        {
            var many = unsaved > 1;
            var pronoun = many ? "them" : "it";
            return new(many ? $"{unsaved} meetings have not been saved" : "A meeting has not been saved",
                $"Murmur could not write {pronoun} to disk, so quitting now loses {pronoun}. Go back to copy the notes or transcript from Meetings, or free up disk space and let Murmur try again."
                + sessionOnly switch { 0 => "", 1 => " A meeting recorded while History was off would also be lost.", _ => $" {sessionOnly} meetings recorded while History was off would also be lost." }
                + stops, confirm);
        }
        if (sessionOnly > 0)
            return sessionOnly > 1
                ? new($"{sessionOnly} meetings are kept only until Murmur quits", "They were recorded while History was off, so quitting now loses them. Go back to export them from Meetings." + stops, confirm)
                : new("A meeting is kept only until Murmur quits", "It was recorded while History was off, so quitting now loses it. Go back to export it from Meetings." + stops, confirm);
        return recording ? new("A meeting is still recording",
            $"Quitting stops the recording. What was recorded so far is saved, and any part not yet transcribed is kept for {RetryWindow.Text}.",
            "Stop and Quit") : null;
    }
}
