using Murmur.Core;

namespace Murmur.App;

/// <summary>Everything the processor may look at: the raw transcript and a snapshot taken when the dictation started. ManualDictionaryOnly: a non-English dictation, which only applies the manual dictionary variants. Context: screen text read when the dictation started (AppServices.CaptureScreenContextAsync), never stored or logged. ScreenContextOn: the "Use screen context" setting now (the coordinator's copy is from launch).</summary>
public sealed record DictationRequest(string RawTranscript, CleanupOptions Options, CleanupChoice Cleanup, ICleanupProvider? Cleaner, string? AppName, WritingMode? Mode, ICleanupProvider? Engine, bool ManualDictionaryOnly = false, ScreenContext? Context = null, bool ScreenContextOn = false);

/// <summary>An empty <see cref="FinalText"/> means only filler words were heard: nothing is inserted. <see cref="Fallback"/> is why the full cleanup was not used.</summary>
/// <see cref="ContextUsed"/>: screen context went to the cleanup model (History records that, never the text).
/// <see cref="Held"/>: processing is unavailable (an unreadable dictionary), so the raw transcript is kept in History and nothing is inserted, as on the Mac.
/// <see cref="Engine"/>: the writing-mode engine the dictation ran on, if any.
public sealed record DictationResult(string FinalText, CleanupPath Path, CleanupFailureReason? Fallback, string? RejectedOutput, bool Held = false, bool ContextUsed = false, ProviderID? Engine = null);

/// <summary>Dictionary, voice cues, mode, cleanup and guard for one dictation (spec/pipeline.md sections 6-9). It always returns text: a dictation is never held.</summary>
public interface IDictationProcessor
{
    Task<DictationResult> ProcessAsync(DictationRequest request, CancellationToken cancellationToken);
}
