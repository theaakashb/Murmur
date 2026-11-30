"""Shared by revision_parity.py and f16_check.py: the runtime prompt for rows of a MurmurModel val file."""
import json
import re

SYSTEM = "Clean up this dictation."


def chatml(prompt):  # LFM2.5 chat template without <|startoftext|> (llama.cpp adds BOS); the same string Murmur.Cleanup/Program.cs builds
    return f"<|im_start|>system\n{SYSTEM}<|im_end|>\n<|im_start|>user\n{prompt}<|im_end|>\n<|im_start|>assistant\n"


def prompt_of(row):  # same header as Murmur.Cleanup/Program.cs and MurmurModel common.render_user
    lines = []
    if row["mode"] == "professional":
        lines.append("[tone: formal]")
    if row["mode"] in ("email", "notes", "prompt"):
        lines.append(f"[mode: {row['mode']}]")
    vocab = [t.replace(";", ",").replace("\n", " ").strip() for t in row.get("terms", [])[:12]]
    if vocab:
        lines.append("[vocab: " + "; ".join(vocab) + "]")
    ctx = row.get("context") or {}
    flat = " | ".join(re.sub(r"\s+", " ", p).strip() for p in (ctx.get(k, "") for k in ("selected", "clipboard", "window")) if p and p.strip())
    screen = flat.replace("[", "(").replace("]", ")")[:400]
    if screen and row["mode"] not in ("email", "notes", "prompt"):
        lines.append(f"[screen: {screen}]")
    return "\n".join(lines + [row["model_input"]]), screen


def load_requests(val, n):
    rows = [json.loads(line) for line in open(val)]
    rows = [rows[i * len(rows) // n] for i in range(n)]
    reqs = []
    for r in rows:
        text, screen = prompt_of(r)
        assert text == r["messages"][1]["content"], r["id"]  # our header equals the pre-rendered training/runtime one
        reqs.append({"id": r["id"], "prompt": text, "text": r["model_input"], "tone": "formal" if r["mode"] == "professional" else "casual",
                     "mode": r["mode"] if r["mode"] in ("email", "notes", "prompt") else "", "screen": screen if not r["mode"] in ("email", "notes", "prompt") else "",
                     "terms": r.get("terms", [])})
    return reqs
