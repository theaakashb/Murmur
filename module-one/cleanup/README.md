# Local cleanup model

**Current:** Windows ships Murmur Cleanup 1.2B as a GGUF, pinned in `windows/shared/windows-models.json`. The text below is about two earlier models, Vedu Scribe 0.8B and Murmur Cleanup 2B, and is kept for its conversion notes.

Vedu Scribe 0.8B (`heyvedu/vedu-scribe-0.8b` at `7dced5841c58d7d6e0118c4c123f222b35057871`, Apache-2.0, a fine-tune of
`Qwen/Qwen3.5-0.8B`) is the "Local model" cleanup on both platforms.

- **Mac:** the pinned MLX checkpoint, run by `Runner/` (`LocalCleanupRunner`).
- **Windows:** a GGUF of the same weights, run by `windows/src/Murmur.Cleanup` (LLamaSharp, llama.cpp CPU backend).
  The helper speaks the same one-JSON-line protocol and builds the same prompt. Measured agreement with the Mac is in
  `CLEANUP_BENCHMARK.md`, "Local model on Windows (GGUF via llama.cpp) vs Mac (MLX)".

## Making the GGUF

No full-precision Vedu Scribe checkpoint is published, only the MLX mixed 4/8-bit one, so the GGUF is a modified work:
the MLX values dequantized, renamed and repacked. It is not the original file.

1. `convert_gguf.py MODEL_DIR LLAMA_CPP_DIR OUT_DIR` (mlx-lm 0.32.2, torch 2.15.0, transformers, llama.cpp
   `c7fc5094179bf8a9c73c18593db714f8da41a402`; the script checks both pins) dequantizes the checkpoint to bfloat16,
   undoes mlx-lm's Qwen3.5 load-time changes and runs llama.cpp's `convert_hf_to_gguf.py` for F16 and Q8_0. Its output
   is reproducible: all 320 Q8_0 tensors equal those of the third-party `sumitsah35/vedu-scribe-0.8b-gguf@4b72e79`.
2. `module-one/cleanup/patch_gguf_layers.py GGUF_PY_DIR IN OUT`, which `convert_gguf.py` runs as its last step, rewrites the header to 24 layers. The converter writes
   `qwen35.block_count = 25` and `nextn_predict_layers = 1` because the config lists one multi-token-prediction layer,
   but the checkpoint has no such tensors. The llama.cpp bundled with LLamaSharp 0.30.0 refuses that file
   (`missing tensor 'blk.24.attn_norm.weight'`, then a wrong-length `recurrent_layers` array). The patch sets
   `block_count = 24`, `nextn_predict_layers = 0`, drops the last `recurrent_layers` entry and copies every tensor byte
   for byte (the script re-reads the result and compares all tensors). Murmur never uses the multi-token-prediction layer.
   `convert_gguf.py` writes only the patched files: Q8_0 SHA-256 `6859e09e41502d2c1665b9462b2f9f37c7e485ebddd14185813f22a89554c708`.

## Published copy

The Q8_0 file is published at https://huggingface.co/clouddevaakash/vedu-scribe-0.8b-gguf, revision `edf275972c822fb7787226a89afa4282feb74ec4`.
- It is 811,843,296 bytes, SHA-256 `6859e09e41502d2c1665b9462b2f9f37c7e485ebddd14185813f22a89554c708`.
- The repository also holds a model card (base model, modification statement, conversion steps, prompt format) and the Apache-2.0 `LICENSE`.
- The Windows app pins it in `windows/shared/windows-models.json`. The Mac keeps running the MLX checkpoint from `artifact-pins.json`.

## Checking a build

- `windows/bench/cleanup/tokenizer_parity.py`: token IDs of the MLX tokenizer against the GGUF tokenizer.
- `windows/bench/cleanup/run_corpus.py` then `windows/bench/cleanup/CorpusReport`: the corpus through any helper that
  speaks the protocol, compared with the MLX runner's output, with the strict guard verdict for each.

## Murmur Cleanup 2B revisions (Windows GGUF)

`gguf_revision.py` turns one revision of `clouddevaakash/murmur-cleanup-2b` into Q8_0 and Q4_K_M GGUFs and checks them:

```
~/.venvs/murmur-convert/bin/python module-one/cleanup/gguf_revision.py \
  --run p17-op-e3-s3409 --revision 555400a525a205246930c43936b08a1dc5793da6 \
  --helper-dll C:/src/w-gguf-helper/out/Murmur.Cleanup.dll
```

- Needs mlx-lm 0.32.2, torch, transformers, peft, a llama.cpp checkout at `convert_gguf.LLAMA_CPP_COMMIT` (default `~/murmur-gguf-work/llama.cpp`; `llama-quantize` is built there) and `ssh murmur-win`.
- `--run` merges the adapter into the pinned base (`unsloth/Qwen3.5-2B`) in fp16, as MurmurModel's `export.py` did, so the GGUF never goes through the MLX 4-bit weights. `--repo REPO@REV` dequantizes a published MLX build instead (4-bit error included).
- The converter runs with `--no-mtp`; the 25-layer header patch (`patch_gguf_layers.py`) is applied only if the header and tensors disagree.
- Build the helper on the VM first: `git archive HEAD windows/Directory.Build.props windows/src/Murmur.Cleanup | ssh murmur-win "tar -x -C C:/src/w-gguf-helper -f -"`, then `dotnet build -c Release -o C:\src\w-gguf-helper\out` there. Delete the folder afterwards.
- Checks (nonzero exit on failure): token-ID parity (`tokenizer_parity.py`), load in LLamaSharp 0.30.0, and output parity against the MLX build on `--parity-n` val_t rows (`windows/bench/cleanup/revision_parity.py`; outputs and diffs stay in `<work>/parity`, outside git). Each GGUF is copied to the VM and removed afterwards (the VM disk is small).
- `--upload` (needs `HF_TOKEN`) publishes to `clouddevaakash/murmur-cleanup-2b-gguf` with a generated model card and the Apache-2.0 LICENSE. It never runs by default.

Published: https://huggingface.co/clouddevaakash/murmur-cleanup-2b-gguf, revision `03c2e34f79fe570126b0dc63a61154fc7c425e11` (model revision `73e7882`): `murmur-cleanup-2b-Q8_0.gguf` (2,012,012,320 bytes, SHA-256 `683aa4dfe3c227b6ff010bbdbda050b9b0baa720bbbb79b1b38d459f52b36b91`, the one the app downloads) and `murmur-cleanup-2b-Q4_K_M.gguf` (1,274,396,448 bytes, SHA-256 `1cf03c39c6da63c0b477b4123529dae63ba889b2b75067ff980f89754c5e2722`). The ssh pipe to the VM stalls beyond about 40 stdin lines, so `tokenizer_parity.py` sends 20 strings per call; leftover `Murmur.Cleanup` processes on the VM hold about 2 GB each and make later loads fail, so kill them after an interrupted run.
