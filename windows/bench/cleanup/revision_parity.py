#!/usr/bin/env python3
"""Output parity of a GGUF (through the Murmur.Cleanup helper, LLamaSharp) against the MLX build of the same revision.

Usage: revision_parity.py MLX_DIR VAL_JSONL N OUT_DIR LABEL MIN_MATCH HELPER_COMMAND...
HELPER_COMMAND is the helper plus the GGUF it loads (e.g. ssh murmur-win dotnet C:/x/Murmur.Cleanup.dll C:/x/m.gguf).
Takes N rows of VAL_JSONL spread evenly over the file (a MurmurModel val file: mode, model_input, terms, context,
messages), builds the runtime prompt from each (system "Clean up this dictation.", [tone]/[mode]/[vocab]/[screen]
header, chat template with thinking off, greedy, 512 new tokens), runs MLX (cached in OUT_DIR/mlx.jsonl) and the helper
(OUT_DIR/LABEL.jsonl), and writes the differing pairs to OUT_DIR/LABEL.diff.txt. OUT_DIR holds model outputs: keep it out of git.
Prints counts and latency only. Exit 1 if the helper does not load, any request errors, or exact matches < MIN_MATCH (fraction).
Run with the MLX environment (mlx-lm); reads only the inputs of VAL_JSONL.
"""
import json
import os
import statistics
import subprocess
import sys
import time

mlx_dir, val, n, out_dir, label, min_match, *helper = sys.argv[1:]
n, min_match = int(n), float(min_match)
from parity_common import SYSTEM, chatml, load_requests  # noqa: E402

reqs = load_requests(val, n)


os.makedirs(out_dir, exist_ok=True)

mlx_path = os.path.join(out_dir, "mlx.jsonl")
if not os.path.exists(mlx_path):
    import mlx_lm
    model, tok = mlx_lm.load(mlx_dir)
    with open(mlx_path, "w") as f:
        for q in reqs:
            chat = tok.apply_chat_template([{"role": "system", "content": SYSTEM}, {"role": "user", "content": q["prompt"]}], tokenize=False, add_generation_prompt=True, enable_thinking=False)
            assert chat == tok.bos_token + chatml(q["prompt"])  # mlx-lm adds no second BOS to a prompt that starts with it
            f.write(json.dumps({"id": q["id"], "text": mlx_lm.generate(model, tok, prompt=chat, max_tokens=512)}, ensure_ascii=False) + "\n")
mlx = {json.loads(l)["id"]: json.loads(l)["text"] for l in open(mlx_path)}

start = time.monotonic()
proc = subprocess.Popen(helper, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
if (proc.stdout.readline().strip() or "") != '{"ready":true}':
    sys.exit(f"{label}: helper did not load the GGUF")
load_s = time.monotonic() - start
got, ms = {}, []
with open(os.path.join(out_dir, label + ".jsonl"), "w") as out:
    for i, q in enumerate(reqs):
        t = time.monotonic()
        proc.stdin.write(json.dumps({"id": i, **{k: q[k] for k in ("text", "tone", "mode", "screen", "terms")}}) + "\n")
        proc.stdin.flush()
        reply = json.loads(proc.stdout.readline())
        ms.append((time.monotonic() - t) * 1000)
        got[q["id"]] = reply.get("text")
        out.write(json.dumps({"id": q["id"], **reply}, ensure_ascii=False) + "\n")
proc.stdin.close()
proc.wait()
errors = sum(v is None for v in got.values())
diffs = [i for i in got if got[i] != mlx[i]]
with open(os.path.join(out_dir, label + ".diff.txt"), "w") as f:
    for i in diffs:
        f.write(f"--- {i}\nMLX:  {mlx[i]!r}\nGGUF: {got[i]!r}\n")
warm = sorted(ms[1:])  # the first request pays one-time costs
p90 = warm[min(len(warm) - 1, int(0.9 * len(warm)))]
print(f"{label}: load {load_s:.1f} s; {len(reqs)} requests, errors {errors}, exact match with MLX {len(reqs) - len(diffs)}/{len(reqs)}; "
      f"latency warm median {statistics.median(warm):.0f} / p90 {p90:.0f} / max {warm[-1]:.0f} ms")
sys.exit(1 if errors or (len(reqs) - len(diffs)) / len(reqs) < min_match else 0)
