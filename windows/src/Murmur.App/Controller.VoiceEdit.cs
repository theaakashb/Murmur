using System.Diagnostics;
using Murmur.Core;
using Murmur.Platform;

namespace Murmur.App;

internal sealed partial class Controller
{
    sealed record ActiveEdit(VoiceEditSession Edit, IVoiceEditTarget Target, CancellationTokenSource Cancellation);
    sealed record EditProbe(VoiceEdit.SessionResult Result, ActiveEdit? Active);

    readonly EditShortcutCapture editLatch = new();
    /// <summary><see cref="EditTrigger.SameKey"/>: the dictation key, when text is selected. <see cref="EditTrigger.Off"/>: never. Otherwise a recorded separate chord.</summary>
    sealed record EditBinding(bool SameKey, EditChord? Separate);
    volatile EditBinding editBinding = new(true, null);
    Task<EditProbe>? editProbe;
    bool separateEditStart;
    double editPressedAt;

    /// <summary>The stored voice-edit shortcut setting, decoded (app/EditShortcut.swift VoiceEditTrigger). Unknown values fall back to the same-key default.</summary>
    VoiceEditTrigger.Decoded VoiceEditTriggerSetting =>
        VoiceEditTrigger.Decode(s.Settings.Get(Prefs.VoiceEditShortcut), spec => VoiceEditBinding.Parse(spec, dictationVk));

    public void ReloadVoiceEditShortcut()
    {
        var trigger = VoiceEditTriggerSetting;
        editBinding = new(trigger.UsesDictationKey, trigger.SeparateShortcut);
        // Off: a queued or showing voice-edit tip no longer applies (TipCards is null during the controller's own start-up).
        if (!trigger.IsOn) TipCards?.VoiceEditTurnedOff();
    }

    /// <summary>Voice edit is on (not Off). When off, the dictation key always dictates and the tip stays hidden (app/VoiceEdit.swift).</summary>
    public bool VoiceEditEnabled => VoiceEditTriggerSetting.IsOn;

    /// <summary>Voice edit is on and has an engine, so the voice-edit tip may be queued or shown (app/VoiceEdit.swift voiceEditTipAvailable).</summary>
    public bool VoiceEditTipAvailable
    {
        get { var routes = RouteSettings.Load(s.Settings); return VoiceEdit.VoiceEditTipAvailable(VoiceEditTriggerSetting, routes.Cleanup, routes); }
    }

    bool HandleVoiceEditKey(in KeyEvent e)
    {
        var action = editLatch.Handle(editBinding.Separate, new EditChord(e.VirtualKey, (int)e.Modifiers),
            VoiceEditBinding.Modifiers, e.IsDown, isRepeat: false,
            () => phase != Phase.Processing && !dictationDown);
        if (action is EditKeyAction.Press or EditKeyAction.Release)
        {
            double time = e.Timestamp / (double)Stopwatch.Frequency;
            ui.TryEnqueue(() =>
            {
                if (action == EditKeyAction.Release)
                {
                    Apply(VoiceEdit.ReleaseSeparate(machine, session?.SeparateEdit == true, time - editPressedAt), time);
                    return;
                }
                if (IsBusy && session?.SeparateEdit != true) return;
                editPressedAt = time;
                separateEditStart = true;
                try { Apply(VoiceEdit.PressSeparate(machine, true, IsBusy, session?.SeparateEdit == true), time); }
                finally { separateEditStart = false; }
            });
        }
        return action != EditKeyAction.Pass;
    }

    /// <summary>Same-key presses go through <see cref="VoiceEdit.VoiceEditForDictationKey"/>, the routing the checks test:
    /// Off and a separate shortcut never probe, and a refusal that dictates falls through to plain dictation.</summary>
    EditProbe? ProbeVoiceEdit(RouteSettings routes)
    {
        if (!separateEditStart && AIEngines.Derive(routes.Cleanup) is null) return null;
        if (separateEditStart) return ProbeEditSession(routes);
        EditProbe? probe = null;
        var result = VoiceEdit.VoiceEditForDictationKey(s.Settings.Get(Prefs.VoiceEditShortcut),
            spec => VoiceEditBinding.Parse(spec, dictationVk),
            () => (probe = ProbeEditSession(routes)).Result);
        return result is null ? null : probe;
    }

    EditProbe ProbeEditSession(RouteSettings routes)
    {
        if (editProbe is not { IsCompleted: false })
        {
            var cancellation = new CancellationTokenSource();
            editProbe = Task.Run(() =>
            {
                var target = new FocusProbe.VoiceEditSelection(s.Paste, cancellation.Token);
                var result = VoiceEdit.CreateSession(false, routes.Cleanup, routes, s.Key, target, Environment.ProcessId);
                return cancellation.IsCancellationRequested
                    ? new EditProbe(new VoiceEdit.SessionResult.Refused("Selection check expired."), null)
                    : new EditProbe(result, result is VoiceEdit.SessionResult.Ready ready ? new(ready.Session, target, cancellation) : null);
            });
            try
            {
                if (editProbe.Wait(TimeSpan.FromMilliseconds(150)))
                {
                    var probe = editProbe.Result;
                    editProbe = null;
                    return probe;
                }
            }
            catch (AggregateException)
            {
                editProbe = null;
                return new(new VoiceEdit.SessionResult.Refused("Voice edit could not check the selection.", Dictates: false), null);
            }
            cancellation.Cancel();
        }
        // A slow provider must not let a press overwrite a selection or keep queueing UI Automation reads.
        return new(new VoiceEdit.SessionResult.Refused("The selected text could not be read in time. Try again.", Dictates: false), null);
    }

    async Task RunVoiceEdit(Session ss, HistoryEntry entry, HistoryRouter<HistoryEntry> history)
    {
        var active = ss.VoiceEdit!;
        var edit = active.Edit;
        var (words, error) = VoiceEdit.CheckInstruction(entry.RawText);
        if (words.Length > 0) TipCards.VoiceEditUsed();
        if (error is not null) { Fail(ss, "voice-edit", "invalid-instruction", error); return; }
        bubble.ShowProcessing(edit.ProcessingLabel);

        string output;
        try { output = await edit.Run(edit.Selection, words, ss.Cts.Token); }
        catch (OperationCanceledException) when (ss.Cts.IsCancellationRequested) { return; }
        catch (Exception ex)
        {
            var message = (ex as ProviderException)?.Error switch
            {
                { Case: ProviderErrorKind.ContentBlocked } => $"{edit.EngineName} declined this text.",
                { Case: ProviderErrorKind.PayloadTooLarge } => $"The selection is too long for {edit.EngineName}.",
                { } failure => failure.UserMessage,
                _ => "The edit failed.",
            };
            Fail(ss, "voice-edit", "provider-failed", $"{message} The selection was not changed.");
            return;
        }
        if (Stale(ss)) return;

        switch (EditCheck.Verdict(edit.Selection, words, output))
        {
            case EditCheck.EditVerdict.Unchanged:
                phase = Phase.Ready;
                bubble.ShowNotice("No change. The selection already fits that.", 2);
                TestEvents.Emit("voice-edit", ("status", "unchanged"));
                break;
            case EditCheck.EditVerdict.Refused refusal:
                ShowEditCard(Phase.Error, $"{refusal.Reason} The selection was not changed.", output);
                TestEvents.Emit("voice-edit", ("status", "refused"));
                break;
            case EditCheck.EditVerdict.Apply apply:
                bubble.Hide();
                var pasted = await Task.Run(() =>
                {
                    EndLearning();
                    return VoiceEdit.ReplaceVoiceEditSelection(edit, active.Target, apply.Text);
                });
                if (Stale(ss)) return;
                if (!pasted)
                {
                    ShowEditCard(Phase.Error, "Could not replace the selection. Copy the edited text here.", apply.Text);
                    TestEvents.Emit("voice-edit", ("status", "saved-copy"));
                    return;
                }
                _ = WatchClipboardRestore();
                bool saved = true;
                try { history.Update(entry.With(apply.Text, InsertionStatus.Edited) with { EditOriginal = edit.Selection }); }
                catch (Exception) { saved = false; }
                ShowEditCard(Phase.Ready, saved
                    ? edit.CompletedLabel
                    : "Edited. History could not be updated. Copy the original here.", edit.Selection);
                TestEvents.Emit("voice-edit", ("status", "edited"), ("history-saved", saved));
                break;
        }
    }

    void ShowEditCard(Phase result, string title, string text)
    {
        lastText = text;
        phase = result;
        bubble.ShowCard(title, text);
    }
}
