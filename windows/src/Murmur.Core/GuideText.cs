// Every word of the first-run guide, in one table (the wording of private-handoff/onboarding-mock/index.html; Windows names where the mock says Mac).
namespace Murmur.Core;

public sealed record GuideUseText(string Name, string Pain, string Sub, string To, string[] Apps, string[] Sample);

public static class GuideText
{
    public static readonly string[] Steps = ["Your writing", "First words", "Your voice", "Everywhere"];
    public static readonly string[] Phases = ["Welcome", "First words", "Your voice", "Everywhere"];
    public const string AnyApp = "Another app";

    // One sample per use, in the order raw (as dictated), Tidy, Natural, Polish, Professional (CleanupStyle's order). Tidy's is the rules'
    // real output, checked in WelcomeGuideTests. Synthetic text.
    public static GuideUseText For(GuideUse use) => use switch
    {
        GuideUse.Messages => new("Messages", "Messages I answer all day", "Slack, Teams, WhatsApp", "Message to Sam", ["Slack", "Teams", "WhatsApp"],
        [
            "Um, hey Sam, so I’m running like ten minutes late, no wait, fifteen, uh, can you start without me?",
            "Hey Sam, so I’m running like ten minutes late, no wait, fifteen can you start without me?",
            "Hey Sam, so I’m running like fifteen minutes late, can you start without me?",
            "Hey Sam, I’m running fifteen minutes late. Can you start without me?",
            "Hi Sam, I’m running about fifteen minutes late. Please start without me.",
        ]),
        GuideUse.Email => new("Email", "Replies I keep putting off", "Outlook, Gmail, Mail", "Reply to Priya", ["Outlook", "Gmail", "Mail"],
        [
            "Uh, thanks Priya, so I read the proposal and, um, I think it’s good, I mean mostly good, can we talk Thursday?",
            "Thanks Priya, so I read the proposal and I think it’s good, I mean mostly good, can we talk Thursday?",
            "Thanks Priya, so I read the proposal and I think it’s mostly good, can we talk Thursday?",
            "Thanks, Priya. I read the proposal and I think it’s mostly good. Can we talk Thursday?",
            "Thank you, Priya. I have read the proposal and it looks mostly good. Could we discuss it on Thursday?",
        ]),
        GuideUse.Notes => new("Notes", "Ideas I lose before I write them down", "Notepad, Notion, Google Docs", "New note", ["Notepad", "Notion", "Google Docs"],
        [
            "Um, idea, what if the onboarding just asks two questions, no wait, one question first?",
            "Idea, what if the onboarding just asks two questions, no wait, one question first?",
            "Idea, what if the onboarding just asks one question first?",
            "Idea: what if the onboarding asks just one question first?",
            "Idea: the onboarding could begin with a single question.",
        ]),
        _ => new("AI prompts", "Long prompts for AI", "Claude, ChatGPT, Cursor", "Prompt", ["Claude", "ChatGPT", "Cursor"],
        [
            "Um, can you look at the login bug, the one where, uh, the session expires late, I mean early, and, like, find the cause.",
            "Can you look at the login bug, the one where the session expires late, I mean early, and find the cause.",
            "Can you look at the login bug, the one where the session expires early, and find the cause.",
            "Can you look at the login bug where the session expires early and find the cause?",
            "Please investigate the login bug in which the session expires early, and identify the cause.",
        ]),
    };

    public static string StyleName(CleanupStyle style) => style.ToString();
    public static string Tone(CleanupStyle style) => style switch
    {
        CleanupStyle.Tidy => "Rules only, on this PC",
        CleanupStyle.Natural => "You, minus the ums",
        CleanupStyle.Polish => "You, tidied up",
        _ => "Rewritten for work",
    };

    // Page 1
    public const string WritingTitle = "What would you rather say than type?", WritingShort = "Pick as many as you like.", WritingMore = "Murmur works in any app. Your picks only choose the examples.";
    // Page 2
    public const string SayTitle = "Say it out loud.", SayShort = "Talk the way you normally do.", SampleShort = "That’s a sample. You can dictate your own later.";
    public const string SayMore = "Windows may ask for the microphone. Audio stays on this PC.", SayMoreModel = "The speech model downloads once.", AudioStayed = "Your audio stayed on this PC.";
    public const string CoachTitle = "Got every word. Now try it a little faster.";
    public static string WinTitle(double ratio, bool ownSpeed) => $"That was {OnboardingPace.Times(ratio)} faster than {(ownSpeed ? "you type" : "the average person types")}.";
    public static string AwardTitle(int words) => $"You said {words} words. Murmur typed them.";
    public const string TooShortTitle = "Say a full sentence.", TooShortShort = "At least five words, then press Try Again.";
    public static string WinMore(int wpm, bool ownSpeed) => ownSpeed ? "Using the typing speed you entered. " : $"An estimate. The average person types {wpm} words a minute. ";
    public const string OwnSpeedBefore = "I type", OwnSpeedAfter = "words a minute.";
    public const string StartWith = "Start with", Waiting = "Waiting for your voice…", Listening = "Listening…", Language = "English · Change";
    public const string StartDictating = "Start Dictating", Stop = "Stop and Transcribe", TryAgain = "Try Again", UseSample = "Use a Sample Sentence";
    public const string ModelIdle = "The speech model has not started downloading.", CleanupIdle = "The cleanup model has not started downloading.", StartDownload = "Start Download";
    public const string PreviewFailed = "These could not be previewed with your cleanup provider. Check it in Settings, or continue.";
    public static string SizeLine(long bytes) => $"{ModelFacts.FormatBytes(bytes)} to download";
    public const string PauseDownloads = "Pause downloads", ResumeDownloads = "Resume downloads", ModelPaused = "The speech model download is paused.", CleanupPaused = "The cleanup model download is paused.", ResumeDownload = "Resume Download";
    public const string NoResult = "No words came through. Try again, or use a sample sentence.";
    public const string Said = "Said", Typed = "Typed", TypedAverage = "Typed, on average";
    public const string MicDenied = "Microphone blocked. Allow it in Windows settings.";
    public const string ModelFailed = "The speech model stopped downloading. Check your connection.";
    public const string ModelWait = "The speech model is still downloading.";
    public const string OpenSettings = "Open Settings", RetryDownload = "Retry Download", RetryPreview = "Retry Preview";
    public static string Meter(int percent, bool failed, bool idle = false, bool paused = false) => idle ? "Speech model, waiting" : paused ? $"Speech model paused at {percent}%" : failed ? $"Speech model stopped at {percent}%" : percent < 100 ? $"Speech model, {percent}%" : "Speech model ready";
    // Page 3
    public const string VoiceTitle = "What do you want to sound like?", VoiceMore = "Murmur rewords what you say before typing it. You can change this in Settings.";
    public static string VoiceShort(bool sample, int count) => $"Here’s {(sample ? "a sample sentence" : "your sentence")} {(count switch { 2 => "two", 3 => "three", _ => "four" })} ways.";
    /// <summary>Page three when the user's own previews came out the same: the sample sentence stands in so the styles' difference is visible.</summary>
    public const string AlreadyClean = "Your sentence was already clean, so a sample sentence shows how the styles differ.";
    public static string UseStyle(CleanupStyle? style) => style is { } s ? $"Use {s} →" : "Continue →";
    // Page 4
    public const string WhereTitle = "Where will you use it first?", WhereShort = "Pick an app and check your shortcut.", WhereMore = "Until the shortcut is set, Murmur can’t type into other apps.";
    public static string NowPut(string app) => $"Now put it in {app}.";
    public const string UseAnywhere = "Now use it anywhere.";
    public const string ShortcutRow = "Use the shortcut in every app", ShortcutWhy = "Murmur listens only for the shortcut and Escape. It pastes your words and never presses Enter.";
    public const string Ready = "Ready", ChangeKey = "Change Key", PressKey = "Press a key (Esc cancels)…";
    public static string NowSay(string app) => $"Now say it in {app}.";
    public static string HoldBefore(string app) => $"Click where you type in {app}, hold ";
    public const string HoldAfter = ", talk.", PickKey = "Pick a key", PressKey2 = "Press it to check", OpenApp = "Open ";
    public static string HoldAndTalk(string app, string key) => HoldBefore(app) + key + HoldAfter;
    public const string WindowStaysOpen = "This window stays open while you do it.";
    public static string WaitingFor(string app) => $"Waiting for you in {app}…";
    public const string GoToMyApp = "Switch to My App", YourApp = "your app", FirstDictation = "Your first dictation";
    public static string MinutesBack(int minutes) => $"That’s {minutes} minutes back, every day.";
    public const string DayShort = "For the average person’s day of writing.";
    public static string DayMore(int wpm) => $"If you dictate everything you’d type. Averages: {wpm} words a minute, {OnboardingPace.DailyWords.ToString("N0", System.Globalization.CultureInfo.InvariantCulture)} words a day, which is our estimate. Insights tracks your real total.";
    public const string ThatWasYou = "That was you.";
    public static string TypedInto(string app, string style) => $"Typed into {app}, in {style}.";
    public const string Minutes = "min", Seconds = "s";
    // Sources (behind details, next to the disclaimers)
    public const string SourcesLink = "Sources", SourcesTitle = "Sources", SourcesClose = "Close";
    public static string SourcesBody => $"Typing speed: {Insights.TypingWPM.ToString("0.##", System.Globalization.CultureInfo.InvariantCulture)} words a minute, the average of 168,000 people (Dhakal et al., CHI 2018).\n\n{OnboardingPace.DailyWords.ToString("N0", System.Globalization.CultureInfo.InvariantCulture)} words a day is Murmur’s estimate, not a measured figure.";

    public static string CleanupMeter(int percent, bool failed, bool idle = false, bool paused = false) => idle ? "Cleanup model, waiting" : paused ? $"Cleanup model paused at {percent}%" : failed ? $"Cleanup model stopped at {percent}%" : percent < 100 ? $"Cleanup model, {percent}%" : "Cleanup model ready";

    // Terms and model licences (the wording of private-handoff/terms-draft.md; the owner's final text replaces it)
    public const string TermsAcceptBefore = "By continuing, you accept the ", TermsAcceptMiddle = " and ", TermsAcceptAfter = ".", TermsLink = "Terms", LicencesLink = "model licences";
    public const string TermsAcceptPlain = "By continuing, you accept the Terms and model licences.";
    public const string TermsTitle = "Terms of Use", LicencesTitle = "Model licences", Accept = "Accept", NotNow = "Not Now";
    public const string TermsIntro = "Murmur is free, open-source software under the MIT licence.";
    /// <summary>Where the Terms text names the licence list; the view makes it a link.</summary>
    public const string LicencesToken = "list of model licences";
    public static readonly (string Heading, string Body)[] TermsBody =
    [
        ("As is.", "Murmur and the models are provided “as is”, without warranty of any kind. To the extent the law allows, the authors of Murmur are not liable for any loss or damage from using Murmur or the models, including models we fine-tuned and host. Nothing here limits rights you have by law that cannot be excluded."),
        ("Check your text.", "Transcripts and cleaned text can be wrong, incomplete or change your meaning. Check anything that matters before you send or rely on it. Do not rely on Murmur for medical, legal, safety or emergency use."),
        ("Other people.", "If you record meetings or calls, you are responsible for getting the consent the law requires from everyone recorded."),
        ("Models.", "Murmur downloads speech and cleanup models. Each is licensed by its maker, and by downloading or using it you accept its licence (" + LicencesToken + "). Murmur Cleanup 1.2B is under the LFM Open License: free to use, but commercial use by an organisation with US$10 million or more in annual revenue is not licensed."),
        ("Cloud providers.", "If you connect your own cloud provider, your text goes to that provider under its terms."),
        ("Changes.", "We may update these terms. The current version is at murmurdictation.com/terms."),
        ("Contact.", "questions@clouddev.cc"),
    ];
    public static readonly string[] LicenceList =
    [
        "Parakeet: NVIDIA Open Model Licence / CC BY 4.0",
        "Whisper large-v3-turbo: MIT",
        "pyannote segmentation: MIT",
        "WeSpeaker: Apache-2.0",
        "Silero: MIT",
        "Murmur Cleanup 1.2B: LFM Open License v1.0",
    ];
    public const string LfmNote = "Free to use. Companies with $10M+ revenue need a Liquid AI licence for commercial use.";
    public const string LicencesAttribution = "Each download confirmation in Settings shows the full licence and attribution of its model.";

    // Page three, cleanup model
    public const string CleanupWait = "The cleanup model is still downloading.";
    public const string CleanupFailed = "The cleanup model stopped downloading. Check your connection.";

    // Footer
    public const string Back = "← Back", FinishLater = "Finish Later", Continue = "Continue →", Finish = "Finish", ShowDetails = "Show details", HideDetails = "Hide details";
}
