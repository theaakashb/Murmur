# Replacing the local cleanup model on Windows

The Mac ships Murmur Cleanup 1.2B (MLX safetensors); Windows ships a GGUF of the same revision (`LocalCleanupModels.MurmurCleanup1_2B`) through LLamaSharp. Moving to a new revision, or to another model, is a short, checkable change, with the same behavior the Mac has: the old model folder is deleted once the new one is verified, a ready model can be reinstalled, and the model's capabilities (what the Local route can run) come from one record.

## What the record controls

`LocalCleanupModel` (`windows/src/Murmur.Core/LocalCleanup.cs`):

| Field | Effect |
| --- | --- |
| `Name`, `ModelId`, `Repository`, `FolderName` | Row title, History model id, pin lookup in `windows/shared/windows-models.json`, folder `<data root>\Models\<FolderName>-<rev7>` |
| `RetiredFolderNames` | Folders of the models this one replaced. Deleted after the new model verifies (in `ModelFlow`) and at launch when the new one is already ready; reported in the row message while the old one lingers (`ModelSlot.ReconcileRetired`) |
| `RunsModelLevels` | Polish, Professional and Natural run on the Local model route (`CleanupChoice.RunsModelLevels`). Without it they need a Custom Provider (choosing Polish or Professional moves there) and the guide offers only Tidy; with it they run on the Local model |
| `RunsProfessional` | Sends `[tone: formal]` (`ProviderID.RunsProfessional`) |
| `TakesContextAndPresets` | Sends rewrite presets as `[mode: email\|notes\|prompt]` and screen context as `[screen: ...]` (`LocalModelCleanupProvider`, `CleanupShape`). Windows reads screen text through UI Automation when the setting is on (`FocusProbe.ReadScreenText`, `AppServices.CaptureScreenContextAsync`) |
| `TrustedLikeCloud` | Polish and Professional are held only to malfunctions by the guard. Otherwise the full guard (numbers, names, negations) applies |
| `MaximumCharacters` | Longest dictation one request takes |

## Steps

1. **Convert, check and publish the GGUF.** Murmur Cleanup 1.2B (LFM2.5, `model_type: lfm2`) was converted by the model owner: the LoRA adapter merged into the pinned base in fp16 (published as `clouddevaakash/murmur-cleanup-1.2b-fp16`), then `convert_hf_to_gguf.py --outtype q8_0` at llama.cpp `c7fc509`; no header patch is needed for `lfm2`. Q8_0 only, since a second quantization of 4-bit-trained weights adds error. Check it with the bench scripts, which use the runtime prompt: `windows/bench/cleanup/revision_parity.py` (helper output against MLX) and `run_corpus.py` (latency). Publish the GGUF with the model's own licence (LFM Open License v1.0 for 1.2B) and a modification notice, then check size and SHA-256 against the Hugging Face API. `module-one/cleanup/gguf_revision.py` still targets the Qwen3.5 2B (its base, `--no-mtp`, header patch, Apache card) and needs generalising before it can build an LFM revision.
2. **Pin it.** Add the repository, the upload's commit revision and file hashes to `windows/shared/windows-models.json` (same shape as the Murmur Cleanup 1.2B entry). The Mac's `module-one/models/artifact-pins.json` keeps the MLX checkpoint; Windows does not read it for this model. Update `ModelId` and the pin test in `ModelDownloadTests` and the size in `ModelTextTests`.
3. **Add the profile (only for a different model; a new revision of the same model keeps the record and changes `ModelId`).** In `LocalCleanupModels`, add a record next to `MurmurCleanup1_2B`:

   ```csharp
   public static readonly LocalCleanupModel MurmurCleanup1_2B = new()
   {
       Name = "Murmur Cleanup 1.2B", ModelId = "<repo>@<rev7>", Repository = "<repo>", FolderName = "murmur-cleanup-1.2b",
       RetiredFolderNames = ["murmur-cleanup-2b", "vedu-scribe-0.8b"],
       RunsModelLevels = true, RunsProfessional = true, TakesContextAndPresets = true, TrustedLikeCloud = true,
   };
   ```

   Then point `Installed` at it. Set only the capabilities the model was trained for (the Mac's 1.2B takes all of them).
4. **Helper limits.** `Murmur.Cleanup/Program.cs` caps the input at 512 tokens, the Mac's 1.2B cap (its training rows stayed under 400). `Chatml` holds the model's chat template: a different model family needs its own (LFM2.5 omits `<|startoftext|>` because the GGUF adds BOS; Qwen3.5 opened an empty think block). Change `MaximumInputTokens` to match a different model. The protocol already carries `tone`, `mode`, `screen` and `terms`.
5. **Tests.** The golden tests run the Mac's behavior with `LocalCleanupModels.Use(...)` on a full-capability profile; keep them. Add a Windows pin test for the new model and update the model-row summary text if the size changes. `LocalCleanupModelSwapTests` checks the retired-folder, capability and route behavior for any profile.
6. **Verify on the VM.** Download through the Settings row, check the old folder is gone, dictate with Natural, Polish, Professional and an Email preset on the Local route, and check the guard on a few raw/cleaned pairs. Compare outputs with the Mac on the same fixtures before making it the default.

The old model's folder name is the only thing the next release must keep in `RetiredFolderNames`, for as long as users on the old release can update directly.
