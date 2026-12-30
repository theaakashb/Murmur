// Port of the process side of app/ModelHelper.swift (HelperLaunch, readHelperOutput, the one-shot helper). WarmRunner.cs has the warm process.
using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading.Channels;

namespace Murmur.Core;

/// <summary>The helper's files in a model folder, its output limits and the one-shot (<c>--single</c>) fallback. The helper never receives or prints a transcript on stderr, and the app discards its stderr.</summary>
public static class ModelHelper
{
    /// <summary>Largest helper answer read: 4 MB, as on the Mac.</summary>
    public const int OutputLimit = 4 * 1024 * 1024;
    /// <summary>The one-shot helper, and a warm request to a multilingual model, which is slower.</summary>
    public const int RequestTimeoutSeconds = 300;
    /// <summary>A warm request to Parakeet English, which answers a dictation in seconds: a helper silent for this long is stuck. It is stopped, and the caller falls back as after any failed request.</summary>
    public const int EnglishRequestTimeoutSeconds = 60;

    /// <summary>The four files a model folder must hold (sherpa-onnx NeMo transducer, int8).</summary>
    public static readonly string[] RequiredFiles = ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"];

    public static bool HasModelFiles(string folder) => folder.Length > 0 && RequiredFiles.All(f => File.Exists(Path.Combine(folder, f)));

    /// <summary>The first JSON object on <paramref name="line"/>, or null.</summary>
    public static JsonObject? Answer(string? line)
    {
        if (string.IsNullOrWhiteSpace(line)) return null;
        try { return JsonNode.Parse(line) as JsonObject; } catch (Exception e) when (e is System.Text.Json.JsonException or InvalidOperationException) { return null; }
    }

    public static string? StringField(JsonObject? answer, string name) =>
        answer?[name] is JsonValue value && value.TryGetValue<string>(out var text) ? text : null;

    /// <summary>Runs a display-only live helper until capture ends. The caller bounds the incoming audio queue.</summary>
    public static async Task StreamAsync(string helper, string folder, ChannelReader<float[]> samples, Action<string> onPartial, CancellationToken ct, bool preferGpu = false)
    {
        if (preferGpu && !ct.IsCancellationRequested)
        {
            if (await StreamAttempt(helper, folder, samples, onPartial, ct, gpu: true).ConfigureAwait(false) || ct.IsCancellationRequested) return;
            Trace.TraceInformation("Murmur Live Words: GPU initialization failed. Using CPU.");
        }
        if (!ct.IsCancellationRequested) await StreamAttempt(helper, folder, samples, onPartial, ct, gpu: false).ConfigureAwait(false);
    }

    static async Task<bool> StreamAttempt(string helper, string folder, ChannelReader<float[]> samples, Action<string> onPartial, CancellationToken ct, bool gpu)
    {
        var arguments = new List<string> { folder, "--stream", AudioFormat.SampleRate.ToString(System.Globalization.CultureInfo.InvariantCulture) };
        if (gpu) arguments.Add("--gpu");
        using var process = new Process { StartInfo = StartInfo(helper, arguments, redirectInput: true) };
        try { process.Start(); }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { return false; }
        process.ErrorDataReceived += static (_, _) => { };
        process.BeginErrorReadLine();
        using var stopping = CancellationTokenSource.CreateLinkedTokenSource(ct);
        using var kill = stopping.Token.Register(() => Kill(process));

        async Task Write()
        {
            try
            {
                var input = process.StandardInput.BaseStream;
                await foreach (var block in samples.ReadAllAsync(stopping.Token).ConfigureAwait(false))
                {
                    var bytes = new byte[block.Length * sizeof(float)];
                    Buffer.BlockCopy(block, 0, bytes, 0, bytes.Length);
                    await input.WriteAsync(bytes, stopping.Token).ConfigureAwait(false);
                }
                process.StandardInput.Close();
            }
            catch (Exception e) when (e is IOException or InvalidOperationException or OperationCanceledException) { Kill(process); }
        }

        var reader = process.StandardOutput.BaseStream;
        var pending = new List<byte>();
        Task writer = Task.CompletedTask;
        bool ready = false;
        try
        {
            using (var startup = CancellationTokenSource.CreateLinkedTokenSource(stopping.Token))
            {
                startup.CancelAfter(TimeSpan.FromSeconds(gpu ? 10 : 60));
                ready = Answer(await ReadLineAsync(reader, pending, startup.Token).ConfigureAwait(false))?["ready"]?.GetValueKind() == System.Text.Json.JsonValueKind.True;
            }
            if (!ready) return false;
            writer = Write();
            while (await ReadLineAsync(reader, pending, stopping.Token).ConfigureAwait(false) is { } line)
                if (StringField(Answer(line), "partial") is { } text && !stopping.IsCancellationRequested) onPartial(text);
        }
        catch (Exception e) when (e is IOException or OperationCanceledException) { }
        finally
        {
            stopping.Cancel();
            await writer.ConfigureAwait(false);
            await process.WaitForExitAsync().ConfigureAwait(false);
        }
        return ready;
    }

    public static ProcessStartInfo StartInfo(string helper, IEnumerable<string> arguments, bool redirectInput)
    {
        var info = new ProcessStartInfo(helper)
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = redirectInput, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = new UTF8Encoding(false), StandardErrorEncoding = new UTF8Encoding(false),
        };
        if (redirectInput) info.StandardInputEncoding = new UTF8Encoding(false);
        foreach (var a in arguments) info.ArgumentList.Add(a);
        return info;
    }

    /// <summary>Reads one line, at most <see cref="OutputLimit"/> bytes, from <paramref name="stream"/>; null at end of input or past the limit.
    /// <paramref name="pending"/> carries bytes read past the newline to the next call.</summary>
    public static async Task<string?> ReadLineAsync(Stream stream, List<byte> pending, CancellationToken ct)
    {
        var chunk = new byte[64 * 1024];
        while (true)
        {
            int newline = pending.IndexOf((byte)'\n');
            if (newline >= 0)
            {
                if (newline > OutputLimit) return null;
                var line = Encoding.UTF8.GetString(pending.GetRange(0, newline).ToArray());
                pending.RemoveRange(0, newline + 1);
                return line.TrimEnd('\r');
            }
            if (pending.Count > OutputLimit) return null;
            int n = await stream.ReadAsync(chunk, ct).ConfigureAwait(false);
            if (n == 0) return null;
            pending.AddRange(chunk.AsSpan(0, n).ToArray());
        }
    }

    /// <summary>The one-shot fallback: <c>helper MODELS AUDIO --single [--vocabulary FILE]</c>, one process, at most 300 s. Returns the last JSON line, or null on any failure.</summary>
    public static async Task<string?> RunOnceAsync(string helper, HelperLaunch launch, string audio, CancellationToken ct = default)
    {
        using var process = new Process { StartInfo = StartInfo(helper, [launch.Models, audio, "--single", .. launch.Arguments], redirectInput: false) };
        try { process.Start(); } catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { return null; }
        process.ErrorDataReceived += static (_, _) => { }; // stderr is drained and dropped: it can hold dictionary terms
        process.BeginErrorReadLine();
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(RequestTimeoutSeconds));
        string? last = null;
        try
        {
            var pending = new List<byte>();
            while (await ReadLineAsync(process.StandardOutput.BaseStream, pending, timeout.Token).ConfigureAwait(false) is { } line) if (line.Length > 0) last = line;
            if (pending.Count > OutputLimit) { Kill(process); return null; }
            await process.WaitForExitAsync(timeout.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) { Kill(process); return null; }
        return process.ExitCode == 0 ? last : null;
    }

    internal static void Kill(Process process)
    {
        try { if (!process.HasExited) process.Kill(entireProcessTree: true); } catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { }
    }
}

/// <summary>What the helper loads: the model folder plus, when the dictionary has enabled entries, <c>--vocabulary FILE</c> (and <c>--lexicon FILE</c> once a word list exists).
/// <see cref="Key"/> changes whenever any of those change, which restarts the warm helper. Built only by <see cref="Make"/>, so the warm helper and the one-shot fallback agree.</summary>
public sealed record HelperLaunch(string Models, IReadOnlyList<string> DictionaryArguments, string Key, bool PreferGpu = false, LocalSpeechModel Model = LocalSpeechModel.ParakeetEnglish)
{
    /// <summary>The runner flag that selects a multilingual model; null for the English path.</summary>
    public string? RunnerFlag => Model.RunnerFlag();

    /// <summary>Everything after the model folder and mode: the dictionary arguments (English only), then the runner flag, which the helper takes last.</summary>
    public IReadOnlyList<string> Arguments => RunnerFlag is { } flag ? [.. DictionaryArguments, flag] : DictionaryArguments;

    /// <summary>Null unless the model's folder holds its files. English: presence only (the app verifies the pinned folder before, LocalTranscriber.Verify; a custom folder is the user's own).
    /// The multilingual models need their <paramref name="manifest"/> (null while the model has no pins) and verify against it; they take no dictionary arguments.</summary>
    public static HelperLaunch? Make(string models, string? vocabularyFile = null, string? lexiconFile = null, bool preferGpu = false, LocalSpeechModel model = LocalSpeechModel.ParakeetEnglish, ModelManifest? manifest = null)
    {
        var key = new StringBuilder(Path.GetFullPath(models));
        var arguments = new List<string>();
        if (model != LocalSpeechModel.ParakeetEnglish)
        {
            if (manifest is null || models.Length == 0) return null;
            try { ModelVerificationCache.Shared.Verify(models, manifest); }
            catch (Exception e) when (e is RetentionError or IOException or UnauthorizedAccessException) { return null; }
            key.Append('|').Append(model.RunnerFlag());
            foreach (var part in ModelVerificationCache.Fingerprint(models, manifest)) key.Append('|').Append(part);
            return new HelperLaunch(models, arguments, key.ToString(), preferGpu && model.MayUseGpu(), model);
        }
        if (!ModelHelper.HasModelFiles(models)) return null;
        foreach (var f in ModelHelper.RequiredFiles) key.Append('|').Append(new FileInfo(Path.Combine(models, f)).Length);
        if (vocabularyFile is not null && File.Exists(vocabularyFile) && File.ReadAllBytes(vocabularyFile) is { Length: > 0 } terms)
        {
            arguments.AddRange(["--vocabulary", vocabularyFile]);
            key.Append('|').Append(Convert.ToHexString(SHA256.HashData(terms)));
            if (lexiconFile is not null && File.Exists(lexiconFile)) { arguments.AddRange(["--lexicon", lexiconFile]); key.Append('|').Append(Path.GetFullPath(lexiconFile)); }
        }
        return new HelperLaunch(models, arguments, key.ToString(), preferGpu);
    }

    public bool HasVocabulary => DictionaryArguments.Count > 0;
}
