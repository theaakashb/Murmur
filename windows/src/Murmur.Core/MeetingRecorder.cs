// Port of app/MeetingRecorder.swift: one meeting at a time, the microphone and the call's audio chunked into one pump.
// Speaker separation (diarization after Stop) and the cloud transcription route are included. Capture, clock, dispatch, the
// transcriber and the diarizer come in through the wiring, so the state machine runs under test without audio devices.
namespace Murmur.Core;

public sealed class MeetingCaptureException(string message) : Exception(message);

/// <summary>One capture stream (microphone, or the call's process loopback). Stop() ends the device, joins its thread and flushes the last samples to the callback.</summary>
public interface IMeetingStream
{
    /// <summary>Meter level 0..1 of the most recent audio.</summary>
    double Level { get; }
    /// <summary>Buffers delivered so far, for the stall watch.</summary>
    long Buffers { get; }
    /// <summary>Whether any non-zero sample has arrived (a stream without permission may deliver silence rather than an error).</summary>
    bool HeardSignal { get; }
    /// <summary>Whether anything this stream records is playing now; process loopback delivers nothing while it is not.</summary>
    bool IsPlaying { get; }
    /// <summary>Re-resolves the call app's processes. False when the stream could not be updated (it keeps what it had).</summary>
    bool Refresh();
    void Stop();
}

public interface IMeetingAudio
{
    /// <summary>False before the Windows build that has process loopback: meetings then record the microphone only.</summary>
    bool CallAudioSupported { get; }
    /// <summary>16 kHz mono blocks go to <paramref name="samples"/> on the capture thread. Throws <see cref="MeetingCaptureException"/>.</summary>
    IMeetingStream StartMicrophone(Action<float[]> samples);
    IMeetingStream StartCall(MeetingSource source, Action<float[]> samples);
    /// <summary>Whether the call app, or a helper below it, has a microphone session now.</summary>
    bool CallAppUsesMicrophone(string processName);
}

public sealed record MeetingRecorderWiring(
    MeetingStore? Store, string? AudioRoot, bool Persists, IMeetingAudio Audio,
    Func<string, CancellationToken, Task<ChunkText?>>? Transcribe, Func<double> Clock, Action<Action> Post,
    Func<string, string> ApplyDictionary, Func<MeetingNotesRoute?> NotesRoute,
    Func<Meeting, bool, CancellationToken, Task<MeetingNotesWriter.Outcome>>? NotesWriter,
    /// <summary>Whether the sheet comes first, for a meeting that keeps its audio or not.</summary>
    Func<bool, bool> ConsentNeeded,
    string? SpeakerRoot = null,
    /// <summary>A Them chunk with word times, so a line can be split where the voice changes.</summary>
    Func<string, CancellationToken, Task<ChunkText?>>? TranscribeTimed = null,
    /// <summary>Runs diarization on the kept WAV with the threshold; null segments mean it failed. Cancelled by Skip, deletion and quitting.</summary>
    Func<string, double, CancellationToken, Task<IReadOnlyList<SpeakerSegment>?>>? Diarize = null,
    /// <summary>The folder of <see cref="KeptAudio"/>, and the "Keep meeting audio" switch.</summary>
    string? KeptRoot = null, Func<bool>? KeepAudio = null,
    /// <summary>Compresses a finished WAV into a new file and throws unless that is complete.</summary>
    Func<string, string, Task>? CompressAudio = null, Func<string, IMeetingPlayback?>? OpenAudio = null);

/// <summary>Everything runs on the thread that calls it. Pump results and stream failures come back through <c>Post</c>.</summary>
public sealed class MeetingRecorder
{
    public const string UnsavedWarning = "A meeting could not be saved to disk. Keep Murmur open and free up space; Murmur will keep trying. Copy the notes or transcript now if you need them.";

    MeetingRecorderWiring w = null!;
    readonly Dictionary<string, MeetingPump> pumps = [];
    /// <summary>Answers handed to Post but not yet applied: the pump is idle by then, yet the meeting is not done (a fast transcriber would otherwise start separation before its audio was kept).</summary>
    readonly Dictionary<string, int> undelivered = [];
    bool Busy(string id) { lock (undelivered) return pumps.TryGetValue(id, out var pump) && !pump.IsIdle || undelivered.GetValueOrDefault(id) > 0; }
    readonly HashSet<string> askOnDone = [];
    IMeetingStream? me, them;
    string? folder;
    MeetingPump? livePump;
    double started, lastVoice, lastSave, lastRetry, lastRefresh, lastPlayingCheck;
    string? callApp;
    bool callWasUsingMic, themPlaying = true;
    StreamWatch meWatch = new(0), themWatch = new(0);
    SystemAudioWatch audioWatch = new();
    MeterScale meScale = new(), themScale = new();
    bool Persists => w.Persists;
    readonly Dictionary<string, CancellationTokenSource> separations = [];
    /// <summary>The live meeting's kept audio; null when it keeps none.</summary>
    KeptAudioWriter? keptWriter;
    readonly HashSet<string> compressing = [];
    /// <summary>With History off the saved meetings are not in <see cref="Meetings"/>, but they still expire. Read once per reload.</summary>
    Dictionary<string, DateTime>? savedDates;
    int reportedUndeleted;

    public MeetingRecorder() => Player = new(file => w.OpenAudio?.Invoke(file));
    /// <summary>Plays kept audio; it stops when that audio goes or a meeting starts.</summary>
    public MeetingPlayer Player { get; }
    /// <summary>Bytes of kept audio per finished meeting; a meeting without any is absent.</summary>
    public Dictionary<string, long> Kept { get; private set; } = [];
    /// <summary>Whether a meeting started now keeps its audio. A meeting that is not saved keeps none.</summary>
    public bool KeepsAudio => Persists && w.Store is not null && w.KeptRoot is not null && w.KeepAudio?.Invoke() == true;
    public bool LiveKeepsAudio => Persists && keptWriter is not null;

    /// <summary>Set while the speaker models are present and the switch is on. Read when a meeting starts, so a change never affects a meeting in progress.</summary>
    public bool SpeakersAvailable { get; set; }
    public bool SeparateRoomSpeakers { get; set; }
    /// <summary>False once the switch is off or the model is removed: finished meetings still waiting are then skipped, so their call audio is not kept for nothing.</summary>
    public bool SpeakersWanted { get; set; } = true;
    public HashSet<string> Separating { get; } = [];

    public Meeting? Live { get; private set; }
    public List<Meeting> Meetings { get; private set; } = [];
    /// <summary>True while the last read of the meetings store failed: <see cref="Meetings"/> is then not the full list, so nothing may purge or cap against it.</summary>
    public bool LoadFailed { get; private set; }
    public double MeLevel { get; private set; }
    public double ThemLevel { get; private set; }
    public double Elapsed { get; private set; }
    public bool Behind { get; private set; }
    public string? Warning { get; private set; }
    public bool AskEnded { get; private set; }
    public HashSet<string> Finishing { get; } = [];
    public HashSet<string> Unsaved { get; } = [];
    /// <summary>Meetings recorded while History was off that are still in the list after it was turned on. They are never saved, also not by an edit, and quitting loses them. Empty with History off, where that is true of every new meeting.</summary>
    public HashSet<string> SessionOnly { get; private set; } = [];
    public HashSet<string> NotesWriting { get; } = [];
    public Dictionary<string, int> Leftovers { get; private set; } = [];
    public Dictionary<string, string> NotesProblem { get; } = [];
    /// <summary>How far each running notes write is (the on-device route reports it).</summary>
    public Dictionary<string, NotesProgress> NotesProgressById { get; } = [];
    public void ReportNotesProgress(string id, NotesProgress progress) => w.Post(() => { if (NotesWriting.Contains(id)) { NotesProgressById[id] = progress; Notify(); } });
    public MeetingSource? ConsentPending { get; set; }
    public string? SystemAudioProblem { get; set; }
    public string? Message { get; set; }
    public string? NotesChoicePending { get; set; }
    /// <summary>Notes that would go to the Custom Provider before the consent that names it was given; nothing is sent until <see cref="WriteNotes"/> is called again after it.</summary>
    public (string Id, bool Lecture)? NotesConsentPending { get; set; }
    public event Action? Changed;
    public bool HasPendingUpdateWork => Live is not null || Finishing.Count > 0 || NotesWriting.Count > 0 || Separating.Count > 0;

    /// <summary>The one place the recorder is wired. Finishes records a crash left open.</summary>
    public void Wire(MeetingRecorderWiring wiring)
    {
        w = wiring;
        SessionOnly = [];
        Player.Stop();
        if (w.AudioRoot is { } root) PrivateFiles.PrepareDirectory(root);
        if (w.Store is { } store)
            foreach (var meeting in Safe(store.Meetings) ?? [])
                if (!meeting.Finished && meeting.Id != Live?.Id) { meeting.Finished = true; Write(meeting); }
        Reload();
        CompressKept();
    }

    /// <summary>History was turned on or off. A meeting that is recording follows it too: turned off, what it saved so far goes now, so a crash leaves nothing;
    /// turned on again, its whole transcript is saved, but its audio is not kept.</summary>
    public void SetPersists(bool persists)
    {
        if (persists == Persists) return;
        w = w with { Persists = persists };
        Reload();
        SessionOnly = persists ? Meetings.Where(meeting => !Unsaved.Contains(meeting.Id) && w.Store?.Exists(meeting.Id) != true).Select(meeting => meeting.Id).ToHashSet() : [];
        if (!persists && Live is { } meeting)
        {
            // Stopped first: the capture threads would otherwise start the file again.
            keptWriter?.Stop(); keptWriter = null;
            DropSaved(meeting.Id);
        }
        Notify();
    }

    static T? Safe<T>(Func<T> read) where T : class
    {
        try { return read(); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or StoreError or RetentionError) { return null; }
    }

    public void Reload()
    {
        savedDates = null;
        if (Persists)
        {
            var read = w.Store is { } store ? Safe(store.Meetings) : [];
            LoadFailed = read is null;
            // A failed read says nothing about which meetings exist: the list stays, and no audio is deleted against it.
            if (read is null) return;
            var onDisk = read.Where(meeting => meeting.Id != Live?.Id && !Unsaved.Contains(meeting.Id));
            // Those of this session made while History was off stay in the list, like its dictations.
            var waiting = Meetings.Where(meeting => Unsaved.Contains(meeting.Id) || w.Store?.Exists(meeting.Id) != true);
            Meetings = waiting.Concat(onDisk).OrderByDescending(meeting => meeting.RecordedAt).ToList();
        }
        else { Unsaved.RemoveWhere(id => id == Live?.Id || w.Store?.Exists(id) != true); LoadFailed = false; }
        PurgeAudio();
    }

    /// <summary>Launch recovery: transcribes the chunks a crash left, so the saved meeting is complete. Nothing falls back to the cloud.</summary>
    public void RecoverLeftovers() { foreach (var id in Leftovers.Keys.ToArray()) FinishLeftovers(id); }

    double Now => w.Clock();
    void Notify() => Changed?.Invoke();

    /// <summary>Starts recording, or asks for consent first. Returns false when nothing started.</summary>
    /// <param name="cloud">The meeting's cloud transcriber, fixed for this meeting (null means this PC).</param>
    public bool Start(MeetingSource source, Func<string, CancellationToken, Task<MeetingCloudResult>>? cloud = null, string? cloudName = null)
    {
        if (Live is not null) { Message = "A meeting is already being recorded."; return false; }
        if (!w.Audio.CallAudioSupported) source = MeetingSource.MicrophoneOnly;
        if (w.ConsentNeeded(KeepsAudio)) { ConsentPending = source; return false; }
        if (w.AudioRoot is not { } root || w.Transcribe is null) { Message = "Meeting notes are unavailable: private storage could not be opened."; return false; }
        var meeting = new Meeting { Id = Guid.NewGuid().ToString("D"), RecordedAt = DateTime.UtcNow, Source = source, TranscribedBy = cloud is null ? null : cloudName };
        // Fixed when the meeting starts, like the route: keep the Them stream for diarization.
        if ((!source.MicOnly || SeparateRoomSpeakers) && SpeakersAvailable && w.SpeakerRoot is not null && w.Diarize is not null)
            meeting.Speakers = new(SpeakerState.Pending) { Threshold = MeetingSpeakers.Threshold };
        string dir;
        try { dir = MeetingAudio.Folder(root, meeting.Id); PrivateFiles.PrepareDirectory(dir); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or RetentionError)
        { Message = "Meeting notes could not create private storage."; return false; }
        var pump = MakePump(meeting.Id, cloud, meeting.Speakers is not null && cloud is null, source.SpeakerStream);
        started = lastVoice = lastSave = Now;
        SystemAudioProblem = null; Warning = null; AskEnded = false; Behind = false; Elapsed = 0; Message = null;
        audioWatch = new();
        callApp = source.BundleID; callWasUsingMic = false;
        meWatch = new(started); themWatch = new(started);
        meScale = new(); themScale = new(); themPlaying = true; lastPlayingCheck = 0;
        folder = dir; livePump = pump;
        keptWriter = KeepsAudio ? new(KeptAudio.Wav(w.KeptRoot!, meeting.Id)) : null;
        Live = meeting;
        Player.Stop();
        if (StartMe() is not null)
        {
            Live = null; folder = null; livePump = null; keptWriter = null; pumps.Remove(meeting.Id);
            try { FileLinks.DeleteTree(dir); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            Message = "The microphone could not start. Check Microphone access in Windows Settings > Privacy & security > Microphone.";
            return false;
        }
        if (!source.MicOnly && StartCall(source) is { } problem)
            SystemAudioProblem = $"The call's audio could not be recorded ({problem}). You can record only your microphone.";
        Save(true);
        Notify();
        return true;
    }

    MeetingStreamFeed Feed(MeetingStream stream) =>
        new(stream, folder!, Now - started, Enqueue(livePump!), () => w.Post(() => StreamFailed(stream)));

    /// <summary>Where a live chunk goes: into the kept audio, if this meeting has it, then to transcription, which deletes the chunk.</summary>
    Action<MeetingPump.Job> Enqueue(MeetingPump pump) =>
        keptWriter is { } writer ? job => { writer.Add(job); pump.Enqueue(job); } : pump.Enqueue;

    string? StartMe()
    {
        if (folder is null || livePump is null) return "No meeting";
        StopStream(ref me);
        var feed = Feed(MeetingStream.Me);
        try { me = new FedStream(w.Audio.StartMicrophone(feed.Append), feed); return null; }
        catch (MeetingCaptureException ex) { return ex.Message; }
    }

    string? StartCall(MeetingSource source)
    {
        if (folder is null || livePump is null) return "No meeting";
        StopStream(ref them);
        var feed = Feed(MeetingStream.Them);
        try { them = new FedStream(w.Audio.StartCall(source, feed.Append), feed); return null; }
        catch (MeetingCaptureException ex) { return ex.Message; }
    }

    /// <summary>A stream and the feed behind it; stopping flushes the stream first and then the feed's last chunk.</summary>
    sealed class FedStream(IMeetingStream stream, MeetingStreamFeed feed) : IMeetingStream
    {
        public double Level => stream.Level;
        public long Buffers => stream.Buffers;
        public bool HeardSignal => stream.HeardSignal;
        public bool IsPlaying => stream.IsPlaying;
        public bool Refresh() => stream.Refresh();
        public void Stop() { stream.Stop(); feed.Finish(); }
    }

    static void StopStream(ref IMeetingStream? stream) { stream?.Stop(); stream = null; }

    /// <summary>Continues with the microphone only after the call's audio failed or stayed silent. Only the user's button calls
    /// this; the recorder never switches on its own.</summary>
    public void ContinueWithMicrophoneOnly()
    {
        if (Live is not { } meeting) return;
        meeting.Source = meeting.Source with { MicOnly = true };
        meeting.Speakers = null;
        SystemAudioProblem = null; audioWatch = new();
        StopStream(ref them);
        Save(true);
        DeleteSpeakerAudio(meeting.Id);
    }

    public void Stop() => Finish(true);

    void Finish(bool manual)
    {
        if (Live is not { } meeting) return;
        StopStream(ref me); StopStream(ref them); folder = null; livePump = null;
        meeting.Seconds = Math.Max(meeting.Seconds, Now - started);
        meeting.Finished = true;
        Live = null;
        Meetings.Insert(0, meeting);
        if (Persists) Write(meeting);
        // History turned off while it recorded: SetPersists deleted the part saved before that and its audio; this tries again what it could not delete.
        else DropSaved(meeting.Id);
        if (Persists && keptWriter?.Incomplete == true) Message = "Part of this meeting's audio could not be kept. The transcript is not affected.";
        keptWriter = null; RefreshKept(); CompressKept();
        if (manual) askOnDone.Add(meeting.Id);
        if (Busy(meeting.Id)) Finishing.Add(meeting.Id); else { pumps.Remove(meeting.Id); Separate(meeting.Id); }
        AskEnded = false; Warning = null; audioWatch = new(); MeLevel = ThemLevel = 0;
        Notify(); RefreshLeftovers();
        if (!pumps.ContainsKey(meeting.Id)) TranscriptDone(meeting.Id);
    }

    public void Cancel()
    {
        if (Live is not { } meeting) return;
        StopStream(ref me); StopStream(ref them); folder = null; livePump = null;
        if (pumps.Remove(meeting.Id, out var pump)) pump.Stop();
        if (w.AudioRoot is { } root) try { FileLinks.DeleteTree(MeetingAudio.Folder(root, meeting.Id)); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        Unsaved.Remove(meeting.Id); Erase(meeting.Id); DeleteSpeakerAudio(meeting.Id);
        keptWriter = null; DeleteAudio(meeting.Id);
        Live = null; AskEnded = false; Warning = null; SystemAudioProblem = null; audioWatch = new();
        Notify();
    }

    /// <summary>Leftovers are always finished on this PC (<paramref name="cloud"/> null): nothing falls back to the cloud. <paramref name="timed"/>: the speaker stream's chunks also ask for word times.</summary>
    MeetingPump MakePump(string id, Func<string, CancellationToken, Task<MeetingCloudResult>>? cloud = null, bool timed = false, MeetingStream timedStream = MeetingStream.Them)
    {
        var local = w.Transcribe ?? ((_, _) => Task.FromResult<ChunkText?>(null));
        var transcriber = MeetingRoute.Transcriber(cloud, local);
        if (timed && w.TranscribeTimed is { } timedLocal)
        {
            var baseTranscriber = transcriber;
            transcriber = (path, token) => MeetingAudio.Parse(path)?.Stream == timedStream ? timedLocal(path, token) : baseTranscriber(path, token);
        }
        var pump = new MeetingPump(path => transcriber(path, CancellationToken.None), (job, text) =>
        {
            lock (undelivered) undelivered[id] = undelivered.GetValueOrDefault(id) + 1;
            w.Post(() => { lock (undelivered) undelivered[id]--; Deliver(id, job, text); });
        });
        pumps[id] = pump;
        return pump;
    }

    void Deliver(string id, MeetingPump.Job job, ChunkText? chunk)
    {
        if (chunk is null) { RefreshLeftovers(); Settle(id); return; }
        var spelled = w.ApplyDictionary(chunk.Text);
        Update(id, meeting =>
        {
            meeting.Insert(job.Stream, job.Start, job.Start + job.Duration, spelled, chunk.LocalFallback, chunk.Words);
            // A leftover finished after notes were written: they no longer cover the whole transcript.
            if (SwiftText.TrimWhitespaceAndNewlines(spelled).Length > 0) meeting.MarkNotesOutdated();
        });
        if (job.Stream == (Any(id)?.Source.SpeakerStream ?? MeetingStream.Them)) KeepSpeakerAudio(id, job);
        try { File.Delete(job.Path); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        Settle(id);
    }

    Meeting? Any(string id) => Live?.Id == id ? Live : Meetings.FirstOrDefault(meeting => meeting.Id == id);

    void Settle(string id)
    {
        if (Live?.Id == id || Busy(id)) return;
        pumps.Remove(id); Finishing.Remove(id); RefreshLeftovers();
        Separate(id);
        TranscriptDone(id);
    }

    /// <summary>The transcript is complete: write notes on the chosen route, or ask for one the first time.</summary>
    void TranscriptDone(string id)
    {
        if (pumps.ContainsKey(id) || Finishing.Contains(id) || Meetings.FirstOrDefault(meeting => meeting.Id == id) is not { } meeting || meeting.Speakers?.State == SpeakerState.Pending) return;
        askOnDone.Remove(id);
        if (meeting.Notes is not null || !meeting.Lines.Any(line => !line.IsHidden)) return;
        switch (w.NotesRoute())
        {
            case null: NotesChoicePending = id; Notify(); break;
            case MeetingNotesRoute.None: break;
            default: WriteNotes(id); break;
        }
    }

    /// <summary>Writes (or rewrites) a finished meeting's notes. Failure keeps the meeting and says why.</summary>
    public void WriteNotes(string id, bool lecture = false)
    {
        if (w.NotesWriter is not { } writer || NotesWriting.Contains(id) || Finishing.Contains(id) || Meetings.FirstOrDefault(m => m.Id == id) is not { } meeting || meeting.Speakers?.State == SpeakerState.Pending) return;
        if (!meeting.Lines.Any(line => !line.IsHidden)) { NotesProblem[id] = "There is no transcript to write notes from."; return; }
        // The route can become Custom after the consent at the meeting's start: ask before sending.
        if (w.NotesRoute() == MeetingNotesRoute.CustomProvider && w.ConsentNeeded(false)) { NotesConsentPending = (id, lecture); Notify(); return; }
        NotesWriting.Add(id); NotesProblem.Remove(id);
        _ = Task.Run(async () =>
        {
            try
            {
                var outcome = await writer(meeting, lecture, CancellationToken.None).ConfigureAwait(false);
                w.Post(() => NotesDone(id, lecture, outcome, null));
            }
            catch (Exception ex) { w.Post(() => NotesDone(id, lecture, null, ex)); }
        });
    }

    void NotesDone(string id, bool lecture, MeetingNotesWriter.Outcome? outcome, Exception? error)
    {
        NotesWriting.Remove(id); NotesProgressById.Remove(id);
        if (outcome is null)
        {
            var reason = error switch
            {
                NotesFailure failure => failure.Message,
                _ => "Notes could not be written.",
            };
            NotesProblem[id] = reason + " The transcript is saved.";
            Notify();
            return;
        }
        Update(id, meeting =>
        {
            var notes = outcome.Notes;
            // Keep ticked action items that were written again word for word.
            var ticked = (meeting.Notes?.Actions ?? []).Where(item => item.Done == true).Select(item => item.Text).ToHashSet();
            if (!lecture) notes = notes with { Actions = notes.Actions.Select(item => ticked.Contains(item.Text) ? item with { Done = true } : item).ToArray() };
            if (lecture) meeting.LectureNotes = notes; else meeting.Notes = notes;
        });
        Notify();
    }

    public void NotesRouteChosen(MeetingNotesRoute route)
    {
        if (NotesChoicePending is not { } id) return;
        NotesChoicePending = null;
        if (route != MeetingNotesRoute.None) WriteNotes(id);
    }

    void Update(string id, Action<Meeting> change)
    {
        if (Live is { } live && live.Id == id) { change(live); Save(false); }
        else if (Meetings.FirstOrDefault(meeting => meeting.Id == id) is { } meeting) { change(meeting); Write(meeting); }
    }

    /// <summary>The live record is saved at most every 2 s (and on every forced save), so a crash keeps it.</summary>
    void Save(bool force)
    {
        if (!Persists || Live is not { } meeting) return;
        var now = Now;
        if (!force && now - lastSave < 2) return;
        lastSave = now;
        Write(meeting);
    }

    /// <summary>Every meeting write goes through here: a failure is remembered and shown, never dropped. With History off, and for <see cref="SessionOnly"/>, only a meeting that is already saved is written, so its file keeps up with the list.</summary>
    void Write(Meeting meeting)
    {
        if (w.Store is not { } store || (!Persists || SessionOnly.Contains(meeting.Id)) && !store.Exists(meeting.Id)) return;
        try { store.Save(meeting); Unsaved.Remove(meeting.Id); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or StoreError or RetentionError) { Unsaved.Add(meeting.Id); }
    }

    void RetryUnsaved()
    {
        foreach (var id in Unsaved.ToArray()) { if (Any(id) is { } meeting) Write(meeting); else Unsaved.Remove(id); }
    }

    void Erase(string id)
    {
        if (w.Store is not { } store || !store.Exists(id)) return;
        try { store.Delete(id); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>Deletes what a meeting saved before History was turned off, and says so when a file is left.</summary>
    void DropSaved(string id)
    {
        Erase(id); DeleteAudio(id);
        if (w.Store?.Exists(id) == true) Message = "Could not delete the part of this meeting that was saved before History was turned off.";
    }

    public void SetNotes(string text, string id) => Update(id, meeting =>
    {
        if (meeting.MyNotes == text) return;
        meeting.MyNotes = text;
        meeting.MarkNotesOutdated();
    });

    public void ToggleAction(int index, string id) => Update(id, meeting =>
    {
        if (meeting.Notes is not { } notes || index < 0 || index >= notes.Actions.Count) return;
        meeting.Notes = notes with { Actions = notes.Actions.Select((item, i) => i == index ? item with { Done = !(item.Done ?? false) } : item).ToArray() };
    });

    /// <summary>A chunk file could not be written: mark the gap and rebuild the stream with a new chunker.</summary>
    void StreamFailed(MeetingStream stream)
    {
        // Microphone-only has no call stream: stopping its tap flushes a chunk, and a failed write must not restart it.
        if (Live is not { } meeting || (stream == MeetingStream.Them && meeting.Source.MicOnly)) return;
        Gap();
        Rebuild(stream);
    }

    void Gap() => Live?.Gaps.Add(Elapsed);

    void Rebuild(MeetingStream stream)
    {
        if (Live is not { } meeting) return;
        if (stream == MeetingStream.Me) { StartMe(); meWatch.Rebuilt(Now); }
        else if (meeting.Source.MicOnly) { }
        else { StartCall(meeting.Source); themWatch.Rebuilt(Now); }
    }

    /// <summary>A stall marks one gap and rebuilds; until audio flows again it rebuilds every few seconds; recovery clears the warning.</summary>
    void Watch(MeetingStream stream, StreamWatch.Action action)
    {
        var name = stream == MeetingStream.Me ? "Your microphone" : "The call's audio";
        switch (action)
        {
            case StreamWatch.Action.Stalled:
                Gap(); Warning = $"{name} stopped arriving. Murmur is restarting it."; Rebuild(stream); break;
            case StreamWatch.Action.Rebuild: Rebuild(stream); break;
            case StreamWatch.Action.Recovered:
                if (Warning?.StartsWith(name, StringComparison.Ordinal) == true) Warning = null;
                break;
        }
    }

    /// <summary>Called about every <see cref="MeetingLimits.TickInterval"/> seconds by the UI timer.</summary>
    public void Tick()
    {
        var now = Now;
        if (!Player.Tick()) { Message = Unplayable; Notify(); }
        if (Unsaved.Count > 0 && now - lastRetry >= 2) { lastRetry = now; RetryUnsaved(); }
        if (Live is not { } meeting) return;
        Elapsed = now - started;
        double meRaw = me?.Level ?? 0, themRaw = them?.Level ?? 0;
        MeLevel = meScale.Display(meRaw); ThemLevel = themScale.Display(themRaw);
        if (Math.Max(meRaw, themRaw) > MeetingLimits.SilenceLevel) { lastVoice = now; AskEnded = false; }
        Watch(MeetingStream.Me, meWatch.Update(me?.Buffers ?? 0, now).Kind);
        if (Live is null) return;
        if (!meeting.Source.MicOnly)
        {
            // Process loopback delivers nothing while no captured app plays (a call not yet connected): idle, not a stall.
            if (now - lastPlayingCheck >= 1) { lastPlayingCheck = now; themPlaying = them?.IsPlaying ?? true; }
            if (SystemAudioWatch.RunsStallWatch(SystemAudioProblem)) Watch(MeetingStream.Them, themWatch.Update(them?.Buffers ?? 0, now, !themPlaying).Kind);
            if (them is { } call)
            {
                bool sample = call.HeardSignal;
                // Silence while an app plays may be a blocked capture or a quiet or muted call: state the condition, never switch.
                if (SystemAudioProblem is null || SystemAudioProblem == SystemAudioWatch.NoAudioMessage)
                {
                    audioWatch.Update(sample, themPlaying, now);
                    if (audioWatch.NoAudio && SystemAudioProblem is null) SystemAudioProblem = SystemAudioWatch.NoAudioMessage;
                    else if (audioWatch.Heard && SystemAudioProblem == SystemAudioWatch.NoAudioMessage) SystemAudioProblem = null;
                }
                // Still no call audio after a minute: say so even if nothing played yet.
                if (SystemAudioProblem is null && Elapsed > 60 && !audioWatch.Heard && Warning is null)
                    Warning = SystemAudioWatch.NoAudioWarning;
                else if (Warning == SystemAudioWatch.NoAudioWarning && audioWatch.Heard) Warning = null;
            }
        }
        Behind = (livePump?.Backlog ?? 0) > MeetingLimits.Behind;
        if (now - lastRefresh >= 2)
        {
            lastRefresh = now;
            them?.Refresh();
            if (callApp is not null)
            {
                bool using_ = w.Audio.CallAppUsesMicrophone(callApp);
                if (callWasUsingMic && !using_) AskEnded = true;
                callWasUsingMic = using_;
            }
        }
        switch (MeetingLimits.Check(Elapsed, now - lastVoice))
        {
            case MeetingLimits.Action.StopCap: Message = "Meeting notes stopped at the 3-hour limit."; Finish(false); break;
            case MeetingLimits.Action.StopSilent: Message = "Meeting notes stopped after 10 minutes of silence."; Finish(false); break;
            case MeetingLimits.Action.WarnCap: Warning = $"Meeting notes stop at 3 hours, in {Math.Max(1, (int)((MeetingLimits.Cap - Elapsed) / 60))} min."; break;
            case MeetingLimits.Action.AskEnded: AskEnded = true; break;
        }
        Save(false);
        Notify();
    }

    public void RefreshLeftovers()
    {
        if (w.AudioRoot is not { } root) { Leftovers = []; return; }
        var found = new Dictionary<string, int>();
        foreach (var meeting in Meetings.Where(m => !pumps.ContainsKey(m.Id)))
        {
            int count = MeetingAudio.Leftovers(root, meeting.Id).Count;
            if (count > 0) found[meeting.Id] = count;
        }
        Leftovers = found;
    }

    public void FinishLeftovers(string id)
    {
        if (w.AudioRoot is not { } root || pumps.ContainsKey(id)) return;
        var files = MeetingAudio.Leftovers(root, id);
        if (files.Count == 0) return;
        var pump = MakePump(id);
        Finishing.Add(id); Leftovers.Remove(id);
        foreach (var job in MeetingStreamFeed.Recover(root, id)) pump.Enqueue(job);
    }

    public void Delete(string id)
    {
        if (Live?.Id == id) { Message = "Stop the meeting before deleting it."; return; }
        if (w.Store is { } store && store.Exists(id))
            try { store.Delete(id); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Message = "Could not delete this meeting."; return; }
        Unsaved.Remove(id); SessionOnly.Remove(id);
        if (pumps.Remove(id, out var pump)) pump.Stop();
        Finishing.Remove(id); NotesProblem.Remove(id); CancelSeparation(id); DeleteSpeakerAudio(id);
        if (NotesChoicePending == id) NotesChoicePending = null;
        if (w.AudioRoot is { } root) try { FileLinks.DeleteTree(MeetingAudio.Folder(root, id)); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        Meetings.RemoveAll(meeting => meeting.Id == id);
        RefreshLeftovers();
        DeleteAudio(id);
    }

    // --- kept audio ---
    /// <summary>Deletes only the kept audio; the transcript and notes stay.</summary>
    public void DeleteAudio(string id)
    {
        compressing.Remove(id);
        if (Player.Meeting == id) Player.Stop();
        try { if (w.KeptRoot is { } root) KeptAudio.Delete(root, id); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Message = "Could not delete this meeting's audio."; }
        RefreshKept();
        Notify();
    }

    void RefreshKept()
    {
        var ids = Meetings.Select(meeting => meeting.Id).ToHashSet();
        Kept = w.KeptRoot is { } root ? KeptAudio.Sizes(root).Where(file => ids.Contains(file.Key)).ToDictionary() : [];
        if (Player.Meeting is { } playing && !Kept.ContainsKey(playing)) Player.Stop();
    }

    /// <summary>Plays a finished meeting's kept audio from <paramref name="from"/>, or from where it was paused.</summary>
    public void Play(string id, double? from = null)
    {
        if (Live is not null) Message = "Stop the recording before you play a meeting, or your microphone may record it.";
        else if (w.KeptRoot is not { } root || KeptAudio.FilePath(root, id) is not { } file || !Player.Play(id, file, from)) Message = Unplayable;
    }
    const string Unplayable = "This meeting's audio could not be played.";

    /// <summary>Compresses the kept audio of finished meetings: the one just stopped, or one a quit left uncompressed.</summary>
    void CompressKept()
    {
        if (w.KeptRoot is not { } root || w.CompressAudio is not { } compress) return;
        foreach (var id in KeptAudio.Uncompressed(root).Intersect(Meetings.Select(meeting => meeting.Id)).Except(compressing).ToArray())
        {
            compressing.Add(id);
            string wav = KeptAudio.Wav(root, id), partial = KeptAudio.Partial(root, id);
            _ = Task.Run(async () =>
            {
                bool done = false;
                try { SpeakerAudio.Finish(wav); await compress(wav, partial).ConfigureAwait(false); done = true; }
                catch (Exception) { /* the WAV stays, plays too, and is tried again at the next launch */ }
                w.Post(() =>
                {
                    try
                    {
                        // Deleted meanwhile: what the compression still wrote goes too. The files are swapped only here, on the thread that deletes, so a deletion cannot fall in between.
                        if (!compressing.Remove(id)) KeptAudio.Delete(root, id);
                        else if (done) KeptAudio.ReplaceWav(root, id);
                        else File.Delete(partial);
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
                    RefreshKept();
                    Notify();
                });
            });
        }
    }

    void StopWork(string id)
    {
        if (pumps.Remove(id, out var pump)) pump.Stop();
        Finishing.Remove(id); Unsaved.Remove(id); SessionOnly.Remove(id); CancelSeparation(id);
    }

    /// <summary>Applies the History size limit (app/Controller+History.swift enforceHistoryCap): saved meetings live inside the History folder, so they
    /// share one oldest-first list with the dictations. Returns the warning to show, which only Forever has.</summary>
    public string? EnforceHistoryCap(HistoryStore history, HistoryRetention retention, long capBytes = HistoryCap.DefaultCapBytes)
    {
        // Every unread meeting would count as other bytes, and dictations would be dropped to make room for them.
        if (LoadFailed) return null;
        var entries = history.Entries();
        HistoryCapStatus status;
        if (w.Store is { } store)
        {
            // A meeting that exists only in memory: dropping it would free nothing and lose it.
            var saved = Persists ? Meetings.Where(meeting => !Unsaved.Contains(meeting.Id) && !SessionOnly.Contains(meeting.Id)) : [];
            var result = MeetingCap.Enforce(entries, saved, history.Directory, store, retention, id => history.Delete(entries.First(entry => entry.Id == id)), capBytes);
            Forget(result.Dropped.Where(item => item.IsMeeting).Select(item => item.Id).ToHashSet());
            status = result.Status;
        }
        else status = HistoryCap.Enforce(entries, history.Directory, retention, history.Delete, capBytes).Status;
        return retention == HistoryRetention.Forever ? status.Warning : null;
    }

    /// <summary>Drops meetings whose files the size limit deleted.</summary>
    void Forget(HashSet<string> ids)
    {
        if (ids.Count == 0) return;
        foreach (var id in ids) StopWork(id);
        Meetings.RemoveAll(meeting => ids.Contains(meeting.Id));
        PurgeAudio();
        Notify();
    }

    /// <summary>Expires meetings with History's retention, and chunk audio after <see cref="RetryWindow.Text"/>.</summary>
    public void Purge(DateTime? cutoff)
    {
        bool any = false;
        if (cutoff is { } at)
        {
            var expired = Safe(() => Expired(at)) ?? [];
            foreach (var id in expired) { StopWork(id); Erase(id); }
            // A file that could not be deleted keeps its meeting, so the next purge tries it again.
            any = Meetings.RemoveAll(meeting => expired.Contains(meeting.Id) && w.Store?.Exists(meeting.Id) != true) > 0;
            try { w.Store?.PurgeUnreadable(at); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
        PurgeAudio();
        if (any) Notify();
    }

    /// <summary>The finished meetings a cutoff removes, the saved ones that History off does not list included.</summary>
    public HashSet<string> Expired(DateTime cutoff)
    {
        if (!Persists && w.Store is { } store) savedDates ??= store.Meetings().ToDictionary(meeting => meeting.Id, meeting => meeting.RecordedAt);
        return Meetings.Where(meeting => meeting.RecordedAt <= cutoff).Select(meeting => meeting.Id)
            .Concat((savedDates ?? []).Where(saved => saved.Value <= cutoff && saved.Key != Live?.Id && w.Store?.Exists(saved.Key) == true).Select(saved => saved.Key)).ToHashSet();
    }

    void PurgeAudio()
    {
        if (LoadFailed || w.AudioRoot is not { } root) return;
        var active = pumps.Keys.ToHashSet();
        if (Live is { } live) active.Add(live.Id);
        int undeleted = MeetingAudio.Purge(root, Meetings.Select(meeting => meeting.Id).ToHashSet(), active);
        RefreshLeftovers();
        // Kept Them audio: only for meetings still waiting for diarization, and never past RetryWindow.Text.
        if (SpeakerRoot is { } speakerRoot)
        {
            var pending = Meetings.Concat(Live is null ? [] : [Live]).Where(m => m.Speakers?.State == SpeakerState.Pending).Select(m => m.Id).ToHashSet();
            undeleted += SpeakerAudio.Purge(speakerRoot, pending, active.Union(Separating).ToHashSet());
            // Resumes a separation that quitting interrupted, and fails one whose audio expired.
            foreach (var id in pending.Where(id => !active.Contains(id))) Separate(id);
        }
        // Kept audio goes with its meeting. With History off Meetings leaves out the saved ones, so the files on disk count too; if they cannot be read, nothing is deleted.
        if (w.KeptRoot is { } keptRoot && w.Store is { } store && Safe(store.Ids) is { } keep)
        {
            keep.UnionWith(Meetings.Select(meeting => meeting.Id));
            if (Live is not null) keep.Add(Live.Id);
            compressing.IntersectWith(keep);
            undeleted += KeptAudio.Purge(keptRoot, keep);
        }
        RefreshKept();
        // Said once, not at every purge: they run each minute.
        if (undeleted > 0 && undeleted != reportedUndeleted) Message = $"Murmur could not delete {undeleted} expired meeting audio {(undeleted == 1 ? "file" : "files")}. It will try again; you can also remove everything with Delete All Data.";
        reportedUndeleted = undeleted;
    }

    /// <summary>Asked before quitting. Tries the unsaved meetings once more first.</summary>
    public MeetingQuit.Warning? QuitWarning()
    {
        RetryUnsaved();
        return MeetingQuit.Check(Live is not null, Unsaved.Count, SessionOnly.Count);
    }

    /// <summary>Murmur is quitting: never keep recording. Untranscribed chunks stay for <see cref="RetryWindow.Text"/>.</summary>
    public void Shutdown()
    {
        Player.Stop();
        if (Live is not null) Finish(false);
        RetryUnsaved();
        foreach (var pump in pumps.Values) pump.Stop();
        // A separation still pending runs again at the next launch while its audio is under RetryWindow.Text old.
        foreach (var id in separations.Keys.ToArray()) CancelSeparation(id);
    }

    // --- speaker separation ---
    /// <summary><c>retry-audio\speakers</c>, beside the chunk folder, so Delete All Data's retry-audio step removes it.</summary>
    string? SpeakerRoot => w.SpeakerRoot;

    void KeepSpeakerAudio(string id, MeetingPump.Job job)
    {
        if (Any(id)?.Speakers?.State != SpeakerState.Pending || SpeakerRoot is not { } root) return;
        try { SpeakerAudio.Write(File.ReadAllBytes(job.Path), job.Start, SpeakerAudio.File(root, id)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or RetentionError) { /* the meeting keeps its transcript; separation fails for lack of audio */ }
    }

    /// <summary>Runs diarization once a finished meeting has no chunks left to transcribe. Without the models (separation turned off or removed since), the audio waits, at most RetryWindow.Text.</summary>
    void Separate(string id)
    {
        if (Live?.Id == id || pumps.ContainsKey(id) || Separating.Contains(id) || SpeakerRoot is not { } root ||
            Meetings.FirstOrDefault(m => m.Id == id) is not { Speakers.State: SpeakerState.Pending } meeting) return;
        var audio = SpeakerAudio.File(root, id);
        try
        {
            if (!File.Exists(audio)) { FinishSeparation(id, null, "no-call-audio"); return; }
            SpeakerAudio.Finish(audio);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { FinishSeparation(id, null, "no-call-audio"); return; }
        if (w.Diarize is not { } diarize || !SpeakersAvailable) { if (!SpeakersWanted) SkipSeparation(id); return; }
        var cts = separations[id] = new CancellationTokenSource();
        Separating.Add(id);
        var threshold = meeting.Speakers?.Threshold ?? MeetingSpeakers.Threshold;
        _ = Task.Run(async () =>
        {
            IReadOnlyList<SpeakerSegment>? segments = null;
            try { segments = await diarize(audio, threshold, cts.Token).ConfigureAwait(false); }
            catch (Exception) { }
            // A cancelled run (Skip, deletion, quitting) answers nothing; its meeting is handled by the canceller.
            if (!cts.IsCancellationRequested) w.Post(() => { if (separations.TryGetValue(id, out var current) && current == cts) FinishSeparation(id, segments, "helper-failed"); });
        });
    }

    void FinishSeparation(string id, IReadOnlyList<SpeakerSegment>? segments, string reason)
    {
        separations.Remove(id); Separating.Remove(id);
        if (Meetings.FirstOrDefault(m => m.Id == id)?.Speakers?.State != SpeakerState.Pending) return;
        Update(id, meeting =>
        {
            if (segments is not null)
            {
                MeetingSpeakers.Apply(segments, meeting);
                // Written before separation: they say Them, not the speakers.
                meeting.MarkNotesOutdated();
            }
            else
            {
                meeting.Speakers = meeting.Speakers! with { State = SpeakerState.Failed, Failure = reason };
                meeting.DropWordTimes();
            }
        });
        DeleteSpeakerAudio(id);
        Notify();
        TranscriptDone(id);
    }

    public void SkipSeparation(string id)
    {
        if (Any(id) is not { Speakers.State: SpeakerState.Pending }) return;
        CancelSeparation(id);
        Update(id, meeting => { meeting.Speakers = meeting.Speakers! with { State = SpeakerState.Skipped }; meeting.DropWordTimes(); });
        DeleteSpeakerAudio(id);
        Notify();
        TranscriptDone(id);
    }

    void CancelSeparation(string id)
    {
        if (separations.Remove(id, out var cts)) cts.Cancel();
        Separating.Remove(id);
    }

    void DeleteSpeakerAudio(string id)
    {
        if (SpeakerRoot is not { } root) return;
        try { File.Delete(SpeakerAudio.File(root, id)); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    // Renaming, merging and reassigning are per meeting and saved with it. A rename or merge relabels notes already written; a reassignment marks them out of date.
    public void RenameSpeaker(int number, string name, string id) => Update(id, meeting => meeting.RenameSpeaker(number, name));
    public void MergeSpeaker(int from, int into, string id) => Update(id, meeting => meeting.MergeSpeaker(from, into));
    public void ReassignLine(int line, int speaker, string id) => Update(id, meeting => meeting.ReassignLine(line, speaker));
}
