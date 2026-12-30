// Port of app/MeetingPlayer.swift: plays kept meeting audio, one meeting at a time. The audio device comes in as IMeetingPlayback.
namespace Murmur.Core;

/// <summary>One opened file, paused at its start.</summary>
public interface IMeetingPlayback : IDisposable
{
    double Seconds { get; }
    double Position { get; set; }
    bool Ended { get; }
    /// <summary>The file could not be opened or decoded, which Windows reports only after Play.</summary>
    bool Failed { get; }
    void Play();
    void Pause();
}

public sealed class MeetingPlayer(Func<string, IMeetingPlayback?> open)
{
    IMeetingPlayback? audio;

    /// <summary>The meeting that is loaded, playing or paused.</summary>
    public string? Meeting { get; private set; }
    public bool IsPlaying { get; private set; }
    /// <summary>Seconds from the meeting's start, like a transcript line's time.</summary>
    public double Time { get; private set; }
    /// <summary>Where the last play button started; null once the slider moved. Lines overlap, so the time alone does not say which button is playing.</summary>
    public double? Start { get; private set; }
    public double Seconds => audio?.Seconds ?? 0;
    public event Action? Changed;

    /// <summary>Whether the button of a line that starts and ends there shows Pause.</summary>
    public bool Plays(string id, double start, double end) => IsPlaying && Meeting == id && Start == start && Time < end;

    /// <summary>Plays from <paramref name="from"/>, or from where the meeting was paused. False when the file cannot be played.</summary>
    public bool Play(string id, string file, double? from = null)
    {
        if (Meeting != id) Stop();
        if ((audio ??= open(file)) is not { } playing) return false;
        if (from is { } start) { Start = start; playing.Position = start; Time = start; }
        playing.Play();
        Meeting = id; IsPlaying = true;
        Changed?.Invoke();
        return true;
    }

    /// <summary>Follows the audio while it plays. False when it turned out not to be playable; the player is then stopped.</summary>
    public bool Tick()
    {
        if (audio is not { } playing) return true;
        if (playing.Failed) { Stop(); return false; }
        if (!IsPlaying) return true;
        if (playing.Ended) { playing.Position = 0; Start = null; Pause(); }
        else { Time = playing.Position; Changed?.Invoke(); }
        return true;
    }

    public void Pause()
    {
        audio?.Pause();
        IsPlaying = false; Time = audio?.Position ?? 0;
        Changed?.Invoke();
    }

    public void Seek(double seconds)
    {
        if (audio is null) return;
        audio.Position = seconds; Start = null; Time = seconds;
        Changed?.Invoke();
    }

    public void Stop()
    {
        if (audio is null) return;
        audio.Dispose(); audio = null;
        Meeting = null; Start = null; IsPlaying = false; Time = 0;
        Changed?.Invoke();
    }
}
