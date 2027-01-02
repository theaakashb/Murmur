# Vocabulary routing

Dictionary entries support preferred spellings and explicit misheard variants. Preserve spoken names and lists; a dictionary match alone is never a reason to delete provider output.

## Transcription routes

| Route | Vocabulary input |
|---|---|
| Local Parakeet | Enabled preferred spellings and variants, supplied to the verified optional CTC model; `BoostFilter` limits replacements, and swaps a known name (lowercase, all-caps or possessive too) only when it is a listed variant. |
| Custom OpenAI-compatible, OpenAI host (`api.openai.com`) with model `gpt-transcribe` | Enabled preferred spellings, one `keywords[]` multipart field each, as OpenAI documents. The dictation language goes as one `languages[]` field (OpenAI documents the array for this model) instead of `language`. Variants are never sent. Up to 100 terms of up to 50 characters, one line, no `<` or `>` (OpenAI rejects the whole request on those). OpenAI states no count or length limit; the caps are Murmur's own. An empty dictionary sends no field. |
| Custom OpenAI-compatible, any other server or model | No dictionary-derived prompt or invented vocabulary field, including for Whisper models. Groq documents only a `prompt` field, so it is unchanged. xAI and ElevenLabs document vocabulary fields on their own endpoints (ElevenLabs `keyterms`), which the OpenAI-compatible route does not reach. |

Sending terms to OpenAI is a data flow the user opts into by choosing that provider, and the disclosure names it. Whisper prompts can be continued as prior speech, producing unspoken dictionary text. Removing such text afterward can also erase deliberately spoken names or lists. Keep prompt omission, the documented-field-only rule and literal-output preservation together. Silence checks and trailing-silence trimming are separate safeguards.

## Post-transcription correction

Raw provider text is saved before processing. Explicit dictionary variants apply first in every mode, including Tidy. With the English lexicon (the shipped SCOWL word list, the same file and rules Windows uses, so both give the same answer; names and brands are never in it), unfamiliar single words can use a unique enabled spelling with matching phonetic and semantic guards. A narrow exception permits one adjacent doubled-letter expansion for a recognized title-case name when its lowercase form is unrecognized. Already-correct preferred spellings take priority.

Learning from a fix does not make an ordinary word alone a variant, except for an all-capitals term ("rest" fixed to "REST"): "cloud" fixed to "Claude" is learned with the word beside it ("cloud code" becomes "Claude Code"), so "the cloud" stays. The entry's preferred spelling then holds that word too, also where preferred spellings go to a transcriber. A number or a word like "the" is never that word, and without a usable one the fix is not learned.

Recognized ordinary words, ambiguous matches, disabled entries and unlisted phrases remain protected. Optional model cleanup can use relevant preferred spellings; its guard rejects unrelated edits, and a provider failure falls back to local processing.

Without ASR prompts, unusual spellings can be recognized less accurately. The local name exception can replace an intended alternate name with a stored spelling. Explicit variants remain necessary for other short or ambiguous forms and unlisted phrases; synthetic checks do not establish real-speech accuracy.

## Checks

Use [CONTRIBUTING.md](../CONTRIBUTING.md) for compilation commands. Keep request-prompt omission and spoken-name/list cases in `check_providers.swift` and `check_routes.swift`, correction and fallback cases in `check_processing.swift` and `check_dictionary.swift`, and ordinary-text/adversarial cases in `check_cleanup.swift`. Run `app/build.sh` after integrating changes.
