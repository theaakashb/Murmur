#!/usr/bin/env python3
"""F16 GGUF (llama.cpp, greedy) against the merged fp16 Hugging Face model (transformers, greedy) on the parity prompts.

Usage: f16_check.py HF_DIR F16_GGUF LLAMA_COMPLETION VAL_JSONL N OUT_DIR MIN_MATCH
Same N rows and runtime prompt as revision_parity.py. Compares outputs after strip(). Writes outputs and the differing pairs to
OUT_DIR (keep it out of git); prints counts. Exit 1 if exact matches / N < MIN_MATCH. Run with the mlx-lm environment.
"""
import json
import os
import subprocess
import sys

from parity_common import chatml, load_requests

hf_dir, gguf, completion, val, n, out_dir, min_match = sys.argv[1:]
n, min_match = int(n), float(min_match)
reqs = load_requests(val, n)
os.makedirs(out_dir, exist_ok=True)

hf_path = os.path.join(out_dir, "hf-fp16.jsonl")
if not os.path.exists(hf_path):
    import torch
    from transformers import AutoModelForCausalLM, AutoTokenizer
    device = "mps" if torch.backends.mps.is_available() else "cpu"  # CPU fp16 runs at about 1 token/s
    tok = AutoTokenizer.from_pretrained(hf_dir)
    model = AutoModelForCausalLM.from_pretrained(hf_dir, dtype=torch.float16, device_map={"": device})
    stops = [tok.convert_tokens_to_ids(t) for t in ("<|im_end|>", "<|endoftext|>")]
    with open(hf_path + ".part", "w") as f:
        for q in reqs:
            ids = tok(chatml(q["prompt"]), return_tensors="pt").to(device)  # adds BOS, as llama.cpp does
            out = model.generate(**ids, do_sample=False, max_new_tokens=512, eos_token_id=stops)
            f.write(json.dumps({"id": q["id"], "text": tok.decode(out[0, ids["input_ids"].shape[1]:], skip_special_tokens=True)}, ensure_ascii=False) + "\n")
    os.replace(hf_path + ".part", hf_path)  # a killed run leaves no cache that looks complete
hf = {json.loads(l)["id"]: json.loads(l)["text"] for l in open(hf_path)}

diffs = []
with open(os.path.join(out_dir, "f16.jsonl"), "w") as f:
    for q in reqs:
        r = subprocess.run([completion, "-m", gguf, "-p", chatml(q["prompt"]), "-n", "512", "--temp", "0", "-no-cnv", "--no-display-prompt", "--no-warmup", "-t", "8", "-ngl", "0"],
                           capture_output=True, text=True, check=True)
        got = r.stdout.strip().removesuffix("[end of text]").strip()
        f.write(json.dumps({"id": q["id"], "text": got}, ensure_ascii=False) + "\n")
        if got != hf[q["id"]].strip():
            diffs.append((q["id"], hf[q["id"]].strip(), got))
with open(os.path.join(out_dir, "f16.diff.txt"), "w") as f:
    for i, a, b in diffs:
        f.write(f"--- {i}\nHF fp16: {a!r}\nF16 GGUF: {b!r}\n")
print(f"F16 GGUF vs merged fp16 HF: exact match {len(reqs) - len(diffs)}/{len(reqs)}")
sys.exit(1 if (len(reqs) - len(diffs)) / len(reqs) < min_match else 0)
