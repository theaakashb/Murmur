# Replacing the local cleanup model on Windows

The Mac ships Murmur Cleanup 2B (MLX safetensors); Windows ships a GGUF of the same revision (`LocalCleanupModels.MurmurCleanup2B`) through LLamaSharp. Moving to a new revision, or to another model, is a short, checkable change, with the same behavior the Mac has: the old model folder is deleted once the new one is verified, a ready model can be reinstalled, and the model's capabilities (what the Local route can run) come from one record.

## What the record controls

`LocalCleanupModel` (`windows/src/Murmur.Core/LocalCleanup.cs`):

| Field | Effect |
| --- | --- |
| `Name`, `ModelId`, `Repository`, `FolderName` | Row title, History model id, pin lookup in `windows/shared/windows-models.json`, folder `<data root>\Models\<FolderName>-<rev7>` |
| `RetiredFolderNames` | Folders of the models this one replaced. Deleted after the new model verifies (in `ModelFlow`) and at launch when the new one is already ready; reported in the row message while the old one lingers (`ModelSlot.ReconcileRetired`) |
| `RunsModelLevels` | Polish, Professional and Natural run on the Local model route (`CleanupChoice.RunsModelLevels`). Without it they need a Custom Provider; with it, choosing Polish or Professional from Local rules moves to the Local model |
| `RunsProfessional` | Sends `[tone: formal]` (`ProviderID.RunsProfessional`) |
| `TakesContextAndPresets` | Sends rewrite presets as `[mode: email\|notes\|prompt]` and screen context as `[screen: ...]` (`LocalModelCleanupProvider`, `CleanupShape`). Windows does not capture screen text yet, so only presets are live |
| `TrustedLikeCloud` | Polish and Professional are held only to malfunctions by the guard. Otherwise the full guard (numbers, names, negations) applies |
| `MaximumCharacters` | Longest dictation one request takes |

## Steps

1. **Convert, check and publish the GGUF (one command per revision).**

   ```
   ~/.venvs/murmur-convert/bin/python module-one/cleanup/gguf_revision.py --run <training run> --revision <published model revision> \
     --helper-dll C:/src/w-gguf-helper/out/Murmur.Cleanup.dll
   ```

   It merges the adapter into the pinned base in fp16, converts with llama.cpp `c7fc509` (F16, Q8_0, then Q4_K_M), and runs checks that exit nonzero on failure: F16 GGUF against the merged fp16 model, token-ID parity with the Hugging Face tokenizer, loading in LLamaSharp 0.30.0 on the VM, and output parity against the MLX build on 50 `val_t` rows (counts, latency; diffs stay outside the repo). Build the helper on the VM first (`module-one/cleanup/README.md`, "Murmur Cleanup 2B revisions"). With `--upload` (and `HF_TOKEN` in the environment) it publishes both files, an Apache-2.0 `LICENSE` and a generated card to `clouddevaakash/murmur-cleanup-2b-gguf`, and it prints the `windows-models.json` file entries. Check size and SHA-256 against the Hugging Face API afterwards.
2. **Pin it.** Add the repository, the upload's commit revision and file hashes to `windows/shared/windows-models.json` (same shape as the Murmur Cleanup 2B entry). The Mac's `module-one/models/artifact-pins.json` keeps the MLX checkpoint; Windows does not read it for this model. Update `ModelId` and the pin test in `ModelDownloadTests` and the size in `ModelTextTests`.
3. **Add the profile (only for a different model; a new revision of the same model keeps the record and changes `ModelId`).** In `LocalCleanupModels`, add a record next to `MurmurCleanup2B`:

   ```csharp
   public static readonly LocalCleanupModel MurmurCleanup2B = new()
   {
       Name = "Murmur Cleanup 2B", ModelId = "<repo>@<rev7>", Repository = "<repo>", FolderName = "murmur-cleanup-2b",
       RetiredFolderNames = ["vedu-scribe-0.8b"],
       RunsModelLevels = true, RunsProfessional = true, TakesContextAndPresets = true, TrustedLikeCloud = true,
   };
   ```

   Then point `Installed` at it. Set only the capabilities the model was trained for (the Mac's 2B takes all of them).
4. **Helper limits.** `Murmur.Cleanup/Program.cs` caps the input at 512 tokens, the Mac's 2B cap (its training rows stayed under 400; the 0.8B used 400). Change `MaximumInputTokens` to match a different model. The protocol already carries `tone`, `mode`, `screen` and `terms`.
5. **Tests.** The golden tests run the Mac's behavior with `LocalCleanupModels.Use(...)` on a full-capability profile; keep them. Add a Windows pin test for the new model and update the model-row summary text if the size changes. `LocalCleanupModelSwapTests` checks the retired-folder, capability and route behavior for any profile.
6. **Verify on the VM.** Download through the Settings row, check the old folder is gone, dictate with Natural, Polish, Professional and an Email preset on the Local route, and check the guard on a few raw/cleaned pairs. Compare outputs with the Mac on the same fixtures before making it the default.

The old model's folder name is the only thing the next release must keep in `RetiredFolderNames`, for as long as users on the old release can update directly.
