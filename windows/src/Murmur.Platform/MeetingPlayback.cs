using Murmur.Core;
using Windows.Media.Core;
using Windows.Media.MediaProperties;
using Windows.Media.Playback;
using Windows.Media.Transcoding;
using Windows.Storage.Streams;

namespace Murmur.Platform;

/// <summary>Kept meeting audio as files: opened so that the recorder can still delete or replace them.</summary>
public static class MeetingAudioFile
{
    internal static IRandomAccessStream Open(string path, FileMode mode = FileMode.Open, FileAccess access = FileAccess.Read) =>
        new FileStream(path, mode, access, FileShare.ReadWrite | FileShare.Delete).AsRandomAccessStream();

    /// <summary>The length in seconds of a file Windows can play.</summary>
    public static async Task<double> SecondsAsync(string path)
    {
        using var stream = Open(path);
        using var source = MediaSource.CreateFromStream(stream, ContentType(path));
        await source.OpenAsync();
        return source.Duration?.TotalSeconds ?? 0;
    }

    internal static string ContentType(string path) => Path.GetExtension(path) == ".wav" ? "audio/wav" : "audio/mpeg";

    /// <summary>Writes a finished 16 kHz mono WAV as MP3 at 32 kbit/s, and throws unless the new file reads back at full length.</summary>
    public static async Task CompressAsync(string wav, string target)
    {
        var profile = MediaEncodingProfile.CreateMp3(AudioEncodingQuality.Low);
        profile.Audio = AudioEncodingProperties.CreateMp3((uint)AudioFormat.SampleRate, 1, 32_000);
        using (var source = Open(wav))
        using (var output = Open(target, FileMode.Create, FileAccess.ReadWrite))
        {
            var prepared = await new MediaTranscoder().PrepareStreamTranscodeAsync(source, output, profile);
            if (!prepared.CanTranscode) throw new IOException($"Kept audio cannot be compressed: {prepared.FailureReason}");
            await prepared.TranscodeAsync();
        }
        double seconds = (double)(new FileInfo(wav).Length - SpeakerAudio.Header) / 2 / AudioFormat.SampleRate;
        if (Math.Abs(await SecondsAsync(target) - seconds) >= 1) throw new IOException("Compressed audio is incomplete");
    }
}

/// <summary>One kept meeting file in the system's media player. Its events come on other threads; the recorder reads the result on its tick.</summary>
public sealed class MeetingPlayback : IMeetingPlayback
{
    readonly Lock gate = new();
    readonly MediaPlayer player = new() { AutoPlay = false };
    readonly IRandomAccessStream stream;
    readonly MediaSource source;
    bool opened, ended, failed;
    /// <summary>Where a seek goes; reported as the position until the player is there.</summary>
    double? target;

    /// <summary>Null when the file or the system's media player cannot be opened.</summary>
    public static MeetingPlayback? Open(string path)
    {
        try { return new(path); }
        catch (Exception) { return null; } // Windows N has no media player until its media pack is installed
    }

    MeetingPlayback(string path)
    {
        stream = MeetingAudioFile.Open(path);
        source = MediaSource.CreateFromStream(stream, MeetingAudioFile.ContentType(path));
        player.CommandManager.IsEnabled = false; // no entry in the system's media controls, which show on the lock screen
        player.MediaOpened += (_, _) =>
        {
            double? start;
            lock (gate) { opened = true; start = target; }
            if (start is { } at) player.PlaybackSession.Position = TimeSpan.FromSeconds(at);
        };
        player.MediaEnded += (_, _) => { lock (gate) ended = true; };
        player.MediaFailed += (_, _) => { lock (gate) failed = true; };
        player.PlaybackSession.SeekCompleted += (_, _) => { lock (gate) target = null; };
        player.Source = source;
    }

    public bool Ended { get { lock (gate) return ended; } }
    public bool Failed { get { lock (gate) return failed; } }
    public double Seconds => source.Duration?.TotalSeconds ?? 0;

    public double Position
    {
        get
        {
            double now = player.PlaybackSession.Position.TotalSeconds;
            lock (gate)
            {
                if (target is not { } at) return now;
                if (!opened || now < at || now > at + 2) return at;
                target = null; // there, also when the player reports no completed seek
                return now;
            }
        }
        set
        {
            bool ready;
            lock (gate) { target = value; ended = false; ready = opened; }
            if (ready) player.PlaybackSession.Position = TimeSpan.FromSeconds(value);
        }
    }

    public void Play() => player.Play();
    public void Pause() => player.Pause();

    public void Dispose() { player.Dispose(); source.Dispose(); stream.Dispose(); }
}
