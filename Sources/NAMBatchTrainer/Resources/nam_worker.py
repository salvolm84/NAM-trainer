"""
NAM Batch Trainer - training worker.

Runs one NAM A2 training job using the official "simplified trainer" pipeline of
neural-amp-modeler (nam.train.core.train, the same code path used by NAM's GUI
trainer and by TONE3000), and streams machine-readable progress events to stdout.

Every event is a single line:   @@NAM {"type": ..., ...}
Any other line on stdout/stderr is plain log output.

Usage:
    python -u nam_worker.py <job.json>

Job modes ("mode" key):
    "env"    -> report versions of nam / torch / available accelerator
    "probe"  -> detect the version of an input sweep file
    "check"  -> NAM's pre-training data checks + latency, without training
    "train"  -> train one model and export <nam_basename>.nam into <nam_output_dir>
"""

import json
import os
import sys
import traceback
import types

EVENT_PREFIX = "@@NAM "


def emit(event_type: str, **payload):
    payload["type"] = event_type
    sys.stdout.write(EVENT_PREFIX + json.dumps(payload, default=_json_default) + "\n")
    sys.stdout.flush()


def _json_default(o):
    try:
        return float(o)
    except Exception:
        return str(o)


def _prepare_environment():
    # Never open windows: no matplotlib GUI, no tkinter modals.
    os.environ.setdefault("MPLBACKEND", "Agg")
    os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
    try:
        import tkinter  # noqa: F401  (nam.train.core imports it at module level)
    except Exception:
        # Some Python builds (e.g. Homebrew without python-tk) lack Tk. NAM only
        # needs it for GUI modals, which we never trigger, so a stub is enough.
        sys.modules["tkinter"] = types.ModuleType("tkinter")
    import matplotlib

    matplotlib.use("Agg", force=True)


# ----------------------------------------------------------------------------- env


def run_env(job):
    import torch

    import nam

    if torch.cuda.is_available():
        accel = "cuda"
    elif torch.backends.mps.is_available():
        accel = "mps"
    else:
        accel = "cpu"
    emit(
        "env",
        nam_version=getattr(nam, "__version__", "unknown"),
        torch_version=torch.__version__,
        python_version=sys.version.split()[0],
        accelerator=accel,
    )


# --------------------------------------------------------------------------- probe


def run_probe(job):
    from nam.data import wav_to_np
    from nam.train import core

    path = job["input_path"]
    x, info = wav_to_np(path, info=True)
    try:
        version, strong = core._detect_input_version(path)
        emit(
            "probe",
            recognized=True,
            version=str(version),
            strong_match=bool(strong),
            sample_rate=info.rate,
            num_samples=int(len(x)),
        )
    except Exception as e:  # _InputValidationError
        emit(
            "probe",
            recognized=False,
            version=None,
            strong_match=False,
            sample_rate=info.rate,
            num_samples=int(len(x)),
            message=str(e),
        )


# --------------------------------------------------------------------------- check


def run_check(job):
    """
    NAM's pre-training checks without training: sample rates, lengths, input version,
    latency calibration and the data checks (v3 validation-replicate ESR). Used before
    training with another engine, so it gets the same safety net and the same latency.
    """
    from nam.data import wav_to_tensor
    from nam.train import core

    input_path, output_path = job["input_path"], job["output_path"]
    sr = core._check_audio_sample_rates(input_path, output_path)
    if not sr.passed:
        emit("error", kind="exception",
             message=f"Different sample rates: input {sr.input} Hz, output {sr.output} Hz.")
        return 1
    length = core._check_audio_lengths(input_path, output_path)
    if not length.passed:
        emit("error", kind="exception",
             message=f"The recording differs in length from the sweep by "
                     f"{length.delta_seconds:.2f} s. It must be the same length (up to 1 s longer).")
        return 1

    version, _strong = core._detect_input_version(input_path)
    manual = job.get("latency")
    analysis = core._analyze_latency(
        None if manual is None else int(manual), version, input_path, output_path, silent=True
    )
    final_latency = core._get_final_latency(analysis)  # raises if it can't be determined
    emit(
        "latency",
        latency=final_latency,
        manual=analysis.manual,
        recommended=analysis.calibration.recommended,
        warnings=analysis.calibration.warnings.model_dump(),
    )

    replicate = None
    if version.major == 3:
        info = core._V3_DATA_INFO
        y = wav_to_tensor(output_path, rate=info.rate)
        n = len(wav_to_tensor(input_path))
        replicate = float(core._ESR(y[: info.t_validate], y[n - info.t_validate : n]).item())

    checks = core._check_data(input_path, output_path, version, final_latency, True)
    passed = True if checks is None else bool(checks.passed)
    emit("checks", passed=passed, version=version.major, replicate_esr=replicate)
    if not passed and not job.get("ignore_checks", False):
        emit(
            "error",
            kind="checks_failed",
            message=(
                "The data checks failed (the two validation segments of the recording "
                "do not match: noise, drift or a gate/time-based effect). Re-check the "
                "capture, or enable 'Ignore checks' at your own risk."
            ),
        )
        return 2
    emit("check_done", latency=final_latency, passed=passed)
    return 0


# --------------------------------------------------------------------------- train


def run_train(job):
    import pytorch_lightning as pl

    from nam.models.metadata import GearType, ToneType, UserMetadata
    from nam.train import core
    from nam.train import metadata as train_metadata
    from nam.train.lightning_module import PackedBestCheckpoint

    train_dir = job["train_dir"]
    os.makedirs(train_dir, exist_ok=True)
    stop_file = os.path.join(train_dir, "STOP")
    epochs = int(job["epochs"])

    # ---- Hyper-parameter overrides -------------------------------------------------
    # The official A2 recipe (lr / decay / weight decay / MRSTFT weight) lives in
    # nam/train/_resources/config_model_packed.json. core.train() exposes no argument
    # for it, so we wrap _get_configs() and edit the configs it returns. With the
    # default values from the app, nothing changes versus the stock recipe.
    original_get_configs = core._get_configs

    def patched_get_configs(*args, **kwargs):
        data_config, model_config, learning_config = original_get_configs(
            *args, **kwargs
        )
        model_config["optimizer"]["lr"] = float(job["lr"])
        model_config["optimizer"]["weight_decay"] = float(job["weight_decay"])
        model_config["lr_scheduler"]["kwargs"]["gamma"] = float(job["lr_decay"])
        model_config["loss"]["mrstft_weight"] = float(job["mrstft_weight"])

        trainer_cfg = learning_config["trainer"]
        if job.get("accelerator", "auto") == "cpu":
            trainer_cfg.pop("devices", None)
            trainer_cfg["accelerator"] = "cpu"
        trainer_cfg["enable_progress_bar"] = False
        trainer_cfg["enable_model_summary"] = False
        trainer_cfg["log_every_n_steps"] = 1

        emit(
            "config",
            optimizer=model_config["optimizer"],
            lr_scheduler=model_config["lr_scheduler"],
            loss=model_config["loss"],
            trainer={k: v for k, v in trainer_cfg.items()},
            batch_size=learning_config["train_dataloader"]["batch_size"],
            submodels=[s["name"] for s in model_config["net"]["config"]["submodels"]],
        )
        return data_config, model_config, learning_config

    core._get_configs = patched_get_configs

    # ---- Report the latency that will be used -------------------------------------
    original_final_latency = core._get_final_latency

    def patched_final_latency(latency_analysis):
        value = original_final_latency(latency_analysis)
        emit(
            "latency",
            latency=value,
            manual=latency_analysis.manual,
            recommended=latency_analysis.calibration.recommended,
            warnings=latency_analysis.calibration.warnings.model_dump(),
        )
        return value

    core._get_final_latency = patched_final_latency

    # ---- Report the data checks ----------------------------------------------------
    original_check_data = core._check_data

    def patched_check_data(*args, **kwargs):
        out = original_check_data(*args, **kwargs)
        if out is not None:
            emit("checks", passed=bool(out.passed), version=out.version)
        return out

    core._check_data = patched_check_data

    # ---- Progress + stop callback --------------------------------------------------
    holder = {"packed_best": None}

    class ProgressCallback(pl.Callback):
        def __init__(self):
            super().__init__()
            self._last_batch_emit = -1

        def on_train_start(self, trainer, pl_module):
            names = list(getattr(pl_module.net, "submodel_names", []))
            emit(
                "train_start",
                epochs=trainer.max_epochs,
                batches_per_epoch=int(trainer.num_training_batches),
                submodels=names,
                device=str(pl_module.device),
                receptive_field=int(pl_module.net.receptive_field),
            )

        def on_train_batch_end(self, trainer, pl_module, outputs, batch, batch_idx):
            if os.path.exists(stop_file):
                trainer.should_stop = True
            n = max(int(trainer.num_training_batches), 1)
            # Emit ~10 progress updates per epoch.
            step = max(n // 10, 1)
            if batch_idx % step == 0 or batch_idx == n - 1:
                emit(
                    "batch",
                    epoch=int(trainer.current_epoch) + 1,
                    batch=int(batch_idx) + 1,
                    batches=n,
                )

        def on_validation_end(self, trainer, pl_module):
            if getattr(trainer, "sanity_checking", False):
                return
            m = trainer.callback_metrics
            names = list(getattr(pl_module.net, "submodel_names", []))
            per_model = {}
            for i, name in enumerate(names):
                key = f"ESR_packed_{i}"
                if key in m:
                    per_model[name] = float(m[key].detach().cpu())
            lr = None
            try:
                lr = float(trainer.optimizers[0].param_groups[0]["lr"])
            except Exception:
                pass
            emit(
                "epoch",
                epoch=int(trainer.current_epoch) + 1,
                epochs=int(trainer.max_epochs),
                esr=per_model,
                esr_total=float(m["ESR"].detach().cpu()) if "ESR" in m else None,
                lr=lr,
            )

    original_get_callbacks = core.get_callbacks

    def patched_get_callbacks(*args, **kwargs):
        callbacks = original_get_callbacks(*args, **kwargs)
        for c in callbacks:
            if isinstance(c, PackedBestCheckpoint):
                holder["packed_best"] = c
        callbacks.append(ProgressCallback())
        return callbacks

    core.get_callbacks = patched_get_callbacks

    # ---- User metadata -------------------------------------------------------------
    md = job.get("metadata") or {}

    def opt_str(key):
        v = md.get(key)
        return v if v not in (None, "") else None

    def opt_float(key):
        v = md.get(key)
        return float(v) if v not in (None, "") else None

    user_metadata = UserMetadata(
        name=opt_str("name") or job["nam_basename"],
        modeled_by=opt_str("modeled_by"),
        gear_type=GearType(md["gear_type"]) if opt_str("gear_type") else None,
        gear_make=opt_str("gear_make"),
        gear_model=opt_str("gear_model"),
        tone_type=ToneType(md["tone_type"]) if opt_str("tone_type") else None,
        input_level_dbu=opt_float("input_level_dbu"),
        output_level_dbu=opt_float("output_level_dbu"),
    )

    # ---- Train ---------------------------------------------------------------------
    emit("phase", phase="checking")
    latency = job.get("latency")
    threshold_esr = job.get("threshold_esr")
    train_output = core.train(
        job["input_path"],
        job["output_path"],
        train_dir,
        epochs=epochs,
        latency=None if latency is None else int(latency),
        batch_size=int(job["batch_size"]),
        ny=int(job["ny"]),
        seed=None if job.get("seed") is None else int(job["seed"]),
        save_plot=False,
        silent=True,
        modelname=job["nam_basename"],
        ignore_checks=bool(job.get("ignore_checks", False)),
        local=False,
        threshold_esr=None if threshold_esr is None else float(threshold_esr),
        user_metadata=user_metadata,
    )

    if train_output is None or train_output.model is None:
        emit(
            "error",
            message=(
                "The data checks failed (e.g. the two validation segments of the "
                "recording do not match: noise, drift or a gate/time-based effect). "
                "Re-check the capture, or enable 'Ignore checks' at your own risk."
            ),
            kind="checks_failed",
        )
        return 2

    # ---- Export (same as NAM's GUI trainer) ----------------------------------------
    emit("phase", phase="exporting")
    out_dir = job["nam_output_dir"]
    basename = job["nam_basename"]
    train_output.model.net.export(
        out_dir,
        basename=basename,
        user_metadata=user_metadata,
        other_metadata={
            train_metadata.TRAINING_KEY: train_output.metadata.model_dump()
        },
    )
    nam_path = os.path.join(out_dir, basename + ".nam")

    best = {}
    pb = holder["packed_best"]
    if pb is not None:
        for i in sorted(pb.best):
            b = pb.best[i]
            best[b["submodel_name"]] = {
                "esr": float(b["best_metric"]),
                "epoch": int(b["epoch"]) + 1,
            }
    emit(
        "done",
        nam_path=nam_path,
        validation_esr_total=train_output.metadata.validation_esr,
        best=best,
        stopped=os.path.exists(stop_file),
    )
    return 0


def main():
    if len(sys.argv) != 2:
        print("usage: nam_worker.py <job.json>", file=sys.stderr)
        return 64
    with open(sys.argv[1], "r") as fp:
        job = json.load(fp)
    _prepare_environment()
    mode = job.get("mode", "train")
    try:
        if mode == "env":
            run_env(job)
            return 0
        if mode == "probe":
            run_probe(job)
            return 0
        if mode == "check":
            return run_check(job)
        if mode == "train":
            return run_train(job)
        emit("error", message=f"Unknown mode {mode!r}")
        return 64
    except Exception as e:
        traceback.print_exc()
        emit("error", message=f"{type(e).__name__}: {e}", kind="exception")
        return 1


if __name__ == "__main__":
    sys.exit(main())
