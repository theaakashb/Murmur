# Transcription safeguards

Read [VOCABULARY.md](VOCABULARY.md) before changing transcription providers, dictionary routing or transcript filtering.

- Cloud transcription never carries a free-form dictionary prompt. Only a provider with a documented vocabulary field receives enabled preferred spellings (never variants, transcripts or other text; a learned spelling can include the one word beside the fix), in that field and within its limits; today that is OpenAI `gpt-transcribe` `keywords[]`. Do not delete returned words because they match dictionary entries.
- Preserve local Parakeet support and post-transcription spelling correction.
- Keep explicit variants first, lexicon-gated unique single-word respelling (the shipped word list in `windows/shared/lexicon/`, not the system spell checker), and the guarded single-doubled-letter name exception. Preserve preferred-only, ordinary-text and known-name regression checks.
- Run the provider, route, processing, dictionary and cleanup checks in [CONTRIBUTING.md](../CONTRIBUTING.md), then build the app when changing these paths.
