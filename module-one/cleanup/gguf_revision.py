#!/usr/bin/env python3
"""Turns one revision of clouddevaakash/murmur-cleanup-2b into Windows GGUFs (Q8_0 and Q4_K_M) and checks them.

    gguf_revision.py --run p17-op-e3-s3409 --revision 555400a... [--models-dir DIR]   # merge adapter + base in fp16
    gguf_revision.py --repo clouddevaakash/murmur-cleanup-2b@555400a...               # only the published MLX build exists

Run with the mlx-lm environment (mlx-lm 0.32.2, torch, transformers, peft) from a directory that is not a model's.
Needs a llama.cpp checkout at the pinned commit (convert_gguf.LLAMA_CPP_COMMIT; llama-quantize is built there if missing)
and ssh access to the Windows VM for the LLamaSharp checks. Everything lands in --work (default ~/murmur-gguf-work/<tag>).

  --run    MODELS_DIR/<run>/adapter (LoRA) + the pinned base (unsloth/Qwen3.5-2B) are merged in fp16 exactly as the MLX
           build was (MurmurModel logs/colab/<run>/export.py), then converted. No 4-bit round trip. MODELS_DIR/<run>/uniform4-g32
           is the MLX reference for the parity check; with --revision its model.safetensors is checked against the published hash.
  --repo   Only the MLX 4-bit weights are published: they are dequantized (the values the Mac computes with) and converted.
           Q8_0 and Q4_K_M are then built on 4-bit-rounded weights; the parity check against MLX is the equivalence proof.
Steps: merge | dequantize -> HF dir -> llama.cpp convert (--no-mtp) F16 and Q8_0 -> llama-quantize Q4_K_M from F16 ->
header patch only if the layer count in the header disagrees with the tensors -> checks (each exits nonzero on failure):
  a. token-ID parity, HF tokenizer vs the GGUF tokenizer in LLamaSharp (tokenizer_parity.py, on the VM);
  b. the GGUF loads in LLamaSharp 0.30.0 (Murmur.Cleanup on the VM; the file is copied there and removed afterwards);
  d. the F16 GGUF vs the merged fp16 model, greedy, on the same rows (f16_check.py; --run only is meaningful, --repo has no fp16 merge);
  c. output parity vs MLX on --parity-n rows of val_t (revision_parity.py); Q8_0 must reach --min-match, Q4_K_M is reported.
--upload (opt in, never implied): HF_TOKEN from the environment uploads the GGUFs, a generated model card and the Apache-2.0
LICENSE to clouddevaakash/murmur-cleanup-2b-gguf. Prints file name, size, SHA-256 for every file.
"""
import argparse, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from convert_gguf import LLAMA_CPP_COMMIT, MLX_LM_VERSION, sha256, unsanitize  # noqa: E402

BASE, BASE_REV = "unsloth/Qwen3.5-2B", "fffbc0d8711cf87df6d1f97938c5e50ef94aadc7"
MODEL_REPO, GGUF_REPO = "clouddevaakash/murmur-cleanup-2b", "clouddevaakash/murmur-cleanup-2b-gguf"
BENCH = os.path.join(HERE, "..", "..", "windows", "bench", "cleanup")
CORPUS = os.path.join(HERE, "..", "..", "app", "cleanup-corpus.json")


def run(cmd, **kw):
    print("+", " ".join(str(c) for c in cmd), flush=True)
    return subprocess.run([str(c) for c in cmd], check=True, **kw)


def merge(models, name, hf):
    import torch
    from huggingface_hub import snapshot_download
    from peft import PeftModel
    from transformers import AutoModelForCausalLM, AutoTokenizer
    adapter = os.path.join(models, name, "adapter")
    import json
    assert BASE_REV in json.load(open(os.path.join(adapter, "adapter_config.json")))["base_model_name_or_path"], "adapter was not trained on the pinned base"
    base = snapshot_download(BASE, revision=BASE_REV, allow_patterns=["*.safetensors", "*.json", "*.jinja", "merges.txt"])
    source = AutoModelForCausalLM.from_pretrained(base, dtype=torch.float16, device_map={"": "cpu"})
    merged = PeftModel.from_pretrained(source, adapter).merge_and_unload(safe_merge=True)
    merged.save_pretrained(hf, safe_serialization=True)
    AutoTokenizer.from_pretrained(adapter).save_pretrained(hf)  # the tokenizer the MLX build shipped with


def dequantize(repo_rev, work, hf):
    from huggingface_hub import snapshot_download
    repo, rev = repo_rev.split("@")
    src = snapshot_download(repo, revision=rev)
    bf16 = os.path.join(work, "bf16")
    shutil.rmtree(bf16, ignore_errors=True)
    run([sys.executable, "-m", "mlx_lm", "convert", "--hf-path", src, "--mlx-path", bf16, "--dequantize"])
    unsanitize(bf16, hf)
    shutil.rmtree(bf16)
    return src


def layers_ok(path):  # the header's block_count must equal the number of blk.N the file has tensors for
    sys.path.insert(0, os.path.join(args.llama_cpp, "gguf-py"))
    import gguf
    r = gguf.GGUFReader(path)
    blocks = {int(t.name.split(".")[1]) for t in r.tensors if t.name.startswith("blk.")}
    return int(r.fields["qwen35.block_count"].contents()) == len(blocks), r


def vm(*cmd, **kw):
    return subprocess.run(["ssh", "-o", "BatchMode=yes", args.vm, *cmd], capture_output=True, text=True, **kw)


def card(files, source):
    rows = "\n".join(f"| `{n}` | {s:,} | `{h}` |" for n, s, h in files)
    return f"""---
license: apache-2.0
base_model:
- {MODEL_REPO}
- {BASE}
- Qwen/Qwen3.5-2B
tags: [gguf, llama.cpp, qwen3_5]
---
# Murmur Cleanup 2B (GGUF)

GGUF builds of [{MODEL_REPO}](https://huggingface.co/{MODEL_REPO}) for the Murmur Windows app (llama.cpp / LLamaSharp). Apache-2.0.

**Base model:** `{BASE}` at `{BASE_REV}`, a repackaging of `Qwen/Qwen3.5-2B` (Apache-2.0). **Source revision:** {source}.

**Modification notice.** These files are a modified work: the base model fine-tuned with a rank-64 LoRA (QLoRA), merged, and converted
to GGUF with llama.cpp `{LLAMA_CPP_COMMIT}` (`convert_hf_to_gguf.py --no-mtp`, then `llama-quantize` for Q4_K_M). They are not the original Qwen files.

| File | Bytes | SHA-256 |
|---|---:|---|
{rows}

**Conversion.** {args.recipe}

**Prompt.** System `Clean up this dictation.`; user: optional header lines `[tone: formal]`, `[mode: email|notes|prompt]`,
`[vocab: a; b]`, `[screen: ...]`, then the transcript; Qwen3.5 chat template with thinking disabled (empty think block); greedy decoding, up to 512 new tokens.
"""


def main():
    import hashlib
    out = os.path.join(args.work, "out")
    os.makedirs(out, exist_ok=True)
    head = subprocess.run(["git", "-C", args.llama_cpp, "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
    if head != LLAMA_CPP_COMMIT:
        sys.exit(f"llama.cpp {LLAMA_CPP_COMMIT} required, found {head}")
    import mlx_lm
    if mlx_lm.__version__ != MLX_LM_VERSION:
        sys.exit(f"mlx-lm {MLX_LM_VERSION} required, found {mlx_lm.__version__}")
    quant = os.path.join(args.llama_cpp, "build", "bin", "llama-quantize")
    completion = os.path.join(args.llama_cpp, "build", "bin", "llama-completion")
    if not (os.path.exists(quant) and os.path.exists(completion)):
        run(["cmake", "-S", args.llama_cpp, "-B", os.path.join(args.llama_cpp, "build"), "-DGGML_METAL=OFF", "-DLLAMA_CURL=OFF", "-DCMAKE_BUILD_TYPE=Release"])
        run(["cmake", "--build", os.path.join(args.llama_cpp, "build"), "--target", "llama-quantize", "llama-completion", "-j8"])

    hf = os.path.join(args.work, "hf")
    if not os.path.exists(os.path.join(hf, "config.json")):
        shutil.rmtree(hf, ignore_errors=True)
        if args.run:
            merge(args.models_dir, args.run, hf)
        else:
            dequantize(args.repo, args.work, hf)
    if args.run:
        mlx_dir = os.path.join(args.models_dir, args.run, "uniform4-g32")
        source = f"{MODEL_REPO}@{args.revision} (training run {args.run})" if args.revision else f"training run {args.run}"
        args.recipe = (f"The LoRA adapter was merged into `{BASE}` in fp16 (peft `merge_and_unload`, the same merge the MLX build used), saved as a "
                       "Hugging Face checkpoint and converted; Q8_0 by the converter, Q4_K_M by `llama-quantize` from the F16 file.")
        if args.revision:  # the local MLX build is the reference for parity; prove it is the published one
            from huggingface_hub import HfApi
            lfs = {s.rfilename: s.lfs.sha256 for s in HfApi().model_info(MODEL_REPO, revision=args.revision, files_metadata=True).siblings if s.lfs}
            if sha256(os.path.join(mlx_dir, "model.safetensors")) != lfs["model.safetensors"]:
                sys.exit(f"{mlx_dir} is not {MODEL_REPO}@{args.revision}")
            print(f"MLX reference matches {MODEL_REPO}@{args.revision} (model.safetensors sha256)")
    else:
        from huggingface_hub import snapshot_download
        mlx_dir = snapshot_download(args.repo.split("@")[0], revision=args.repo.split("@")[1])
        source = args.repo
        args.recipe = ("Only the 4-bit MLX weights are published, so they were dequantized to bfloat16 with mlx-lm, mapped back to Hugging Face tensor names, "
                       "and converted; Q8_0 by the converter, Q4_K_M by `llama-quantize` from the F16 file. The quantization error of the 4-bit weights is in these files.")

    env = dict(os.environ, PYTHONPATH=os.path.join(args.llama_cpp, "gguf-py"))
    f16 = os.path.join(args.work, "F16.gguf")
    paths = {"Q8_0": os.path.join(out, "murmur-cleanup-2b-Q8_0.gguf"), "Q4_K_M": os.path.join(out, "murmur-cleanup-2b-Q4_K_M.gguf")}
    raw8 = os.path.join(args.work, "Q8_0.raw.gguf")
    for kind, target in (("f16", f16), ("q8_0", raw8)):
        if not os.path.exists(target):
            run([sys.executable, os.path.join(args.llama_cpp, "convert_hf_to_gguf.py"), hf, "--outtype", kind, "--outfile", target, "--no-mtp"], env=env)
    if not os.path.exists(paths["Q4_K_M"] + ".raw"):
        run([quant, f16, paths["Q4_K_M"] + ".raw", "Q4_K_M"])
    for kind, raw in (("Q8_0", raw8), ("Q4_K_M", paths["Q4_K_M"] + ".raw")):
        ok, _ = layers_ok(raw)
        if ok:
            shutil.copyfile(raw, paths[kind])
        else:  # the converter declared a multi-token-prediction layer the checkpoint lacks; LLamaSharp's llama.cpp refuses that header
            run([sys.executable, os.path.join(HERE, "patch_gguf_layers.py"), os.path.join(args.llama_cpp, "gguf-py"), raw, paths[kind]])
            assert layers_ok(paths[kind])[0]
    files = [(os.path.basename(p), os.path.getsize(p), sha256(p)) for p in paths.values()]
    for f in files:
        print("FILE", *f)
    import json
    print("windows-models.json files:", json.dumps([{"rfilename": n, "size": z, "lfs": {"sha256": h, "size": z}} for n, z, h in files], indent=2))

    failed = []
    if not args.skip_checks:
        # d. the F16 GGUF (llama.cpp, greedy) against the merged fp16 model (transformers, greedy): the conversion itself, before quantization
        r = subprocess.run([sys.executable, os.path.join(BENCH, "f16_check.py"), hf, f16, completion, args.val, str(args.parity_n), os.path.join(args.work, "parity"), str(args.min_f16)])
        print("[d] F16 vs fp16:", "ok" if r.returncode == 0 else "FAILED")
        failed += ["f16 vs fp16"] * (r.returncode != 0)
        helper = ["dotnet", args.helper_dll]
        base_cmd = ["ssh", "-o", "BatchMode=yes", args.vm]
        for kind, p in paths.items():
            size = os.path.getsize(p)
            free = float(vm("powershell", "-NoProfile", "-Command", "(Get-PSDrive C).Free").stdout.strip())
            if free < size + 5e8:
                sys.exit(f"VM has {free / 1e9:.1f} GB free, {kind} needs {size / 1e9:.1f} GB")
            remote = f"{args.vm_dir}/{os.path.basename(p)}"
            vm("cmd", "/c", f'mkdir "{args.vm_dir.replace("/", chr(92))}" 2>nul')
            run(["scp", "-q", "-o", "BatchMode=yes", p, f"{args.vm}:{remote}"])
            try:
                if kind == "Q8_0":  # same vocabulary in every quantization
                    r = subprocess.run([sys.executable, "-I", os.path.join(BENCH, "tokenizer_parity.py"), mlx_dir, remote, CORPUS, *base_cmd, *helper])
                    print(f"[a] tokenizer parity {kind}:", "ok" if r.returncode == 0 else "FAILED")
                    failed += [f"tokenizer parity"] * (r.returncode != 0)
                r = subprocess.run([sys.executable, os.path.join(BENCH, "revision_parity.py"), mlx_dir,
                                    args.val, str(args.parity_n), os.path.join(args.work, "parity"), kind, str(args.min_match if kind == "Q8_0" else 0), *base_cmd, *helper, remote])
                print(f"[b,c] load + output parity {kind}:", "ok" if r.returncode == 0 else "FAILED")
                failed += [f"load/parity {kind}"] * (r.returncode != 0)
            finally:
                vm("cmd", "/c", f'del "{remote.replace("/", chr(92))}"')
    if args.upload:
        from huggingface_hub import HfApi
        token = os.environ["HF_TOKEN"]
        lic = shutil.copy(os.path.join(__import__("huggingface_hub").snapshot_download(BASE, revision=BASE_REV, allow_patterns=["LICENSE"]), "LICENSE"), os.path.join(args.work, "LICENSE"))
        open(os.path.join(args.work, "README.md"), "w").write(card(files, source))
        if failed:
            sys.exit(f"not uploading: {failed}")
        api = HfApi(token=token)
        api.create_repo(GGUF_REPO, exist_ok=True)
        for src, dst in [(p, os.path.basename(p)) for p in paths.values()] + [(lic, "LICENSE"), (os.path.join(args.work, "README.md"), "README.md")]:
            api.upload_file(path_or_fileobj=src, path_in_repo=dst, repo_id=GGUF_REPO, commit_message=f"{dst}: {source}")
    sys.exit(f"FAILED: {failed}" if failed else 0)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument("--run")
    g.add_argument("--repo", help="REPO@REVISION")
    p.add_argument("--revision", help="published revision of the --run build (checked against the local MLX build; named in the card)")
    p.add_argument("--models-dir", default=os.path.expanduser("~/Local Documents/paseo/MurmurModel/models"))
    p.add_argument("--val", default=os.path.expanduser("~/Local Documents/paseo/MurmurModel/data/val_t.jsonl"))
    p.add_argument("--work")
    p.add_argument("--llama-cpp", default=os.path.expanduser("~/murmur-gguf-work/llama.cpp"))
    p.add_argument("--vm", default="murmur-win")
    p.add_argument("--vm-dir", default="C:/src/w-gguf")
    p.add_argument("--helper-dll", default="C:/src/Murmur/windows/src/Murmur.Cleanup/bin/Release/net10.0/Murmur.Cleanup.dll")
    p.add_argument("--parity-n", type=int, default=50)
    p.add_argument("--min-match", type=float, default=0.6)
    p.add_argument("--min-f16", type=float, default=0.8)
    p.add_argument("--skip-checks", action="store_true")
    p.add_argument("--upload", action="store_true")
    args = p.parse_args()
    args.work = args.work or os.path.expanduser("~/murmur-gguf-work/" + (args.run or args.repo.replace("/", "_").replace("@", "-")[:60]))
    if args.upload and not os.environ.get("HF_TOKEN"):
        sys.exit("--upload needs HF_TOKEN in the environment")
    main()
