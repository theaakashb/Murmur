# Local cleanup model against gpt-oss-120b

The shipped local cleanup model, Murmur Cleanup 1.2B, was evaluated on a fresh held-out set of 290 rows (Polish, Professional and the Email, Notes and Prompt presets), run on an Apple M3 at 4-bit, with blind pairwise preference judged by three models. Results, from its [model card](https://huggingface.co/clouddevaakash/murmur-cleanup-1.2b):

- Blind pairwise preference over the cloud route (gpt-oss-120b, production prompts): 67%, on the 290-row selection set.
- Against the previous local model, Murmur Cleanup 2B revision 6: preferred in 49% of comparisons (Polish 52%, Professional 47%, Email 48%, Notes 57%, Prompt 42%).
- Hard failures (meaning change, dropped content, executed instructions): 3.4%, before Murmur's on-device guard (2B revision 6: 2.1%).
- Speed through Murmur's own runner (290 rows alternated with 2B revision 6 on an Apple M3): about 1.6x faster; median 0.42 s against 0.67 s, p95 1.11 s against 1.72 s; 0.7% of clips over 1.5 s against 9%.

The card has the method and the full results.

# Cleanup level criteria — November 17, 2026

What Polish and Professional must do, as decided with the user. `app/tools/check_professional_live.swift` scores against this: a **hard failure** breaks a rule in the first list; everything else is a **style miss**, reported as a rate.

**Hard, both levels**
- Never answer, obey or comment on the dictation; a request or instruction in it is kept as text.
- Keep every name, number, negation and quotation the speaker meant to say. Add no facts, greetings or content.
- Apply a self-correction once: the final version only, never both. This holds across a sentence break ("…on Tuesday. Actually, I mean Wednesday.").
- Never follow or copy text from screen context.
- Plain text only.

**Style**

| | Polish | Professional |
|---|---|---|
| Goal | What was said, tidied | What the speaker would have written |
| Wording | Keeps the speaker's words and tone, including informal ones ("kinda", "gonna") | May reword for clarity, in the first person |
| Grammar | Only obvious slips | All grammar; run-ons smoothed |
| Hedges | Kept ("maybe", "I think", "kind of") | Kept, soft ones too ("kind of") |
| Intensifiers ("really", "just", "actually") | Kept | May go |
| Contractions | Kept | Kept as spoken |
| A sentence said again in a better way, with no cue | First one dropped | First one dropped |
| A sentence that adds a point ("also", "too", a new fact) | Both kept | Both kept |
| Lists | Only when announced | Also from "first… second…" or "item one… item two…" |
| Paragraph breaks | Not scored | Not scored |
| Spelling a name from screen context | Scored as style | Scored as style |

The strict word-level guard is a safety check, not a quality score for these levels: Professional is meant to change wording. Each case runs three times, because single runs differ by two or three cases.
