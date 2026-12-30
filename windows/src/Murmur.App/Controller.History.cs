using Murmur.Core;

namespace Murmur.App;

/// <summary>The History size limit (app/Controller+History.swift): applied at launch, after each dictation, once a minute, and when the retention or the data changes.</summary>
internal sealed partial class Controller
{
    Microsoft.UI.Dispatching.DispatcherQueueTimer? historyCapTimer;

    /// <summary>Shown in Settings under the retention choice; null when there is nothing to say.</summary>
    public string? HistoryCapWarning { get; private set; }
    public event Action? HistoryCapWarningChanged;

    void InitHistoryCap()
    {
        EnforceHistoryCap();
        historyCapTimer = ui.CreateTimer();
        historyCapTimer.Interval = TimeSpan.FromMinutes(1);
        // A dictation applies the limit when it ends; reading History while it saves could collide with the save.
        historyCapTimer.Tick += (_, _) => { if (!IsBusy) EnforceHistoryCap(); };
        historyCapTimer.Start();
    }

    public void EnforceHistoryCap()
    {
        string? warning;
        try { warning = meetings.EnforceHistoryCap(s.Store, s.Settings.Get(Prefs.Retention)); }
        catch (Exception) { warning = "Could not check the history size limit. Open History to review saved data."; }
        if (warning == HistoryCapWarning) return;
        HistoryCapWarning = warning;
        HistoryCapWarningChanged?.Invoke();
    }
}
