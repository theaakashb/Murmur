using Murmur.Core;

namespace Murmur.App;

/// <summary>The History time and size limits (app/Controller+History.swift): both are applied at launch, once a minute and when the retention changes, the size limit also after each dictation and when the data is replaced.</summary>
internal sealed partial class Controller
{
    Microsoft.UI.Dispatching.DispatcherQueueTimer? expiryTimer;

    /// <summary>Shown in Settings under the retention choice; null when there is nothing to say.</summary>
    public string? HistoryCapWarning { get; private set; }
    public event Action? HistoryCapWarningChanged;

    /// <summary>Dictations are gone without the user deleting them: past the time limit, or dropped for a password field.</summary>
    public event Action? HistoryExpired;

    void InitHistoryExpiry()
    {
        PurgeExpired();
        expiryTimer = ui.CreateTimer();
        expiryTimer.Interval = TimeSpan.FromMinutes(1);
        expiryTimer.Tick += (_, _) => PurgeExpired();
        expiryTimer.Start();
    }

    /// <summary>Expires retry audio, dictations and meetings, then applies the size limit (purgeExpired on the Mac).</summary>
    public void PurgeExpired()
    {
        // Reading History while a dictation saves could collide with the save: the next minute does it.
        if (IsBusy) return;
        const string failure = "Data expiry failed. Open History to review saved data.";
        // On its own, so that audio that cannot be deleted does not keep transcripts, nor the other way round.
        bool audioFailed;
        try { audioFailed = RetryWindow.Purge(s.Locations.RetryAudio, DateTime.UtcNow) > 0; }
        catch (Exception) { audioFailed = true; }
        var retention = s.Settings.Get(Prefs.Retention);
        var cutoff = retention.Cutoff(DateTime.UtcNow);
        int gone;
        try
        {
            meetings.Purge(cutoff);
            gone = s.Store.Purge(retention);
        }
        catch (Exception) { ShowHistoryCapWarning(failure); return; }
        if (cutoff is { } at) gone += s.History.PurgeSessionOnly(at);
        EnforceHistoryCap();
        if (audioFailed) ShowHistoryCapWarning(failure);
        if (gone > 0) HistoryExpired?.Invoke();
    }

    public void EnforceHistoryCap()
    {
        string? warning;
        try { warning = meetings.EnforceHistoryCap(s.Store, s.Settings.Get(Prefs.Retention)); }
        catch (Exception) { warning = "Could not check the history size limit. Open History to review saved data."; }
        ShowHistoryCapWarning(warning);
    }

    void ShowHistoryCapWarning(string? warning)
    {
        if (warning == HistoryCapWarning) return;
        HistoryCapWarning = warning;
        HistoryCapWarningChanged?.Invoke();
    }
}
