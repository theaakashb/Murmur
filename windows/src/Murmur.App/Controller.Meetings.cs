using System.Diagnostics;
using Murmur.Core;
using Murmur.Platform;

namespace Murmur.App;

/// <summary>
/// Meeting capture wiring (app/MeetingRecorder.swift, app/Controller.swift meeting parts): the Core <see cref="MeetingRecorder"/> over WASAPI, local chunk
/// transcription through the warm speech helper or the cloud transcriber, speaker separation, notes through the Custom Provider route, and the call detector. The consent and notes-route sheets are MeetingSheets; the Meetings screen and the call offer panel are views.
/// </summary>
internal sealed partial class Controller
{
    readonly MeetingRecorder meetings = new();
    readonly CallDetector callDetector = new();
    readonly Stopwatch meetingClock = Stopwatch.StartNew();
    Microsoft.UI.Dispatching.DispatcherQueueTimer? meetingTick;
    MeetingSheets? sheets;
    bool notesSheetOpen, startSheetOpen;
    int detectionBusy;
    double lastDetection;
    bool testing => Environment.GetEnvironmentVariable("MURMUR_DATA_DIR") is { Length: > 0 };

    public MeetingRecorder Meetings => meetings;
    public bool MeetingLive => meetings.Live is not null;
    /// <summary>A call app started using the microphone (CallDetector). The UI worker shows the offer; <see cref="StartMeeting"/> with its Source accepts it.</summary>
    public event Action<CallOffer>? CallOffered;
    long callOfferedAt;
    /// <summary>The call offer is on screen (it hides itself after <see cref="CallDetector.OfferLifetime"/> seconds); tips wait for it.</summary>
    public bool CallOfferShowing => callOfferedAt != 0 && System.Diagnostics.Stopwatch.GetElapsedTime(callOfferedAt).TotalSeconds < CallDetector.OfferLifetime;

    void InitMeetings()
    {
        sheets = new MeetingSheets(s);
        WireMeetings();
        meetings.Changed += OnMeetingChanged;
        InitHistoryExpiry();
        meetings.RecoverLeftovers();
        meetingTick = ui.CreateTimer();
        meetingTick.Interval = TimeSpan.FromSeconds(MeetingLimits.TickInterval);
        meetingTick.Tick += (_, _) => MeetingTick();
        meetingTick.Start();
    }

    /// <summary>(Re)points the recorder at the current data folders. Everything it needs comes in here, so Delete All and Restore can wire it again.</summary>
    void WireMeetings()
    {
        MeetingStore? store = null;
        try { store = new MeetingStore(s.Locations.Meetings); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or StoreError or RetentionError) { }
        meetings.Wire(new(store, store is null ? null : s.Locations.MeetingAudio, s.Settings.Get(Prefs.HistoryMode).PersistsTranscripts(),
            new WasapiMeetingAudio(() => s.Settings.Get(Prefs.InputDeviceUID) is { Length: > 0 } id ? id : null),
            s.Local.HelperPresent ? s.Local.TranscribeChunkAsync : null, () => meetingClock.Elapsed.TotalSeconds, action => ui.TryEnqueue(() => action()),
            text => s.Dictionary?.Apply(text) ?? text, LoadNotesRoute, WriteMeetingNotes, keepsAudio => !testing && MeetingConsent.Needed(s.Settings, SendsToCustom, keepsAudio),
            Path.Combine(s.Locations.RetryAudio, "speakers"), s.Local.HelperPresent ? s.Local.TranscribeChunkTimedAsync : null, DiarizeAsync,
            s.Locations.KeptAudio, () => s.Settings.Get(Prefs.KeepMeetingAudio), MeetingAudioFile.CompressAsync, MeetingPlayback.Open));
        RefreshSpeakerModels();
    }

    bool SendsToCustom => MeetingConsent.SendsToCustom(MeetingRoute.Load(s.Settings), LoadNotesRoute());

    void ShutdownMeetings()
    {
        meetingTick?.Stop();
        expiryTimer?.Stop();
        meetings.Shutdown();
    }

    /// <summary>Delete All or Restore replaced the data folders: forget everything held in memory and open the new ones. (Called after <c>AppServices.ReopenData</c>.)</summary>
    public void ResetMeetings()
    {
        meetings.Cancel();
        meetings.Shutdown();
        meetings.Meetings.Clear();
        WireMeetings();
        EnforceHistoryCap();
    }

    // --- speaker separation ---
    string SegmentationFolder => s.SpeakerSegmentationSlot.Downloader?.Target ?? "";
    string EmbeddingModel => Path.Combine(s.SpeakerEmbeddingSlot.Downloader?.Target ?? "", ModelFacts.SpeakerEmbeddingFile);
    bool SpeakerSwitch(string key) => s.Settings.Get(key) as bool? ?? false;

    bool SpeakerModelsVerified()
    {
        try
        {
            if (!File.Exists(Path.Combine(SegmentationFolder, ModelFacts.SpeakerSegmentationFile)) || !File.Exists(EmbeddingModel)) return false;
            foreach (var slot in new[] { s.SpeakerSegmentationSlot, s.SpeakerEmbeddingSlot })
            {
                if (slot is not { Downloader: { } downloader, Manifest: { } manifest }) return false;
                ModelVerificationCache.Shared.Verify(downloader.Target, manifest);
            }
            return true;
        }
        catch (RetentionError) { return false; }
    }

    /// <summary>Whether a meeting started now keeps the call's audio for separation: the switch is on and both models are present and match their pins. Read when a meeting starts. Settings calls this after the switch or a download changes.</summary>
    public void RefreshSpeakerModels()
    {
        bool on = SpeakerSwitch(SpeakerFacts.SettingKey);
        meetings.SpeakersAvailable = on && SpeakerModelsVerified();
        meetings.SeparateRoomSpeakers = on && SpeakerSwitch(SpeakerFacts.RoomKey);
        meetings.SpeakersWanted = on;
    }

    Task<IReadOnlyList<SpeakerSegment>?> DiarizeAsync(string audio, double threshold, CancellationToken ct) =>
        SpeakerRunner.RunAsync(s.Local.HelperPath, SegmentationFolder, EmbeddingModel, audio, threshold, SpeakerModelsVerified, ct);

    MeetingNotesRoute? LoadNotesRoute() => MeetingNotesRoutes.Load(s.Settings) ?? (testing ? MeetingNotesRoute.None : null);

    /// <summary>Notes on the Custom Provider route (spec "Meeting capture"). A missing address, model or key is a content-free NotesFailure the recorder shows.</summary>
    Task<MeetingNotesWriter.Outcome> WriteMeetingNotes(Meeting meeting, bool lecture, CancellationToken ct)
    {
        var route = MeetingNotesRoutes.Load(s.Settings) ?? MeetingNotesRoute.None;
        if (route == MeetingNotesRoute.LocalModel) return WriteLocalNotes(meeting, lecture, ct);
        var routes = RouteSettings.Load(s.Settings);
        var provider = route == MeetingNotesRoute.None ? null
            : Routes.MakeCleanupProvider(CleanupChoice.CustomAPI, s.Key(ProviderID.CustomCleanup), routes.CustomAPIBaseURL, routes.CustomAPIModel, routes.CustomAPIReasoningEffort);
        return MeetingNotesWriter.WriteAsync(meeting, route, provider, lecture, cancellationToken: ct);
    }

    static readonly SemaphoreSlim localNotesTurn = new(1, 1);

    /// <summary>Notes on this PC: Gemma 3 4B in the cleanup helper's notes mode, Vulkan when the GPU can offload and "Use GPU when available" is on, else CPU at low priority.
    /// One write at a time (the model is 2.5 GB). Reports finished and planned steps to the Meetings screen as it goes.</summary>
    async Task<MeetingNotesWriter.Outcome> WriteLocalNotes(Meeting meeting, bool lecture, CancellationToken ct)
    {
        var slot = s.LocalNotesSlot;
        if (slot.Downloader is not { } downloader || slot.Manifest is not { } manifest || downloader.Status().Kind != ModelStatusKind.Ready)
            throw new NotesFailure("Download the meeting notes model in Settings → Meetings first.");
        await localNotesTurn.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            try { ModelVerificationCache.Shared.Verify(downloader.Target, manifest); }
            catch (RetentionError) { throw new NotesFailure("The meeting notes model files are damaged. Remove the model in Settings → Meetings and download it again."); }
            bool gpu = await NotesGpu.Available().ConfigureAwait(false) && s.Settings.Get(Prefs.UseGpuWhenAvailable);
            using var engine = new LocalNotesEngine(LocalCleanupRunner.HelperPath, downloader.Target, gpu);
            try { await engine.StartAsync(ct).ConfigureAwait(false); }
            catch (ProviderException e) when (e.Error.Case != ProviderErrorKind.Cancelled) { throw new NotesFailure("The meeting notes model could not start. Check that it is downloaded, or choose another notes route."); }
            double minutes = meeting.Lines.Count == 0 ? 0 : meeting.Lines.Max(line => line.End) / 60;
            double estimate = NotesProgress.EstimateSeconds(minutes, engine.OnGpu);
            var clock = Stopwatch.StartNew();
            void Report(int done, int planned) => meetings.ReportNotesProgress(meeting.Id, new NotesProgress(done, planned, engine.OnGpu, clock.Elapsed.TotalSeconds, estimate));
            Report(0, 1);
            return await MeetingNotesWriter.WriteLocalAsync(meeting, engine.GenerateAsync, lecture, Report, ct).ConfigureAwait(false);
        }
        finally { localNotesTurn.Release(); }
    }

    /// <summary>Starts a meeting: <paramref name="source"/> is a detected call app, or everything except Murmur plus the microphone when null. Returns false when nothing started (the reason is in <c>Meetings.Message</c>).</summary>
    public bool StartMeeting(MeetingSource? source = null)
    {
        source ??= MeetingSource.Everything;
        if (meetings.Live is not null) { meetings.Message = "A meeting is already being recorded."; ShowMeetingMessage(); return false; }
        RefreshSpeakerModels();
        // The route is fixed when the meeting starts. A cloud route that is not configured refuses; it never falls back to this PC.
        Func<string, CancellationToken, Task<MeetingCloudResult>>? cloud = null;
        string? cloudName = null;
        if (MeetingRoute.Load(s.Settings) == MeetingTranscription.Cloud)
        {
            var plan = RoutePlan.Make(RouteSettings.Load(s.Settings) with { Transcription = TranscriptionRoute.Cloud }, false, s.Key, meeting: true);
            if (plan.Transcriber is not { } provider)
            {
                meetings.Message = (plan.Refusal ?? "The cloud transcriber is not set up.") + " Set it up under Advanced in Settings > Transcription, or turn off the Custom Provider in Settings > Meetings.";
                ShowMeetingMessage();
                return false;
            }
            cloudName = provider.Id.DisplayName();
            cloud = async (path, ct) => await CloudTranscription.RunAsync(provider, path, ct).ConfigureAwait(false) switch
            {
                CloudTranscriptionOutcome.Transcript t => new MeetingCloudResult.Text(t.Text),
                CloudTranscriptionOutcome.NoSpeech => new MeetingCloudResult.NoSpeech(),
                _ => new MeetingCloudResult.Failed(),
            };
        }
        else if (!s.Local.HelperPresent || !MeetingSpeechReady)
        {
            meetings.Message = $"Meetings transcribe on this PC. Download {MeetingSpeechSlot.Facts.DisplayName} in Settings > Meetings first.";
            ShowMeetingMessage();
            return false;
        }
        if (!meetings.Start(source, cloud, cloudName) && meetings.ConsentPending is { } pending)
        {
            meetings.ConsentPending = null;
            // The Mac's consent sheet: the meeting starts only after the box is ticked and Start is pressed. What was agreed to is what the sheet said.
            bool custom = SendsToCustom, keeps = meetings.KeepsAudio;
            sheets!.Consent(MeetingConsent.Body(MeetingRoute.Load(s.Settings), LoadNotesRoute(), keeps), yes =>
            {
                startSheetOpen = false;
                ui.TryEnqueue(OnMeetingChanged); // a notes consent may have waited for this answer
                if (!yes) return;
                MeetingConsent.Acknowledge(s.Settings, custom, keeps);
                StartMeeting(pending);
            });
            startSheetOpen = true; // only now: opening it closes, and so answers, a sheet that was open before
            return false;
        }
        TestEvents.Emit(meetings.Live is null ? "meeting-not-started" : "meeting-started", ("callAudioProblem", meetings.SystemAudioProblem is not null), ("cloud", cloud is not null), ("speakers", meetings.Live?.Speakers is not null));
        ShowMeetingMessage();
        return meetings.Live is not null;
    }

    public void StopMeeting() => meetings.Stop();

    void ShowMeetingMessage()
    {
        if (meetings.Message is { } message) { bubble.ShowError(message, 8); meetings.Message = null; }
    }

    void OnMeetingChanged()
    {
        if (meetings.NotesChoicePending is not null) AskNotesRoute();
        // A second sheet closes the first, which would decline the meeting being started: the notes wait for that answer.
        if (!startSheetOpen && meetings.NotesConsentPending is { } notes) { meetings.NotesConsentPending = null; AskNotesConsent(notes.Id, notes.Lecture); }
    }

    /// <summary>The Custom Provider was chosen for notes after the meeting's start: the same sheet, naming it, comes before the transcript is sent.</summary>
    void AskNotesConsent(string id, bool lecture)
    {
        if (LoadNotesRoute() != MeetingNotesRoute.CustomProvider || meetings.Meetings.FirstOrDefault(m => m.Id == id) is not { } meeting) return;
        var transcription = meeting.TranscribedBy is null ? MeetingTranscription.Local : MeetingTranscription.Cloud;
        sheets!.Consent(MeetingConsent.Body(transcription, MeetingNotesRoute.CustomProvider), yes =>
        {
            // Notes turned off while the sheet was open: writing now would replace the meeting's notes with empty ones.
            if (!yes || LoadNotesRoute() is null or MeetingNotesRoute.None) return;
            MeetingConsent.Acknowledge(s.Settings, custom: true);
            meetings.WriteNotes(id, lecture);
        });
    }

    /// <summary>The first-Stop question as the Mac's sheet; the chosen route is saved and handed to the recorder.</summary>
    void AskNotesRoute()
    {
        if (notesSheetOpen) return;
        notesSheetOpen = true;
        sheets!.NotesChoice(route =>
        {
            notesSheetOpen = false;
            s.Settings.Set("meetingNotesRoute", route.SettingValue());
            meetings.NotesRouteChosen(route);
        });
    }

    void MeetingTick()
    {
        meetings.Tick();
        ShowMeetingMessage();
        double now = meetingClock.Elapsed.TotalSeconds;
        if (now - lastDetection < 2 || Interlocked.Exchange(ref detectionBusy, 1) == 1) return;
        lastDetection = now;
        bool live = meetings.Live is not null, dictating = phase is Phase.Listening or Phase.Processing;
        _ = Task.Run(() =>
        {
            try { return ProcessTargets.InputApps(AudioSessions.Processes(), AudioSessions.Clients(), AudioSessions.OwnPid); }
            catch (Exception) { return []; }
        }).ContinueWith(task => ui.TryEnqueue(() =>
        {
            Interlocked.Exchange(ref detectionBusy, 0);
            var offer = callDetector.Update(task.Result, meetingClock.Elapsed.TotalSeconds,
                new(CallDetectionSettings.Enabled(s.Settings), CallDetectionSettings.Never(s.Settings), live || meetings.Live is not null, dictating));
            if (offer is null) return;
            TestEvents.Emit("call-offer");
            callOfferedAt = System.Diagnostics.Stopwatch.GetTimestamp();
            CallOffered?.Invoke(offer);
        }), TaskContinuationOptions.ExecuteSynchronously);
    }
}
