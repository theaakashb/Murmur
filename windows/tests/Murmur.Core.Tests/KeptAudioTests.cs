using System.Collections.Concurrent;
using Murmur.Core;

namespace Murmur.Core.Tests;

/// <summary>Kept meeting audio: ports the kept-audio cases of app/check_speaker_flow.swift and app/check_meeting_reload.swift, and covers MeetingPlayer.</summary>
public sealed class KeptAudioTests : IDisposable
{
    readonly string root = Path.Combine(Path.GetTempPath(), "murmur-kept-" + Guid.NewGuid().ToString("N"));
    string Kept => Path.Combine(root, "meeting-audio");
    string Saved => Path.Combine(root, "meetings");
    readonly ConcurrentQueue<Action> posted = new();
    readonly FakeAudio audio = new();
    readonly List<FakePlayback> opened = [];
    double clock = 1000;
    bool keep = true, consentAsked;
    Func<bool, bool> consent = _ => false;
    Func<string, string, Task> compress = (wav, partial) => { File.Copy(wav, partial, true); return Task.CompletedTask; };

    sealed class Stream(Action<float[]> samples) : IMeetingStream
    {
        public Action<float[]> Samples { get; } = samples;
        public double Level => 0;
        public long Buffers => 0;
        public bool HeardSignal => true;
        public bool IsPlaying => true;
        public bool Refresh() => true;
        public void Stop() { }
    }

    sealed class FakeAudio : IMeetingAudio
    {
        public Stream? Mic, Call;
        public bool CallAudioSupported => true;
        public IMeetingStream StartMicrophone(Action<float[]> samples) => Mic = new(samples);
        public IMeetingStream StartCall(MeetingSource source, Action<float[]> samples) => Call = new(samples);
        public bool CallAppUsesMicrophone(string processName) => false;
    }

    sealed class FakePlayback(string file) : IMeetingPlayback
    {
        public string File { get; } = file;
        public double Seconds => 60;
        public double Position { get; set; }
        public bool Ended { get; set; }
        public bool Failed { get; set; }
        public bool Playing, Disposed;
        public void Play() { Playing = true; Ended = false; }
        public void Pause() => Playing = false;
        public void Dispose() { Disposed = true; Playing = false; }
    }

    MeetingRecorder Make(bool persists = true, bool store = true)
    {
        var recorder = new MeetingRecorder();
        recorder.Wire(new(store ? new MeetingStore(Saved) : null, Path.Combine(root, "chunks"), persists, audio,
            (_, _) => Task.FromResult<ChunkText?>(new("hello there")), () => clock, posted.Enqueue, text => text, () => MeetingNotesRoute.None, null,
            keeps => { consentAsked = true; return consent(keeps); },
            KeptRoot: Kept, KeepAudio: () => keep, CompressAudio: (wav, partial) => compress(wav, partial),
            OpenAudio: file => { var playback = new FakePlayback(file); opened.Add(playback); return playback; }));
        return recorder;
    }

    void Drain(Func<bool> until)
    {
        for (var stop = DateTime.UtcNow.AddSeconds(10); !until() && DateTime.UtcNow < stop; Thread.Sleep(5))
            while (posted.TryDequeue(out var action)) action();
        while (posted.TryDequeue(out var action)) action();
        Assert.True(until());
    }

    string[] Files(string id) => !Directory.Exists(Kept) ? [] : Directory.GetFiles(Kept).Select(path => Path.GetFileName(path)!).Where(name => name.StartsWith(id, StringComparison.Ordinal)).Order().ToArray();
    static float[] Flat(float value, double seconds) => Enumerable.Repeat(value, (int)(seconds * AudioFormat.SampleRate)).ToArray();

    /// <summary>A whole meeting: both streams for two seconds, then Stop.</summary>
    string Record(MeetingRecorder recorder, Action? beforeStop = null)
    {
        Assert.True(recorder.Start(new MeetingSource("Zoom", "zoom")));
        var id = recorder.Live!.Id;
        audio.Mic!.Samples(Flat(0.25f, 2)); audio.Call!.Samples(Flat(0.5f, 2));
        beforeStop?.Invoke();
        clock += 2;
        recorder.Stop();
        return id;
    }

    string Finished(double daysAgo = 0)
    {
        var meeting = MeetingTests.NewMeeting(DateTime.UtcNow.AddDays(-daysAgo));
        meeting.Finished = true;
        new MeetingStore(Saved).Save(meeting);
        AddWav(meeting.Id);
        return meeting.Id;
    }
    void AddWav(string id) => SpeakerAudio.Write(WAVAudio.EncodePCM16(Flat(0.25f, 1), AudioFormat.SampleRate), 0, KeptAudio.Wav(Kept, id));

    [Fact]
    public void AMeetingStartedWithTheSwitchOnKeepsBothStreamsInOneCompressedFile()
    {
        float[]? mixed = null;
        compress = (wav, partial) => { mixed = WAVAudio.Decode(File.ReadAllBytes(wav))!.Samples; return File.WriteAllBytesAsync(partial, new byte[100]); };
        var recorder = Make();
        var id = Record(recorder, () => { Assert.True(recorder.LiveKeepsAudio); keep = false; }); // the switch counts when the meeting starts
        Assert.False(recorder.LiveKeepsAudio);
        Drain(() => recorder.Meetings[0].Lines.Count == 2 && KeptAudio.Uncompressed(Kept).Count == 0);
        Assert.Equal([id + ".mp3"], Files(id));
        Assert.Equal(100, recorder.Kept[id]);
        Assert.Equal(2 * AudioFormat.SampleRate, mixed!.Length);
        Assert.InRange(mixed[AudioFormat.SampleRate], 0.74f, 0.76f);
        Assert.Null(recorder.Message);

        var without = Record(recorder);
        Drain(() => recorder.Meetings[0].Lines.Count == 2);
        Assert.Empty(Files(without));
        Assert.False(recorder.Kept.ContainsKey(without));
        Assert.Equal([id + ".mp3"], Files(id));
    }

    [Fact]
    public void AFailedCompressionKeepsTheWavAndTheNextLaunchTriesAgain()
    {
        compress = (_, partial) => { File.WriteAllText(partial, "half"); throw new IOException("synthetic"); };
        var recorder = Make();
        var id = Record(recorder);
        Drain(() => Files(id).Length == 1 && recorder.Kept.ContainsKey(id));
        Assert.Equal([id + ".wav"], Files(id));
        Assert.Equal(KeptAudio.Wav(Kept, id), KeptAudio.FilePath(Kept, id));
        compress = (_, partial) => File.WriteAllTextAsync(partial, "whole");
        recorder = Make();
        Drain(() => KeptAudio.Uncompressed(Kept).Count == 0);
        Assert.Equal([id + ".mp3"], Files(id));
    }

    [Fact]
    public void DeletingTheAudioTheMeetingOrTheRecordingRemovesIt()
    {
        string first = Finished(), second = Finished();
        var recorder = Make();
        Drain(() => KeptAudio.Uncompressed(Kept).Count == 0);
        recorder.Play(first);
        recorder.DeleteAudio(first);
        Assert.True(opened[0].Disposed);
        Assert.Null(recorder.Player.Meeting);
        Assert.Empty(Files(first));
        Assert.False(recorder.Kept.ContainsKey(first));
        Assert.Equal(2, recorder.Meetings.Count); // the transcript stays
        Assert.NotEmpty(Files(second));
        recorder.Delete(second);
        Assert.Empty(Files(second));

        Assert.True(recorder.Start(MeetingSource.MicrophoneOnly));
        var live = recorder.Live!.Id;
        for (int i = 0; i < 20; i++) audio.Mic!.Samples(Flat(0.25f, 1)); // long enough for a chunk before Stop
        Assert.NotEmpty(Files(live));
        recorder.Cancel();
        Assert.Empty(Files(live));
    }

    [Fact]
    public void AudioDeletedWhileItIsCompressedDoesNotComeBack()
    {
        var gate = new TaskCompletionSource();
        compress = async (_, partial) => { await File.WriteAllTextAsync(partial, "new"); await gate.Task; await File.WriteAllTextAsync(partial, "new"); };
        var id = Finished();
        var recorder = Make();
        for (var stop = DateTime.UtcNow.AddSeconds(10); Files(id).Length < 2 && DateTime.UtcNow < stop;) Thread.Sleep(5);
        recorder.DeleteAudio(id);
        gate.SetResult();
        for (var stop = DateTime.UtcNow.AddSeconds(10); posted.IsEmpty && DateTime.UtcNow < stop;) Thread.Sleep(5);
        Assert.NotEmpty(Files(id)); // what the compression still wrote
        Drain(() => Files(id).Length == 0);
        Assert.Empty(recorder.Kept);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void RetentionDeletesTheAudioWithItsMeetingAlsoWhileHistoryIsOff(bool persists)
    {
        string old = Finished(40), recent = Finished(1);
        var recorder = Make(persists);
        Drain(() => !persists || KeptAudio.Uncompressed(Kept).Count == 0);
        Assert.NotEmpty(Files(old)); // a launch with History off lists no saved meeting, and still keeps its audio
        recorder.Purge(DateTime.UtcNow.AddDays(-30));
        Assert.Empty(Files(old));
        Assert.NotEmpty(Files(recent));
        Assert.Equal([recent], new MeetingStore(Saved).Meetings().Select(meeting => meeting.Id));
    }

    [Fact]
    public void TheHistoryLimitDeletesTheAudioWithItsMeeting()
    {
        string old = Finished(3), recent = Finished(1);
        var recorder = Make();
        recorder.EnforceHistoryCap(new HistoryStore(root), HistoryRetention.ThirtyDays, 10);
        Assert.Empty(Files(old));
        Assert.NotEmpty(Files(recent));
    }

    [Fact]
    public void AudioOfADamagedMeetingStaysUntilItsFileExpiresAndAudioWithoutAMeetingGoes()
    {
        string damaged = Finished(), orphan = Guid.NewGuid().ToString("D");
        AddWav(orphan);
        File.WriteAllText(Path.Combine(Saved, damaged + ".json"), "{");
        var recorder = Make();
        Assert.Empty(recorder.Meetings);
        Assert.Empty(Files(orphan));
        Assert.NotEmpty(Files(damaged));
        recorder = Make(); // the damaged file is in unreadable\ now
        Assert.NotEmpty(Files(damaged));
        var moved = Assert.Single(Directory.GetFiles(Path.Combine(Saved, "unreadable")));
        File.SetLastWriteTimeUtc(moved, DateTime.UtcNow.AddDays(-40));
        recorder.Purge(DateTime.UtcNow.AddDays(-30));
        Assert.Empty(Files(damaged));
    }

    [Fact]
    public void NothingIsDeletedWhenTheSavedMeetingsCannotBeRead()
    {
        var id = Finished();
        Make(store: false);
        Assert.NotEmpty(Files(id));
    }

    [Fact]
    public void HistoryOffKeepsNoAudioAndTurningItOffDropsTheLiveMeetings()
    {
        var recorder = Make(persists: false);
        Assert.False(recorder.KeepsAudio);
        Assert.Empty(Files(Record(recorder)));
        recorder.SetPersists(true);
        Assert.Single(recorder.Meetings); // this session's meeting stays in the list
        Assert.True(recorder.KeepsAudio);
        var id = Record(recorder, () => { recorder.SetPersists(false); Assert.False(recorder.LiveKeepsAudio); });
        Drain(() => recorder.Meetings[0].Lines.Count == 2);
        Assert.Equal(id, recorder.Meetings[0].Id);
        var unsaved = Record(recorder); // a meeting after the switch leaves nothing on disk
        Assert.False(File.Exists(Path.Combine(Saved, unsaved + ".json")));
        Assert.Empty(Files(id));
        Assert.Empty(recorder.Kept);
    }

    [Fact]
    public void WithHistoryOffASavedMeetingIsStillDeletedAndKeptUpToDate()
    {
        string deleted = Finished(), edited = Finished();
        var recorder = Make();
        recorder.SetPersists(false);
        recorder.Delete(deleted);
        Assert.False(File.Exists(Path.Combine(Saved, deleted + ".json")));
        recorder.SetNotes("my note", edited);
        recorder.SetPersists(true);
        Assert.Equal("my note", Assert.Single(recorder.Meetings).MyNotes);
    }

    [Fact]
    public void AMeetingStoppedJustBeforeHistoryGoesOffKeepsItsLastLines()
    {
        var recorder = Make();
        var id = Record(recorder);
        recorder.SetPersists(false); // the last lines are not delivered yet
        Drain(() => recorder.Meetings[0].Lines.Count == 2);
        Assert.Equal(2, new MeetingStore(Saved).Meetings().Single(meeting => meeting.Id == id).Lines.Count);
    }

    [Fact]
    public void AMeetingStillRecordingWhenHistoryGoesOffLeavesNoFileAndIsNotLostWhenItIsTurnedOn()
    {
        var recorder = Make();
        var id = Record(recorder, () => { Assert.True(File.Exists(Path.Combine(Saved, recorder.Live!.Id + ".json"))); recorder.SetPersists(false); });
        Drain(() => recorder.Meetings[0].Lines.Count == 2);
        Assert.False(File.Exists(Path.Combine(Saved, id + ".json")));
        recorder.SetPersists(true);
        var meeting = Assert.Single(recorder.Meetings);
        Assert.True(meeting.Finished);
        Assert.Equal(2, meeting.Lines.Count);
    }

    [Fact]
    public void ACrashAfterHistoryGoesOffDuringAMeetingLeavesNothingOfItAndKeepsFinishedMeetings()
    {
        var finished = Finished();
        var recorder = Make();
        Drain(() => KeptAudio.Uncompressed(Kept).Count == 0);
        Assert.True(recorder.Start(new MeetingSource("Zoom", "zoom")));
        var id = recorder.Live!.Id;
        void Talk() { for (int i = 0; i < 20; i++) { audio.Mic!.Samples(Flat(0.25f, 1)); audio.Call!.Samples(Flat(0.5f, 1)); } } // long enough for a chunk before Stop
        Talk();
        Assert.True(File.Exists(Path.Combine(Saved, id + ".json")));
        Assert.NotEmpty(Files(id));

        recorder.SetPersists(false);
        Talk(); // the streams opened before the switch go on
        clock += 5;
        recorder.Tick();
        Assert.False(File.Exists(Path.Combine(Saved, id + ".json")));
        Assert.Empty(Files(id));

        posted.Clear(); // the crash: no Stop, and nothing more is delivered
        recorder = Make(persists: false);
        Assert.False(File.Exists(Path.Combine(Saved, id + ".json")));
        Assert.Empty(Files(id));
        Assert.False(Directory.Exists(MeetingAudio.Folder(Path.Combine(root, "chunks"), id)));
        Assert.True(File.Exists(Path.Combine(Saved, finished + ".json")));
        Assert.NotEmpty(Files(finished));
    }

    [Fact]
    public void HistoryTurnedOffAndOnAgainDuringAMeetingSavesTheWholeTranscriptWithoutAudio()
    {
        var recorder = Make();
        var id = Record(recorder, () => { recorder.SetPersists(false); recorder.SetPersists(true); Assert.False(recorder.LiveKeepsAudio); });
        Drain(() => recorder.Meetings[0].Lines.Count == 2);
        Assert.Equal(2, new MeetingStore(Saved).Meetings().Single(meeting => meeting.Id == id).Lines.Count);
        Assert.Empty(Files(id));
        Assert.Null(recorder.Message);
    }

    [Fact]
    public void ConsentIsAskedForTheSwitchAndAMissingPartIsReported()
    {
        consent = keeps => keeps;
        var recorder = Make();
        Assert.False(recorder.Start(MeetingSource.MicrophoneOnly));
        Assert.True(consentAsked);
        Assert.Equal(MeetingSource.MicrophoneOnly, recorder.ConsentPending);
        keep = false;
        Assert.True(recorder.Start(MeetingSource.MicrophoneOnly));
        recorder.Cancel();

        consent = _ => false; keep = true;
        Directory.CreateDirectory(root);
        if (Directory.Exists(Kept)) Directory.Delete(Kept, true);
        File.WriteAllText(Kept, "not a folder");
        Record(recorder);
        Assert.Contains("could not be kept", recorder.Message);
        Drain(() => recorder.Meetings[0].Lines.Count == 2); // the transcript is not affected
    }

    [Fact]
    public void ALineOrTheWholeMeetingPlaysAndPlaybackStopsForARecording()
    {
        string first = Finished(), second = Finished();
        var recorder = Make();
        Drain(() => KeptAudio.Uncompressed(Kept).Count == 0);
        var player = recorder.Player;
        recorder.Play(first, 12);
        Assert.Equal((KeptAudio.Compressed(Kept, first), 12d, true), (opened[0].File, opened[0].Position, opened[0].Playing));
        Assert.True(player.Plays(first, 12, 15));
        Assert.False(player.Plays(first, 11, 15)); // an overlapping line
        Assert.False(player.Plays(second, 12, 15));
        opened[0].Position = 15; recorder.Tick();
        Assert.True(player.IsPlaying);
        Assert.False(player.Plays(first, 12, 15)); // the line is over, the audio goes on
        player.Seek(30);
        Assert.Null(player.Start);
        player.Pause();
        recorder.Play(first); // goes on where it was paused
        Assert.Equal(30, opened[0].Position);
        opened[0].Ended = true; recorder.Tick();
        Assert.Equal((false, 0d, first), (player.IsPlaying, player.Time, player.Meeting));

        recorder.Play(second);
        Assert.True(opened[0].Disposed);
        opened[1].Failed = true; recorder.Tick();
        Assert.Equal("This meeting's audio could not be played.", recorder.Message);
        Assert.Null(player.Meeting);

        recorder.Message = null;
        recorder.Play(Guid.NewGuid().ToString("D"));
        Assert.Equal("This meeting's audio could not be played.", recorder.Message);

        recorder.Play(first);
        Assert.True(recorder.Start(MeetingSource.MicrophoneOnly));
        Assert.True(opened[2].Disposed);
        recorder.Play(first);
        Assert.Contains("Stop the recording", recorder.Message);
        Assert.Equal(3, opened.Count);
    }

    [Fact]
    public void ALinkedFolderIsNotRead()
    {
        var outside = Path.Combine(root, "outside");
        Directory.CreateDirectory(outside);
        var id = Guid.NewGuid().ToString("D");
        File.WriteAllText(Path.Combine(outside, id + ".wav"), "x");
        try { Directory.CreateSymbolicLink(Kept, outside); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return; } // Windows without the privilege
        Assert.Null(KeptAudio.FilePath(Kept, id));
        Assert.Equal(0, KeptAudio.Purge(Kept, new HashSet<string>()));
        KeptAudio.Delete(Kept, id);
        Assert.True(File.Exists(Path.Combine(outside, id + ".wav")));
    }

    public void Dispose() { try { if (Directory.Exists(root)) FileLinks.DeleteTree(root); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { } }
}

public class FlowRowsTests
{
    [Fact]
    public void ItemsGoOnToANextRowWhenTheRowIsFull()
    {
        var sizes = Enumerable.Repeat((60d, 20d), 11).Append((60d, 10d)).ToArray();
        var (places, width, height) = FlowRows.Arrange(sizes, 280); // 4 x 60 + 3 x 8 = 264
        Assert.Equal([0, 68, 136, 204, 0, 68, 136, 204, 0, 68, 136, 204], places.Select(place => place.X));
        Assert.Equal([0, 0, 0, 0, 26, 26, 26, 26, 52, 52, 52, 57], places.Select(place => place.Y)); // the low one is centred in its row
        Assert.Equal((264, 72), (width, height));
        Assert.Equal((808, 20), (FlowRows.Arrange(sizes, double.PositiveInfinity).Width, FlowRows.Arrange(sizes, double.PositiveInfinity).Height));
        Assert.Equal([0, 26], FlowRows.Arrange([(400, 20), (400, 20)], 280).Places.Select(place => place.Y)); // wider than the row
        Assert.Equal((0, 0), (FlowRows.Arrange([], 280).Width, FlowRows.Arrange([], 280).Height));
    }
}
