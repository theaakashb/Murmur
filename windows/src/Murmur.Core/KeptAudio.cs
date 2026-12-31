// Port of app/KeptAudio.swift and KeptAudioWriter in app/MeetingCapture.swift: the audio of meetings started with "Keep meeting audio" on.
// One file per meeting in meeting-audio\, both streams mixed, so a transcript time is also the place in the file. <id>.wav while recording; after Stop it is
// compressed to <id>.mp3 (Windows has no AAC at 16 kHz and 32 kbit/s; MP3 has, at the same size as the Mac's). A quit in between leaves the WAV, which plays too
// and is compressed at the next launch. The file lives as long as its meeting, or as long as the damaged meeting file in unreadable\.
namespace Murmur.Core;

public static class KeptAudio
{
    public const string Explanation = "Off: audio is deleted once it is transcribed. On: each meeting you start from now on keeps its audio on this PC, about 14 MB an hour, for as long as the meeting itself: until you delete either one, or History’s retention period or size limit removes the meeting. Let participants know. Murmur’s own backups do not include audio.";

    static string Named(string root, string id, string suffix) =>
        Guid.TryParseExact(id, "D", out _) ? Path.Combine(root, id + suffix) : throw new RetentionError("Invalid meeting identifier");
    public static string Wav(string root, string id) => Named(root, id, ".wav");
    public static string Compressed(string root, string id) => Named(root, id, ".mp3");
    /// <summary>The compressed file while it is being written.</summary>
    public static string Partial(string root, string id) => Named(root, id, ".partial.mp3");

    /// <summary>The file to play: the compressed one once it is complete.</summary>
    public static string? FilePath(string root, string id) =>
        FileLinks.IsLink(root) ? null : new[] { Compressed(root, id), Wav(root, id) }.FirstOrDefault(path => File.Exists(path) && !FileLinks.IsLink(path));

    static string[] Files(string root)
    {
        if (FileLinks.IsLink(root) || !Directory.Exists(root)) return [];
        try { return Directory.GetFileSystemEntries(root); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return []; }
    }
    internal static string Meeting(string path) => Path.GetFileName(path).Split('.')[0];

    /// <summary>Bytes on disk by meeting id.</summary>
    public static Dictionary<string, long> Sizes(string root)
    {
        var sizes = new Dictionary<string, long>();
        foreach (var path in Files(root))
            try { sizes[Meeting(path)] = sizes.GetValueOrDefault(Meeting(path)) + new FileInfo(path).Length; }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        return sizes;
    }

    public static HashSet<string> Uncompressed(string root) => Files(root).Where(path => Path.GetExtension(path) == ".wav").Select(Meeting).ToHashSet();

    /// <summary>Puts the finished compressed file in the WAV's place.</summary>
    public static void ReplaceWav(string root, string id)
    {
        File.Move(Partial(root, id), Compressed(root, id), overwrite: true);
        File.Delete(Wav(root, id));
    }

    /// <summary>Deletes every file of the meeting; throws when one is left.</summary>
    public static void Delete(string root, string id)
    {
        foreach (var path in Files(root).Where(path => Meeting(path) == id)) FileLinks.DeleteTree(path);
    }

    /// <summary>Deletes everything that does not belong to a meeting in <paramref name="keep"/>, which must be every meeting on record.
    /// Returns how many files could not be deleted; the next purge tries them again.</summary>
    public static int Purge(string root, IReadOnlySet<string> keep)
    {
        int failed = 0;
        foreach (var path in Files(root).Where(path => !keep.Contains(Meeting(path))))
            try { FileLinks.DeleteTree(path); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { failed++; }
        return failed;
    }
}

/// <summary>Adds a live meeting's chunks to its kept WAV, on the capture threads of both streams.</summary>
public sealed class KeptAudioWriter(string path)
{
    readonly Lock gate = new();
    bool failed, stopped;

    /// <summary>True when a chunk is missing from the file.</summary>
    public bool Incomplete { get { lock (gate) return failed; } }

    /// <summary>Nothing is written once this returns, so the file can be deleted.</summary>
    public void Stop() { lock (gate) stopped = true; }

    public void Add(MeetingPump.Job job)
    {
        lock (gate)
        {
            if (stopped) return;
            try { SpeakerAudio.Write(File.ReadAllBytes(job.Path), job.Start, path, mixing: true); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or RetentionError or StoreError) { failed = true; }
        }
    }
}
