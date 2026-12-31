using System.Collections.Concurrent;
using Murmur.Core;

namespace Murmur.Core.Tests;

public sealed class MeetingRecorderTests : IDisposable
{
    readonly string root = Path.Combine(Path.GetTempPath(), "murmur-recorder-" + Guid.NewGuid().ToString("N"));
    readonly ConcurrentQueue<Action> posted = new();
    readonly FakeAudio audio = new();
    double clock = 1000;
    Func<bool> needsConsent = () => false;
    MeetingNotesRoute? route = MeetingNotesRoute.None;
    Func<Meeting, bool, CancellationToken, Task<MeetingNotesWriter.Outcome>>? notes;
    readonly List<string> transcribed = [];
    Func<string, double, CancellationToken, Task<IReadOnlyList<SpeakerSegment>?>>? diarize;
    readonly List<string> timedCalls = [];

    sealed class FakeStream(Action<float[]> samples) : IMeetingStream
    {
        public Action<float[]> Samples { get; } = samples;
        public double Level { get; set; }
        public long Buffers { get; set; }
        public bool HeardSignal { get; set; } = true;
        public bool IsPlaying { get; set; } = true;
        public int Refreshes, Stops;
        public bool Refresh() { Refreshes++; return true; }
        public void Stop() => Stops++;
    }

    sealed class FakeAudio : IMeetingAudio
    {
        public bool CallAudioSupported { get; set; } = true;
        public string? MicError, CallError;
        public bool MicUse;
        public List<FakeStream> Mics { get; } = [];
        public List<FakeStream> Calls { get; } = [];
        public IMeetingStream StartMicrophone(Action<float[]> samples)
        {
            if (MicError is not null) throw new MeetingCaptureException(MicError);
            var stream = new FakeStream(samples); Mics.Add(stream); return stream;
        }
        public IMeetingStream StartCall(MeetingSource source, Action<float[]> samples)
        {
            if (CallError is not null) throw new MeetingCaptureException(CallError);
            var stream = new FakeStream(samples); Calls.Add(stream); return stream;
        }
        public bool CallAppUsesMicrophone(string processName) => MicUse;
    }

    MeetingRecorder Make(bool persists = true)
    {
        var recorder = new MeetingRecorder();
        recorder.Wire(new(new MeetingStore(Path.Combine(root, "meetings")), Path.Combine(root, "audio"), persists, audio,
            (path, _) => { lock (transcribed) transcribed.Add(Path.GetFileName(path)); return Task.FromResult<ChunkText?>(new("hello there")); },
            () => clock, posted.Enqueue, text => text, () => route, (meeting, lecture, _) => notes!(meeting, lecture, default), _ => needsConsent(),
            Path.Combine(root, "speakers"), (path, _) => { lock (timedCalls) timedCalls.Add(Path.GetFileName(path)); return Task.FromResult<ChunkText?>(new("hello there")); },
            (audio, threshold, token) => diarize!(audio, threshold, token)));
        return recorder;
    }

    static HistoryEntry Dictation(double daysAgo) => new()
    {
        Id = Guid.NewGuid().ToString("D"), RecordedAt = DateTime.UtcNow.AddDays(-daysAgo), RawText = new string('a', 2000), FinalText = "Synthetic", InsertionStatusRaw = "verified"
    };

    /// <summary>Ports the cap checks of app/check_meetings.swift through the call the app makes.</summary>
    [Fact]
    public void HistoryLimitDropsTheOldestDictationOrMeetingAndWarnsUnderForever()
    {
        var history = new HistoryStore(root);
        HistoryEntry oldest = Dictation(5), newest = Dictation(0);
        history.Save(oldest); history.Save(newest);
        var meetingStore = new MeetingStore(Path.Combine(root, "meetings"));
        var meeting = MeetingTests.NewMeeting(DateTime.UtcNow.AddDays(-3));
        meeting.MyNotes = new string('b', 9000);
        meetingStore.Save(meeting);
        var recordings = Directory.CreateDirectory(DiagnosticRecordings.DirectoryIn(root)).FullName;
        File.WriteAllBytes(Path.Combine(recordings, "a.wav"), new byte[50_000]);
        var recorder = Make();
        var used = HistoryCap.Usage(root);

        Assert.Contains("above the", recorder.EnforceHistoryCap(history, HistoryRetention.Forever, 10));
        Assert.Contains("With Forever retention", recorder.EnforceHistoryCap(history, HistoryRetention.Forever, used + 10));
        Assert.Null(recorder.EnforceHistoryCap(history, HistoryRetention.Forever));
        Assert.Null(recorder.EnforceHistoryCap(history, HistoryRetention.ThirtyDays, used));
        Assert.Equal((2, 1), (history.Entries().Count, recorder.Meetings.Count));

        Assert.Null(recorder.EnforceHistoryCap(history, HistoryRetention.ThirtyDays, used - 1));
        Assert.Equal([newest.Id], history.Entries().Select(entry => entry.Id));
        Assert.Single(recorder.Meetings);

        Assert.Null(recorder.EnforceHistoryCap(history, HistoryRetention.SixMonths, 10));
        Assert.Equal([newest.Id], history.Entries().Select(entry => entry.Id)); // never the newest, even over the limit
        Assert.Empty(recorder.Meetings);
        Assert.Empty(meetingStore.Meetings());
        Assert.True(File.Exists(Path.Combine(recordings, "a.wav")));
    }

    /// <summary>The minute timer's purge: what expired leaves the list, the disk and the screen, and a later question does not count it again.</summary>
    [Theory, InlineData(true), InlineData(false)]
    public void APurgeWhileRunningRemovesExpiredMeetingsOnce(bool persists)
    {
        var store = new MeetingStore(Path.Combine(root, "meetings"));
        Meeting old = MeetingTests.NewMeeting(DateTime.UtcNow.AddDays(-31)), recent = MeetingTests.NewMeeting(DateTime.UtcNow.AddDays(-29));
        store.Save(old); store.Save(recent);
        var recorder = Make(persists);
        int changes = 0;
        recorder.Changed += () => changes++;
        var cutoff = HistoryRetention.ThirtyDays.Cutoff(DateTime.UtcNow)!.Value;

        recorder.Purge(HistoryRetention.Forever.Cutoff(DateTime.UtcNow));
        Assert.Equal([old.Id], recorder.Expired(cutoff));
        Assert.True(store.Exists(old.Id)); // asking deletes nothing
        recorder.Purge(cutoff);
        recorder.Purge(cutoff);

        Assert.Equal([recent.Id], store.Meetings().Select(meeting => meeting.Id));
        Assert.Empty(recorder.Expired(cutoff));
        Assert.Equal(persists ? [recent.Id] : [], recorder.Meetings.Select(meeting => meeting.Id));
        Assert.Equal(persists ? 1 : 0, changes); // with History off the list did not change
    }

    [Fact]
    public void AMeetingWhoseFileCannotBeDeletedIsTriedAgain()
    {
        var folder = Path.Combine(root, "meetings");
        var store = new MeetingStore(folder);
        var old = MeetingTests.NewMeeting(DateTime.UtcNow.AddDays(-31));
        store.Save(old);
        var recorder = Make();
        var cutoff = HistoryRetention.ThirtyDays.Cutoff(DateTime.UtcNow)!.Value;
        if (OperatingSystem.IsWindows())
            using (File.Open(Path.Combine(folder, old.Id + ".json"), FileMode.Open, FileAccess.Read, FileShare.Read)) recorder.Purge(cutoff);
        else
        {
            File.SetUnixFileMode(folder, UnixFileMode.UserRead | UnixFileMode.UserExecute);
            try { recorder.Purge(cutoff); }
            finally { File.SetUnixFileMode(folder, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute); }
        }
        Assert.True(store.Exists(old.Id));
        Assert.Single(recorder.Meetings);
        recorder.Purge(cutoff);
        Assert.False(store.Exists(old.Id));
        Assert.Empty(recorder.Meetings);
    }

    static float[] Tone(double seconds) => Enumerable.Range(0, (int)(seconds * AudioFormat.SampleRate)).Select(i => (float)(0.3 * Math.Sin(i * 0.05))).ToArray();

    void Drain(Func<bool> until)
    {
        for (var stop = DateTime.UtcNow.AddSeconds(10); !until() && DateTime.UtcNow < stop; Thread.Sleep(5))
            while (posted.TryDequeue(out var action)) action();
        while (posted.TryDequeue(out var action)) action();
        Assert.True(until());
    }

    [Fact]
    public void ConsentComesFirstAndNothingStartsWithoutIt()
    {
        needsConsent = () => true;
        var recorder = Make();
        Assert.False(recorder.Start(MeetingSource.Everything));
        Assert.Equal(MeetingSource.Everything, recorder.ConsentPending);
        Assert.Empty(audio.Mics);
        needsConsent = () => false;
        Assert.True(recorder.Start(MeetingSource.Everything));
    }

    [Fact]
    public void RecordsBothStreamsTranscribesChunksAndSavesTheFinishedMeeting()
    {
        var recorder = Make();
        Assert.True(recorder.Start(new MeetingSource("Zoom", "zoom")));
        Assert.Single(audio.Mics); Assert.Single(audio.Calls);
        audio.Mics[0].Samples(Tone(2)); audio.Calls[0].Samples(Tone(2));
        clock += 5;
        recorder.Stop();
        Assert.Null(recorder.Live);
        Drain(() => recorder.Meetings[0].Lines.Count == 2);
        var meeting = recorder.Meetings[0];
        Assert.True(meeting.Finished);
        Assert.Equal([MeetingStream.Me, MeetingStream.Them], meeting.Lines.Select(line => line.Stream).Order());
        Assert.Equal("hello there", meeting.Lines[0].Text);
        Assert.Empty(MeetingAudio.Leftovers(Path.Combine(root, "audio"), meeting.Id));
        Assert.Single(new MeetingStore(Path.Combine(root, "meetings")).Meetings());
        Assert.True(new MeetingStore(Path.Combine(root, "meetings")).Meetings()[0].Finished);
    }

    [Fact]
    public void AMicrophoneThatCannotStartCancelsTheMeetingAndLeavesNoFolder()
    {
        audio.MicError = "boom";
        var recorder = Make();
        Assert.False(recorder.Start(MeetingSource.Everything));
        Assert.Null(recorder.Live);
        Assert.Contains("microphone", recorder.Message);
        Assert.Empty(Directory.EnumerateFileSystemEntries(Path.Combine(root, "audio")));
    }

    [Fact]
    public void CallAudioFailureKeepsTheMeetingAndOffersMicrophoneOnly()
    {
        audio.CallError = "not supported";
        var recorder = Make();
        Assert.True(recorder.Start(MeetingSource.Everything));
        Assert.Contains("not supported", recorder.SystemAudioProblem);
        recorder.ContinueWithMicrophoneOnly();
        Assert.Null(recorder.SystemAudioProblem);
        Assert.True(recorder.Live!.Source.MicOnly);
    }

    [Fact]
    public void WithoutProcessLoopbackMeetingsRecordTheMicrophoneOnly()
    {
        audio.CallAudioSupported = false;
        var recorder = Make();
        Assert.True(recorder.Start(MeetingSource.Everything));
        Assert.True(recorder.Live!.Source.MicOnly);
        Assert.Empty(audio.Calls);
    }

    [Fact]
    public void AStalledMicrophoneMarksOneGapAndRestartsUntilAudioReturns()
    {
        var recorder = Make();
        recorder.Start(MeetingSource.MicrophoneOnly);
        audio.Mics[0].Buffers = 5;
        clock += 1; recorder.Tick();
        Assert.Single(audio.Mics);
        clock += 4; recorder.Tick();
        Assert.Equal(2, audio.Mics.Count);
        Assert.Single(recorder.Live!.Gaps);
        Assert.StartsWith("Your microphone stopped", recorder.Warning);
        audio.Mics[1].Buffers = 1;
        clock += 0.2; recorder.Tick();
        Assert.Null(recorder.Warning);
        Assert.Equal(1, audio.Mics[0].Stops);
    }

    [Fact]
    public void ANotYetPlayingCallIsIdleNotAStall()
    {
        var recorder = Make();
        recorder.Start(new MeetingSource("Zoom", "zoom"));
        audio.Calls[0].IsPlaying = false;
        for (int i = 0; i < 20; i++) { clock += 1; audio.Mics[0].Buffers++; recorder.Tick(); }
        Assert.Single(audio.Calls);
        Assert.Empty(recorder.Live!.Gaps);
    }

    [Fact]
    public void TheCallAppReleasingTheMicrophoneAsksWhetherTheMeetingEnded()
    {
        var recorder = Make();
        recorder.Start(new MeetingSource("Zoom", "zoom"));
        audio.MicUse = true;
        clock += 2; audio.Mics[0].Buffers++; audio.Calls[0].Buffers++; recorder.Tick();
        Assert.False(recorder.AskEnded);
        audio.MicUse = false;
        clock += 2; audio.Mics[0].Buffers++; audio.Calls[0].Buffers++; recorder.Tick();
        Assert.True(recorder.AskEnded);
    }

    [Fact]
    public void TenMinutesOfSilenceStopsAndSavesTheMeeting()
    {
        var recorder = Make();
        recorder.Start(MeetingSource.MicrophoneOnly);
        for (int i = 0; i < 61; i++) { clock += 10; audio.Mics[0].Buffers++; recorder.Tick(); }
        Assert.Null(recorder.Live);
        Assert.Contains("silence", recorder.Message);
        Assert.True(recorder.Meetings[0].Finished);
    }

    [Fact]
    public void ACrashLeavesAnOpenMeetingAndChunksThatTheNextLaunchFinishes()
    {
        var first = Make();
        first.Start(MeetingSource.MicrophoneOnly);
        audio.Mics[0].Samples(Tone(25)); // one full chunk written, the rest still buffered in the dead process
        var id = first.Live!.Id;
        Assert.NotEmpty(MeetingAudio.Leftovers(Path.Combine(root, "audio"), id));
        Assert.False(new MeetingStore(Path.Combine(root, "meetings")).Meetings().Single().Finished);

        var relaunched = Make();
        Assert.True(relaunched.Meetings.Single().Finished);
        Assert.Equal(1, relaunched.Leftovers[id]);
        relaunched.RecoverLeftovers();
        Drain(() => relaunched.Meetings[0].Lines.Count == 1);
        Assert.Empty(MeetingAudio.Leftovers(Path.Combine(root, "audio"), id));
        Assert.True(new MeetingStore(Path.Combine(root, "meetings")).Meetings().Single().Lines.Count == 1);
    }

    /// <summary>Ports the failed reads of app/check_meeting_reload.swift.</summary>
    [Fact]
    public void AFailedReadOfTheSavedMeetingsDeletesNothingAndKeepsTheList()
    {
        string folder = Path.Combine(root, "meetings"), chunks = Path.Combine(root, "audio"), speakers = Path.Combine(root, "speakers");
        var history = new HistoryStore(root);
        history.Save(Dictation(5)); history.Save(Dictation(0));
        var meeting = MeetingTests.NewMeeting(DateTime.UtcNow.AddDays(-1));
        new MeetingStore(folder).Save(meeting);
        string Waiting(string id)
        {
            var path = Path.Combine(MeetingAudio.Folder(chunks, id), MeetingAudio.Name(MeetingStream.Me, 0));
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllBytes(path, [1]);
            return path;
        }
        string chunk = Waiting(meeting.Id), orphan = Waiting(Guid.NewGuid().ToString("D")), call = SpeakerAudio.File(speakers, meeting.Id);
        Directory.CreateDirectory(speakers);
        File.WriteAllBytes(call, [1]);
        // A damaged file that cannot be moved to unreadable, because a file has that name, fails the whole read.
        string damaged = Path.Combine(folder, "damaged.json"), blocked = Path.Combine(folder, "unreadable");
        void Break() { File.WriteAllText(damaged, "{"); File.WriteAllText(blocked, ""); }
        Break();

        var recorder = Make();
        Assert.True(recorder.LoadFailed);
        Assert.Empty(recorder.Meetings);
        recorder.Purge(null);
        recorder.Purge(DateTime.UtcNow.AddDays(-30));
        Assert.Null(recorder.EnforceHistoryCap(history, HistoryRetention.SixMonths, 10));
        Assert.All([chunk, orphan, call], path => Assert.True(File.Exists(path)));
        Assert.Equal(2, history.Entries().Count);

        File.Delete(damaged); File.Delete(blocked);
        recorder.Reload();
        Assert.False(recorder.LoadFailed);
        Assert.Equal(meeting.Id, Assert.Single(recorder.Meetings).Id);
        Assert.Equal(1, recorder.Leftovers[meeting.Id]);
        Assert.False(File.Exists(orphan)); // a read that works purges again

        Break();
        recorder.Reload();
        Assert.Equal(meeting.Id, Assert.Single(recorder.Meetings).Id);
        Assert.True(File.Exists(chunk));
    }

    [Fact]
    public void NotesAreWrittenOnTheChosenRouteAndAFailureKeepsTheTranscript()
    {
        route = MeetingNotesRoute.CustomProvider;
        notes = (meeting, _, _) => Task.FromResult(new MeetingNotesWriter.Outcome(new MeetingNotes("Custom Provider", DateTime.UtcNow) { Title = "T" }, new Dictionary<NotesGrounding.Reason, int>()));
        var recorder = Make();
        recorder.Start(MeetingSource.MicrophoneOnly);
        audio.Mics[0].Samples(Tone(2));
        recorder.Stop();
        Drain(() => recorder.Meetings[0].Notes is not null);
        Assert.Equal("T", recorder.Meetings[0].Notes!.Title);

        notes = (_, _, _) => throw new NotesFailure("Set up a Custom Provider to write meeting notes.");
        var id = recorder.Meetings[0].Id;
        recorder.Meetings[0].Notes = null;
        recorder.WriteNotes(id);
        Drain(() => recorder.NotesProblem.ContainsKey(id));
        Assert.Contains("The transcript is saved.", recorder.NotesProblem[id]);
        Assert.Single(recorder.Meetings[0].Lines);
    }

    /// <summary>Ports the consent cases of app/check_meeting_reload.swift.</summary>
    [Fact]
    public void CustomNotesChosenAfterTheStartWaitForTheConsentThatNamesIt()
    {
        var settings = new InMemorySettingsStore();
        MeetingConsent.Acknowledge(settings); // at the start: transcription and notes on this PC
        needsConsent = () => MeetingConsent.Needed(settings, MeetingConsent.SendsToCustom(MeetingTranscription.Local, route));
        var sent = new ConcurrentQueue<bool>();
        notes = (_, lecture, _) => { sent.Enqueue(lecture); return Task.FromResult(new MeetingNotesWriter.Outcome(new MeetingNotes("R", DateTime.UtcNow) { Title = "T" }, new Dictionary<NotesGrounding.Reason, int>())); };
        route = MeetingNotesRoute.LocalModel;
        var recorder = Make();
        int changes = 0;
        recorder.Changed += () => { if (recorder.NotesConsentPending is not null) changes++; };
        Assert.True(recorder.Start(MeetingSource.MicrophoneOnly));
        audio.Mics[0].Samples(Tone(2));
        route = MeetingNotesRoute.CustomProvider; // in Settings, while it records
        recorder.Stop();
        Drain(() => recorder.NotesConsentPending is not null);
        var id = recorder.Meetings[0].Id;
        Assert.Equal((id, false), recorder.NotesConsentPending);
        Assert.True(changes > 0); // the app is told, so it can show the sheet

        // Declined, then asked for by hand: it asks again, for the notes that were asked for.
        recorder.NotesConsentPending = null;
        recorder.WriteNotes(id, lecture: true);
        Assert.Equal((id, true), recorder.NotesConsentPending);
        Assert.Empty(recorder.NotesWriting);
        Assert.Empty(sent);

        recorder.NotesConsentPending = null;
        MeetingConsent.Acknowledge(settings, custom: true);
        recorder.WriteNotes(id, lecture: true);
        Drain(() => recorder.Meetings[0].LectureNotes is not null);
        Assert.Null(recorder.NotesConsentPending);
        Assert.Equal([true], sent);
    }

    [Fact]
    public void NotesOnThisPCNeverAskForTheCustomConsent()
    {
        route = MeetingNotesRoute.LocalModel;
        notes = (_, _, _) => Task.FromResult(new MeetingNotesWriter.Outcome(new MeetingNotes("R", DateTime.UtcNow) { Title = "T" }, new Dictionary<NotesGrounding.Reason, int>()));
        var recorder = Make();
        recorder.Start(MeetingSource.MicrophoneOnly);
        audio.Mics[0].Samples(Tone(2));
        needsConsent = () => true;
        recorder.Stop();
        Drain(() => recorder.Meetings[0].Notes is not null);
        Assert.Null(recorder.NotesConsentPending);
    }

    [Fact]
    public void WithNoRouteChosenTheFirstStopAsks()
    {
        route = null;
        var recorder = Make();
        recorder.Start(MeetingSource.MicrophoneOnly);
        audio.Mics[0].Samples(Tone(2));
        recorder.Stop();
        Drain(() => recorder.NotesChoicePending is not null);
        Assert.Equal(recorder.Meetings[0].Id, recorder.NotesChoicePending);
    }

    [Fact]
    public void CancelAndDeleteRemoveTheMeetingAndItsAudio()
    {
        var recorder = Make();
        recorder.Start(MeetingSource.MicrophoneOnly);
        var id = recorder.Live!.Id;
        recorder.Delete(id);
        Assert.NotNull(recorder.Live); // refused while recording
        recorder.Cancel();
        Assert.Null(recorder.Live);
        Assert.False(Directory.Exists(MeetingAudio.Folder(Path.Combine(root, "audio"), id)));
        Assert.Empty(new MeetingStore(Path.Combine(root, "meetings")).Meetings());
    }

    [Fact]
    public void QuitWhileRecordingWarnsThenShutdownStopsAndSaves()
    {
        var recorder = Make();
        recorder.Start(MeetingSource.MicrophoneOnly);
        Assert.NotNull(recorder.QuitWarning());
        recorder.Shutdown();
        Assert.Null(recorder.Live);
        Assert.True(new MeetingStore(Path.Combine(root, "meetings")).Meetings().Single().Finished);
    }

    [Fact]
    public void AMeetingRecordedWithHistoryOffStaysMarkedAndUnsavedAfterHistoryIsTurnedOnAndQuittingWarns()
    {
        var store = new MeetingStore(Path.Combine(root, "meetings"));
        string Record(MeetingRecorder recorder)
        {
            Assert.True(recorder.Start(MeetingSource.MicrophoneOnly));
            audio.Mics[^1].Samples(Tone(2));
            clock += 5;
            recorder.Stop();
            Drain(() => recorder.Meetings[0].Lines.Count == 1 && recorder.Finishing.Count == 0);
            return recorder.Meetings[0].Id;
        }
        var recorder = Make(persists: false);
        var id = Record(recorder);
        Assert.Empty(recorder.SessionOnly); // History off: the screen says it for all of them, and quitting does not ask
        Assert.Null(recorder.QuitWarning());

        recorder.SetPersists(true);
        Assert.Equal([id], recorder.SessionOnly);
        Assert.Equal("A meeting is kept only until Murmur quits", recorder.QuitWarning()?.Title);

        // Neither an edit, a retry, a reload nor the size limit saves or drops it.
        recorder.SetNotes("mine", id);
        clock += 5;
        recorder.Tick();
        recorder.Reload();
        var history = new HistoryStore(root);
        history.Save(Dictation(0));
        recorder.EnforceHistoryCap(history, HistoryRetention.SixMonths, 10);
        Assert.Equal("mine", Assert.Single(recorder.Meetings).MyNotes);
        Assert.False(store.Exists(id));
        Assert.NotNull(recorder.QuitWarning());

        // A meeting recorded now is saved, and is not marked.
        var saved = Record(recorder);
        Assert.True(store.Exists(saved));
        Assert.Equal([id], recorder.SessionOnly);

        recorder.SetPersists(false);
        Assert.Null(recorder.QuitWarning());
        recorder.SetPersists(true);
        Assert.Equal([id], recorder.SessionOnly);

        recorder.Shutdown();
        Assert.Equal([saved], store.Ids());
        recorder.Delete(id);
        Assert.Null(recorder.QuitWarning());
    }

    [Fact]
    public void AMeetingThatExpiresIsNoLongerCountedAtQuit()
    {
        var recorder = Make(persists: false);
        recorder.Start(MeetingSource.MicrophoneOnly);
        recorder.Stop();
        recorder.SetPersists(true);
        Assert.Single(recorder.SessionOnly);
        recorder.Purge(DateTime.UtcNow.AddMinutes(1));
        Assert.Empty(recorder.Meetings);
        Assert.Null(recorder.QuitWarning());
    }


    [Fact]
    public void SpeakersAreSeparatedAfterStopThenNotesAreWrittenWithTheirLabels()
    {
        route = MeetingNotesRoute.CustomProvider;
        notes = (meeting, _, _) => Task.FromResult(new MeetingNotesWriter.Outcome(new MeetingNotes("Custom Provider", DateTime.UtcNow), new Dictionary<NotesGrounding.Reason, int>()));
        long keptBytes = 0;
        diarize = (audio, threshold, _) =>
        {
            keptBytes = new FileInfo(audio).Length; // the helper reads a finished WAV
            Assert.Equal(MeetingSpeakers.Threshold, threshold);
            return Task.FromResult<IReadOnlyList<SpeakerSegment>?>([new("a", 0, 1000)]);
        };
        var recorder = Make();
        recorder.SpeakersAvailable = true;
        Assert.True(recorder.Start(new MeetingSource("Zoom", "zoom")));
        Assert.Equal(SpeakerState.Pending, recorder.Live!.Speakers!.State);
        audio.Mics[0].Samples(Tone(2)); audio.Calls[0].Samples(Tone(2));
        clock += 5;
        recorder.Stop();
        Drain(() => recorder.Meetings[0].Speakers?.State == SpeakerState.Done && recorder.Meetings[0].Notes is not null);
        Assert.True(keptBytes > SpeakerAudio.Header);
        Assert.Contains(timedCalls, name => name.StartsWith("them-"));
        Assert.DoesNotContain(timedCalls, name => name.StartsWith("me-"));
        Assert.False(File.Exists(SpeakerAudio.File(Path.Combine(root, "speakers"), recorder.Meetings[0].Id)));
        Assert.NotNull(recorder.Meetings[0].Lines.Single(l => l.Stream == MeetingStream.Them).Speaker);
        Assert.Null(recorder.Meetings[0].Lines.Single(l => l.Stream == MeetingStream.Me).Speaker);
    }

    [Fact]
    public void AFailedSeparationLabelsThemAndStillWritesNotesAndDeletesTheAudio()
    {
        route = MeetingNotesRoute.CustomProvider;
        notes = (meeting, _, _) => Task.FromResult(new MeetingNotesWriter.Outcome(new MeetingNotes("Custom Provider", DateTime.UtcNow), new Dictionary<NotesGrounding.Reason, int>()));
        diarize = (_, _, _) => Task.FromResult<IReadOnlyList<SpeakerSegment>?>(null);
        var recorder = Make();
        recorder.SpeakersAvailable = true;
        recorder.Start(new MeetingSource("Zoom", "zoom"));
        audio.Calls[0].Samples(Tone(2));
        recorder.Stop();
        Drain(() => recorder.Meetings[0].Speakers?.State == SpeakerState.Failed && recorder.Meetings[0].Notes is not null);
        Assert.False(File.Exists(SpeakerAudio.File(Path.Combine(root, "speakers"), recorder.Meetings[0].Id)));
        Assert.Equal("helper-failed", recorder.Meetings[0].Speakers!.Failure);
    }

    [Fact]
    public void SkipCancelsARunningSeparationAndMicrophoneOnlyMeetingsAreNotSeparatedUnlessAsked()
    {
        var started = new ManualResetEventSlim(); CancellationToken seen = default;
        diarize = async (_, _, token) => { seen = token; started.Set(); await Task.Delay(Timeout.Infinite, token); return null; };
        var recorder = Make();
        recorder.SpeakersAvailable = true;
        recorder.Start(MeetingSource.MicrophoneOnly);
        Assert.Null(recorder.Live!.Speakers);
        recorder.Cancel();
        recorder.SeparateRoomSpeakers = true;
        recorder.Start(MeetingSource.MicrophoneOnly);
        Assert.NotNull(recorder.Live!.Speakers);
        audio.Mics[1].Samples(Tone(2));
        recorder.Stop();
        Drain(() => started.IsSet);
        var id = recorder.Meetings[0].Id;
        recorder.SkipSeparation(id);
        Assert.True(seen.IsCancellationRequested);
        Assert.Equal(SpeakerState.Skipped, recorder.Meetings[0].Speakers!.State);
        Assert.Empty(recorder.Separating);
    }

    [Fact]
    public void ARelaunchResumesAPendingSeparationFromTheKeptAudio()
    {
        var started = new ManualResetEventSlim();
        diarize = async (_, _, token) => { started.Set(); await Task.Delay(Timeout.Infinite, token); return null; };
        var first = Make();
        first.SpeakersAvailable = true;
        first.Start(new MeetingSource("Zoom", "zoom"));
        audio.Calls[0].Samples(Tone(2));
        first.Stop();
        Drain(() => started.IsSet);
        first.Shutdown(); // quitting mid-separation leaves the meeting pending and its audio on disk
        var id = first.Meetings[0].Id;
        Assert.True(File.Exists(SpeakerAudio.File(Path.Combine(root, "speakers"), id)));

        diarize = (_, _, _) => Task.FromResult<IReadOnlyList<SpeakerSegment>?>([new("a", 0, 1000)]);
        var second = Make();
        second.SpeakersAvailable = true;
        second.Reload();
        Drain(() => second.Meetings[0].Speakers?.State == SpeakerState.Done);
        Assert.False(File.Exists(SpeakerAudio.File(Path.Combine(root, "speakers"), id)));
    }

    [Fact]
    public void ACloudChunkThatFailsIsTranscribedOnThisPcAndMarked()
    {
        var recorder = Make();
        Assert.True(recorder.Start(MeetingSource.MicrophoneOnly, (_, _) => Task.FromResult<MeetingCloudResult>(new MeetingCloudResult.Failed()), "Custom Provider"));
        Assert.Equal("Custom Provider", recorder.Live!.TranscribedBy);
        audio.Mics[0].Samples(Tone(2));
        recorder.Stop();
        Drain(() => recorder.Meetings[0].Lines.Count == 1);
        Assert.True(recorder.Meetings[0].Lines[0].LocalFallback);
        Assert.Empty(timedCalls); // cloud meetings are assigned whole, not timed
    }

    [Fact]
    public void ACloudSuccessUsesTheCloudTextAndNeverTheLocalHelper()
    {
        var recorder = Make();
        recorder.Start(MeetingSource.MicrophoneOnly, (_, _) => Task.FromResult<MeetingCloudResult>(new MeetingCloudResult.Text("from the cloud")), "Custom Provider");
        audio.Mics[0].Samples(Tone(2));
        recorder.Stop();
        Drain(() => recorder.Meetings[0].Lines.Count == 1);
        Assert.Equal("from the cloud", recorder.Meetings[0].Lines[0].Text);
        Assert.Empty(transcribed);
    }

    [Fact]
    public void FiveSecondsOfPlayingSilenceShowsTheConditionalNoticeAndHearingLatchesIt()
    {
        var recorder = Make();
        recorder.Start(new MeetingSource("Zoom", "zoom"));
        var call = audio.Calls[0];
        call.HeardSignal = false; call.IsPlaying = true;
        for (int i = 0; i < 5; i++) { clock += 1; audio.Mics[0].Buffers++; call.Buffers++; recorder.Tick(); }
        Assert.Null(recorder.SystemAudioProblem); // under 5 s of playing silence
        clock += 1; audio.Mics[0].Buffers++; call.Buffers++; recorder.Tick();
        Assert.Equal(SystemAudioWatch.NoAudioMessage, recorder.SystemAudioProblem);
        Assert.False(recorder.Live!.Source.MicOnly); // never switches on its own
        call.HeardSignal = true;
        clock += 0.2; audio.Mics[0].Buffers++; call.Buffers++; recorder.Tick();
        Assert.Null(recorder.SystemAudioProblem); // hearing the call clears the notice
        // A rebuilt tap starts with HeardSignal false again; the meeting's heard latch keeps the notice off.
        call.HeardSignal = false;
        for (int i = 0; i < 23; i++) { clock += 1; audio.Mics[0].Buffers++; call.Buffers++; recorder.Tick(); }
        Assert.Null(recorder.SystemAudioProblem);
        Assert.False(recorder.Live!.Source.MicOnly);
    }

    [Fact]
    public void AQuietTapThatStallsWhileTheNoticeShowsIsStillRebuilt()
    {
        var recorder = Make();
        recorder.Start(new MeetingSource("Zoom", "zoom"));
        var call = audio.Calls[0];
        call.HeardSignal = false; call.IsPlaying = true;
        for (int i = 0; i < 6; i++) { clock += 1; audio.Mics[0].Buffers++; call.Buffers++; recorder.Tick(); }
        Assert.Equal(SystemAudioWatch.NoAudioMessage, recorder.SystemAudioProblem);
        // The tap now stops delivering buffers while the call app still plays: the stall watch must rebuild it even
        // though the no-call-audio notice is showing, or the notice could never clear.
        for (int i = 0; i < 4; i++) { clock += 1; audio.Mics[0].Buffers++; recorder.Tick(); }
        Assert.Equal(2, audio.Calls.Count);
        Assert.Single(recorder.Live!.Gaps);
        Assert.StartsWith("The call's audio stopped", recorder.Warning);
    }

    [Fact]
    public void SwitchingToMicrophoneOnlyStopsTheCallTapAndNeverRestartsIt()
    {
        var recorder = Make();
        recorder.Start(new MeetingSource("Zoom", "zoom"));
        var call = audio.Calls[0];
        call.HeardSignal = false; call.IsPlaying = true;
        for (int i = 0; i < 6; i++) { clock += 1; audio.Mics[0].Buffers++; call.Buffers++; recorder.Tick(); }
        Assert.Equal(SystemAudioWatch.NoAudioMessage, recorder.SystemAudioProblem);
        recorder.ContinueWithMicrophoneOnly();
        Assert.True(recorder.Live!.Source.MicOnly);
        Assert.Null(recorder.SystemAudioProblem);
        Assert.Equal(1, call.Stops);
        for (int i = 0; i < 20; i++) { clock += 1; audio.Mics[0].Buffers++; recorder.Tick(); }
        Assert.Single(audio.Calls); // microphone-only never rebuilds or restarts the call stream
    }

    [Fact]
    public void AfterAMinuteWithNoCallAudioTheWarningStatesTheConditionUntilTheCallIsHeard()
    {
        var recorder = Make();
        recorder.Start(new MeetingSource("Zoom", "zoom"));
        var call = audio.Calls[0];
        call.HeardSignal = false; call.IsPlaying = false; // nothing playing: no 5 s notice
        for (int i = 0; i < 61; i++) { clock += 1; audio.Mics[0].Buffers++; recorder.Tick(); }
        Assert.Null(recorder.SystemAudioProblem);
        Assert.Equal(SystemAudioWatch.NoAudioWarning, recorder.Warning);
        call.HeardSignal = true; call.IsPlaying = true; call.Buffers++;
        clock += 1; audio.Mics[0].Buffers++; recorder.Tick();
        Assert.Null(recorder.Warning);
    }

    public void Dispose() { try { Directory.Delete(root, true); } catch (IOException) { } }
}
