namespace Murmur.Core;

/// <summary>
/// When each route picker shows its Custom Provider fields, as the Mac does (SettingsPaneViews.swift).
/// Transcription: Local shows a help line only, Custom Provider (Cloud) shows the URL and model.
/// Cleanup: the fields show only on the Custom API route and never under Tidy (it never uses a route, so there is none to choose).
/// Meeting notes and meeting transcription pickers, and voice edit, have no provider fields.
/// </summary>
public static class ProviderFieldGating
{
    public static bool ShowTranscriptionFields(TranscriptionRoute route) => route == TranscriptionRoute.Cloud;

    public static bool ShowCleanupFields(CleanupChoice route, bool usesRoute) =>
        usesRoute && route == CleanupChoice.CustomAPI;

    /// <summary>The cleanup route row (and everything under it) is hidden under Tidy (<see cref="CleanupOptions.UsesRoute"/>); the stored route waits for the other styles.</summary>
    public static bool ShowCleanupRoute(bool usesRoute) => usesRoute;
}
