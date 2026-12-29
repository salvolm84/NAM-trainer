# NAM Batch Trainer (macOS)

A native SwiftUI app that batch-trains **NAM A2** models on your Mac from re-amps of the
TONE3000 **v3 sweep**. One capture `.wav` produces one `.nam` with the same name, in the same folder.

- Training runs locally with the official open-source trainer (`neural-amp-modeler` 0.13.0,
  the release that added A2), on the Apple GPU (MPS).
- Each `.nam` holds **A2 Full** (8 channels) and **A2 Lite** (3 channels) in one file, the same
  "packed" format TONE3000 produces.
- You get a live validation-ESR graph per epoch for both sizes, with NAM's quality bands.
- Add captures by dragging `.wav` files or folders (searched recursively) onto the list or the Dock
  icon, or with **+** / ⌘O.

## Build and run

Requirements: macOS 14 or later, Apple Silicon, Xcode or Command Line Tools (Swift 6), and Python 3.10+
(python.org or Homebrew).

```sh
./scripts/build_vulkan_trainer.sh   # optional: the fast Vulkan engine (see below)
./scripts/build_app.sh              # → build/NAM Batch Trainer.app
open "build/NAM Batch Trainer.app"
```

You can also open `Package.swift` in Xcode, or run `swift run` while developing.

The first time it launches, the app offers to install the **training engine**: a private Python
virtual environment in `~/Library/Application Support/NAMBatchTrainer/venv` with
`neural-amp-modeler==0.13.0` and PyTorch (about 1 GB). Your system Python is not modified.

## Training engines

Choose the engine under **Settings → Engine**.

| | Official (default) | Fast (Vulkan) |
|---|---|---|
| Trainer | `neural-amp-modeler` 0.13 (PyTorch, MPS) | TONE3000's [nam-a2-vulkan-trainer](https://github.com/tone-3000/nam-a2-vulkan-trainer) 0.5.0 (C++, Vulkan on Metal through MoltenVK) |
| Same code as TONE3000's website | yes | no: an independent implementation |
| Speed (M4 Pro, 400 epochs) | ~35 min per capture | ~16 min per capture |
| Lite / Full | trained together | trained one after the other (Lite first) |
| NAM data checks and latency | built in | NAM's checks run first through the Python engine, and its calibrated latency is passed as `--delay` |
| Settings it doesn't use | – | batch size and samples per example (fixed at the official 16 / 8192), weight decay, stop at target ESR |
| Extra setting | – | patience: stop a size when its ESR hasn't improved for N epochs |

Both engines write the same A2 file: one `.nam` (v0.7.0 SlimmableContainer) containing A2 Lite and A2 Full,
saved next to the capture. The Vulkan engine measures GPU against CPU speed for each size the
first time it runs (about 30 s) and saves the result in
`~/Library/Application Support/NAMBatchTrainer/vulkan-tuning.json`.

Stopping with "save best" during the Vulkan engine's Lite phase saves a Lite-only model, because
the Full size hasn't started yet.

**Building it:** `scripts/build_vulkan_trainer.sh` clones the trainer at a pinned commit, builds it
with its GPU backend, and stages it in `vendor/`. `build_app.sh` then bundles it with
`libMoltenVK.dylib` into `Contents/Helpers`, so the finished app needs no Homebrew. Building needs
`brew install cmake molten-vk vulkan-headers vulkan-loader shaderc`. The trainer is GPL-3.0 (see
`Contents/Resources/Licenses`). That's fine for personal use; distributing the app with the
trainer bundled means meeting the GPL's terms.

## Using it

1. **Settings → Input sweep → Choose…**: pick the TONE3000 v3 sweep file you re-amped. NAM
   identifies it by its audio content (exact or content-hash match) and the app shows the
   detected version. You only do this once.
2. Drop your captures in. They must be the same length as the sweep (up to 1 s longer is allowed)
   and 48 kHz, mono, ideally 24-bit. Files that break these rules are flagged before training.
3. Press **Start** (⌘R). Files are trained one after another. Select a file to see its ESR graph,
   stats, ETA and full log.
4. **Stop** offers three options: after the current file; now, saving the best model so far (⌘.);
   or now, discarding it.

If `<name>.nam` already exists, the app asks whether to overwrite or skip. You can change this under
Settings → Output.

## Default settings (= TONE3000 online trainer)

| Setting | Default | Source |
|---|---|---|
| Architecture | NAM A2, packed Full + Lite | NAM 0.13 simplified trainer / TONE3000 |
| Max epochs | **400** | TONE3000 capture guide ("Max Epochs: 400") |
| Best fit | on: best validation epoch kept per size | NAM `PackedBestCheckpoint` |
| Latency | automatic (blip detection) | NAM |
| Stop at ESR threshold | off | NAM |
| Ignore data checks | off | NAM |
| Batch size / ny / seed | 16 / 8192 / 0 | NAM `core.train` |
| Optimiser | Adam, lr 0.004, weight decay 3.17e-7 | `config_model_packed.json` |
| LR schedule | ExponentialLR γ = 0.994 per epoch | `config_model_packed.json` |
| Loss | MSE + 0.0005 × MRSTFT; ESR for validation | `config_model_packed.json` |
| Normalisation | output to −18 dBFS RMS | NAM data config |

**Reset to TONE3000 Defaults** in the settings panel restores all of these. Metadata (modeled by,
gear make/model/type, tone type, dBu levels) is written into every `.nam`. The model name is the
file name.

## How it works

```
SwiftUI app ──(job.json)──▶ venv/bin/python nam_worker.py ──▶ nam.train.core.train()
     ▲                                  │
     └──── "@@NAM {json}" events ◀──────┘   (epoch ESR per submodel, latency, checks, done)
```

`Sources/NAMBatchTrainer/Resources/nam_worker.py` calls the same `core.train()` and `export()`
that NAM's own GUI trainer uses. It wraps three internals:

- It applies the advanced hyper-parameters to the A2 config. NAM has no arguments for these, and
  the defaults leave the config unchanged.
- It adds a Lightning callback that streams per-epoch ESR and checks for a stop request.
- It reports the detected latency and the data-check results.

Run folders (checkpoints, Lightning logs) are kept in `~/Library/Caches/NAMBatchTrainer/runs`
during training and deleted afterwards, unless you turn on "Keep training files".

## Troubleshooting

- **"Not a recognised sweep"**: NAM only trains from its known input files. Use the unmodified
  v3 sweep, not a trimmed or resampled copy.
- **"Data checks failed"**: the two validation segments of your recording differ (noise, a noise
  gate, modulation or time-based effects, a drifting interface clock). Fix the capture, or enable
  *Ignore data checks* at your own risk.
- **Engine problems**: Training → Training Engine… → Reinstall.

## License

NAM Batch Trainer is released under the [MIT License](LICENSE).

Third-party components keep their own licenses and are not covered by it:

- [nam-a2-vulkan-trainer](https://github.com/tone-3000/nam-a2-vulkan-trainer) (GPL-3.0-only), the optional Fast engine. It is built separately by `scripts/build_vulkan_trainer.sh` and runs as its own program in `Contents/Helpers`.
- [MoltenVK](https://github.com/KhronosGroup/MoltenVK) (Apache-2.0), bundled with the Fast engine.
- [neural-amp-modeler](https://github.com/sdatkinson/neural-amp-modeler) (MIT) and PyTorch, installed by the app on first run.
