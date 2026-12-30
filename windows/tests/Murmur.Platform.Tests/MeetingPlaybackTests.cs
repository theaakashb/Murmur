using Murmur.Core;
using Murmur.Platform;

namespace Murmur.Platform.Tests;

public sealed class MeetingPlaybackTests : IDisposable
{
    readonly string root = Path.Combine(Path.GetTempPath(), "murmur-playback-" + Guid.NewGuid().ToString("N"));
    readonly string id = Guid.NewGuid().ToString("D");

    /// <summary>40 seconds of silence with a tone from 20 to 21 s.</summary>
    void WriteWav()
    {
        var path = KeptAudio.Wav(root, id);
        SpeakerAudio.Write(WAVAudio.EncodePCM16(new float[16_000], 16_000), 39, path);
        SpeakerAudio.Write(WAVAudio.EncodePCM16(Enumerable.Range(0, 16_000).Select(i => (float)(0.5 * Math.Sin(i * 0.2))).ToArray(), 16_000), 20, path);
        SpeakerAudio.Finish(path);
    }

    /// <summary>The hosted runners have none.</summary>
    static bool HasOutputDevice
    {
        get
        {
            using var devices = Microsoft.Win32.Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render");
            return devices?.GetSubKeyNames().Any(name => { using var device = devices.OpenSubKey(name); return device?.GetValue("DeviceState") is 1; }) == true;
        }
    }

    static void Wait(Func<bool> until, string what)
    {
        for (var stop = DateTime.UtcNow.AddSeconds(20); !until(); Thread.Sleep(20)) if (DateTime.UtcNow > stop) Assert.Fail("timed out: " + what);
    }

    [Fact]
    public async Task CompressesToFourteenMegabytesAnHourWithEverySecondInPlace()
    {
        WriteWav();
        string wav = KeptAudio.Wav(root, id), partial = KeptAudio.Partial(root, id);
        await MeetingAudioFile.CompressAsync(wav, partial);
        Assert.InRange(new FileInfo(partial).Length, 150_000, 175_000); // 40 s at 32 kbit/s is 160 KB
        Assert.InRange(await MeetingAudioFile.SecondsAsync(partial), 39.9, 40.3);

        // Decoded again, the tone is where the transcript would say it is.
        var back = Path.Combine(root, "back.wav");
        using (var source = MeetingAudioFile.Open(partial))
        using (var output = MeetingAudioFile.Open(back, FileMode.Create, FileAccess.ReadWrite))
        {
            var profile = Windows.Media.MediaProperties.MediaEncodingProfile.CreateWav(Windows.Media.MediaProperties.AudioEncodingQuality.Low);
            profile.Audio = Windows.Media.MediaProperties.AudioEncodingProperties.CreatePcm(16_000, 1, 16);
            var prepared = await new Windows.Media.Transcoding.MediaTranscoder().PrepareStreamTranscodeAsync(source, output, profile);
            Assert.True(prepared.CanTranscode);
            await prepared.TranscodeAsync();
        }
        var samples = WAVAudio.Decode(File.ReadAllBytes(back))!.Samples;
        int first = Array.FindIndex(samples, sample => Math.Abs(sample) > 0.2f), last = Array.FindLastIndex(samples, sample => Math.Abs(sample) > 0.2f);
        Assert.InRange(first / 16_000.0, 19.8, 20.2);
        Assert.InRange(last / 16_000.0, 20.8, 21.2);
    }

    [Fact]
    public async Task ABrokenRecordingIsNotCompressed()
    {
        Directory.CreateDirectory(root);
        var wav = KeptAudio.Wav(root, id);
        File.WriteAllText(wav, "not audio");
        await Assert.ThrowsAnyAsync<Exception>(() => MeetingAudioFile.CompressAsync(wav, KeptAudio.Partial(root, id)));
    }

    [Fact]
    public void PlaysFromALineAndItsFileCanBeDeletedMeanwhile()
    {
        WriteWav();
        var path = KeptAudio.Wav(root, id);
        using var playback = MeetingPlayback.Open(path);
        Assert.NotNull(playback);
        playback.Position = 20;
        Assert.Equal(20, playback.Position);
        playback.Play();
        Wait(() => playback.Failed || playback.Position > 20.3, "the audio plays, or fails for lack of an output device");
        Assert.Equal(HasOutputDevice, !playback.Failed);
        if (HasOutputDevice)
        {
            Assert.InRange(playback.Position, 20.3, 23);
            Assert.InRange(playback.Seconds, 39.9, 40.1);
            playback.Pause();
            playback.Position = 39.5;
            playback.Play();
            Wait(() => playback.Ended, "the end is reported");
        }
        File.Delete(path);
        Assert.False(File.Exists(path));
    }

    [Fact]
    public void AMissingFileDoesNotOpenAndABrokenOneFails()
    {
        Assert.Null(MeetingPlayback.Open(KeptAudio.Wav(root, id)));
        Directory.CreateDirectory(root);
        File.WriteAllText(KeptAudio.Wav(root, id), "not audio");
        using var playback = MeetingPlayback.Open(KeptAudio.Wav(root, id));
        playback?.Play();
        if (playback is not null) Wait(() => playback.Failed, "a file that is not audio fails");
    }

    public void Dispose() { try { Directory.Delete(root, true); } catch (IOException) { } }
}
