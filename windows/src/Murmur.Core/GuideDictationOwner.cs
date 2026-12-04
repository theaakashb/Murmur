namespace Murmur.Core;

/// <summary>Who owns the running dictation when the Welcome guide closes. Only a session the guide itself began from Idle (page 2 Start Dictating) is the guide's to discard; a shortcut or Home start is never.</summary>
public sealed class GuideDictationOwner
{
    bool owned;

    /// <summary>The guide asked to start: owned only if nothing was running before and a session really began.</summary>
    public void Started(bool wasIdle, bool sessionBegan) => owned = wasIdle && sessionBegan;

    /// <summary>The session ended, was delivered or cancelled.</summary>
    public void Ended() => owned = false;

    /// <summary>The guide is closing while a session is <paramref name="active"/>: discard it only when the guide started it.</summary>
    public bool ShouldDiscard(bool active) => owned && active;
}
