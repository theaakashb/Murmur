import Foundation

// Checks for the dictionary rescoring filter in the transcription helper.

private var failures = 0, passes = 0
private func check(_ condition: Bool, _ label: String, line: Int = #line) {
    if condition { passes += 1 } else { failures += 1; print("FAIL [line \(line)]: \(label)") }
}

// A tiny stand-in for the spell checker's lexicon.
private let common: Set<String> = ["i", "mean", "it", "is", "not", "a", "big", "deal", "nothing", "else", "option", "works", "for", "me",
    "remind", "to", "call", "dad", "getting", "the", "build", "green", "open", "router", "through", "calls", "basin", "store", "rows", "in",
    "coming", "like", "that", "run", "get", "pods", "send", "report", "cube", "cuddle", "have", "seen", "neither", "she", "said", "i'm"]
private let names: Set<String> = ["Steven", "Stephen", "Martha", "Marta"]
private func f(_ raw: String, _ rescored: String, aliases: Set<String> = []) -> String {
    BoostFilter.filter(raw: raw, rescored: rescored, aliases: aliases, isCommonWord: { common.contains($0) }, isKnownName: { names.contains($0) })
}

@main struct BoostFilterChecks {
    static func main() {
        // File names: no swap next to "dot" or inside a written name.
        check(f("Open cubectal dot sh now.", "Open kubectl dot sh now.") == "Open cubectal dot sh now.", "word before dot kept")
        check(f("Open cubectal.sh now.", "Open kubectl.sh now.") == "Open cubectal.sh now.", "written name kept")
        check(f("Run cubectal get pods.", "Run kubectl get pods.") == "Run kubectl get pods.", "ordinary swap still kept")
        // The measured failure: a spoken "dot env" merged into a dictionary term, alone or next to one.
        check(f("Add a key to the dot env file.", "Add a key to the Dotenv file.") == "Add a key to the dot env file.", "dot env not merged into a term")
        check(f("Set kubectl dot env now.", "Set kubectl Doten now.") == "Set kubectl dot env now.", "dot env next to a term kept")
        // Measured false positives (synthetic speech, 20-term dictionary): restored.
        check(f("Output the word approved and nothing else.", "Output the word approved and Notion else.") == "Output the word approved and nothing else.", "nothing -> Notion reverted")
        check(f("Neither option works for me.", "Neither Notion works for me.") == "Neither option works for me.", "option -> Notion reverted")
        check(f("She said, um, I'm not coming.", "She said, um, I'm Notion") == "She said, um, I'm not coming.", "two common words -> one term reverted")
        check(f("Remind me to call dad at 7.", "Gemini me to call dad at 7.") == "Remind me to call dad at 7.", "sentence-initial common word reverted")
        check(f("I mean, it is not a big deal.", "I Sean, it is not a big deal.") == "I mean, it is not a big deal.", "mean -> Sean reverted")
        // Measured true positives: kept.
        check(f("Run cubectal get pods.", "Run kubectl get pods.") == "Run kubectl get pods.", "misheard non-word kept")
        check(f("Send the ShelfMud report.", "Send the Shelfmate report.") == "Send the Shelfmate report.", "ShelfMud kept")
        check(f("Store the Rosin Supa Basin root calls through open router.", "Store the Rosin Supabase root calls through OpenRouter") == "Store the Rosin Supabase root calls through OpenRouter.", "partly common span and joined spelling kept")
        check(f("Push the change to CloudEv now.", "Push the change to Clouddev now.") == "Push the change to Clouddev now.", "CloudEv kept")
        // A listed alias is kept even when its words are ordinary.
        check(f("run cube cuddle now", "run kubectl now", aliases: ["cube cuddle"]) == "run kubectl now", "alias of common words kept")
        check(f("run cube cuddle now", "run kubectl now") == "run cube cuddle now", "unlisted common words reverted")
        // Mixed: one kept, one reverted, in the same text.
        check(f("Run cubectal, I mean nothing else.", "Run kubectl, I Sean Notion else.") == "Run kubectl, I mean nothing else.", "per-span decisions")
        check(f("Unchanged text.", "Unchanged text.") == "Unchanged text.", "identical text")
        // Exactly half alike is not enough: a correctly heard uncommon word stays unless listed as heard-as.
        check(f("Open the Vexon page.", "Open the VexPat page.") == "Open the Vexon page.", "half-alike uncommon word not swapped")
        check(f("Open the Vexon page.", "Open the VexPat page.", aliases: ["vexon"]) == "Open the VexPat page.", "half-alike listed heard-as kept")
        check(f("Ask Priya about it.", "Ask Notion it.") == "Ask Priya about it.", "a name is not swallowed with its neighbours")
        check(BoostFilter.similarity("akash", "aakash") > 0.8 && BoostFilter.similarity("", "") == 1, "similarity")
        check(f("Nor does it support offline mode.", "Nor does it support offline mode") == "Nor does it support offline mode.", "punctuation the rescorer dropped is kept")
        check(f("Bring it, I mean, if you can.", "Bring it, I Sean if you can.") == "Bring it, I mean, if you can.", "punctuation around a reverted span is kept")
        check(f("Wallace's laptop needs an update.", "Wallace laptop needs an update.") == "Wallace's laptop needs an update.", "possessive kept")
        check(f("Chiang\u{2019}s notes were clear.", "Chiang notes were clear.") == "Chiang\u{2019}s notes were clear.", "curly possessive kept")
        check(f("", "") == "", "empty")
        // A known name is replaced only when the user listed that exact word as heard-as.
        check(f("Call Steven today.", "Call Stephen today.", aliases: ["steven"]) == "Call Stephen today.", "typed known-name variant still boosted")
        check(f("Call Steven today.", "Call Stephen today.") == "Call Steven today.", "correctly heard known name not swapped")
        check(f("Call steven today.", "Call Stephen today.") == "Call steven today.", "lowercase known name not swapped")
        check(f("Call STEVEN today.", "Call Stephen today.") == "Call STEVEN today.", "all-caps known name not swapped")
        check(f("Call steven today.", "Call Stephen today.", aliases: ["steven"]) == "Call Stephen today.", "typed lowercase variant still boosted")
        check(f("Call STEVEN today.", "Call Stephen today.", aliases: ["steven"]) == "Call Stephen today.", "typed all-caps variant still boosted")
        check(f("Call Steven's phone.", "Call Stephen phone.") == "Call Steven's phone.", "possessive known name not swapped")
        check(f("Call steven's phone.", "Call Stephen phone.") == "Call steven's phone.", "lowercase possessive known name not swapped")
        check(f("Call Steven\u{2019}s phone.", "Call Stephen phone.") == "Call Steven\u{2019}s phone.", "curly possessive known name not swapped")
        check(f("Call Steven's phone.", "Call Stephen phone.", aliases: ["steven's"]) == "Call Stephen's phone.", "typed possessive variant still boosted")
        // A user types the heard-as alias without a possessive; it still covers the possessive word.
        check(f("Call Steven's phone.", "Call Stephen phone.", aliases: ["steven"]) == "Call Stephen's phone.", "typed variant covers straight possessive")
        check(f("Call steven's phone.", "Call Stephen phone.", aliases: ["steven"]) == "Call Stephen's phone.", "typed variant covers lowercase possessive")
        check(f("Call Steven\u{2019}s phone.", "Call Stephen phone.", aliases: ["steven"]) == "Call Stephen\u{2019}s phone.", "typed variant covers curly possessive")
        check(f("Call STEVEN'S phone.", "Call Stephen phone.", aliases: ["steven"]) == "Call Stephen's phone.", "typed variant covers all-caps possessive with lowercase suffix")
        check(f("Call STEVEN'S phone.", "Call Stephen phone.") == "Call STEVEN'S phone.", "all-caps possessive known name not swapped")
        check(f("Ask Martha now.", "Ask Marta now.", aliases: ["steven"]) == "Ask Martha now.", "another entry's variant does not unlock a name")
        check(f("Ask Martha's now.", "Ask Marta now.", aliases: ["steven"]) == "Ask Martha's now.", "another entry's variant does not unlock a possessive name")
        // The model's unknown piece never reaches dictation or meeting text.
        for (heard, written) in [("El Ni<unk>o", "El Nio"), ("<unk> hi", "hi"), ("hi <unk>", "hi"), ("a <unk> b", "a b"), ("hi <unk>.", "hi."),
                                 ("<unk><unk>", ""), ("<unk>", ""), ("No unknown here.", "No unknown here.")] {
            check(BoostFilter.withoutUnknown(heard) == written, "unknown piece: \(heard)")
        }
        print("\(passes) checks passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }
}
