"""Fit compact MERT probes for gaps in Metal's MTG-Jamendo taxonomy.

The source directory uses the existing train_music_tags metadata and
precomputed normalized MERT window vectors.
"""
import argparse
import json
from pathlib import Path

import numpy as np
import torch

from train_music_tags import catalog, metrics, verify_artist_splits

CANDIDATES = {
    "Genre": ["house", "rap", "trap", "phonk", "indie", "alternative", "metal", "punk", "rnb", "experimental"],
    "Instrument": ["strings", "brass", "drummachine", "percussion"],
    "Mood": ["calm", "energetic", "melancholic", "nostalgic", "sad", "euphoric", "anxious", "aggressive", "romantic", "serene",
             "tense", "dark", "atmospheric"],
}
PREFIXES = {"Genre": "genre", "Instrument": "instrument", "Mood": "mood/theme"}


def train(windows, truth, balance=0, regularization=.0005):
    mean_vectors = torch.from_numpy(np.stack([vector.mean(axis=0) for vector in windows]))
    targets = torch.tensor(truth, dtype=torch.float32)
    positive_weight = torch.tensor((len(truth) / truth.sum() - 1) ** balance)
    model = torch.nn.Linear(1536, 1)
    optimizer = torch.optim.LBFGS(model.parameters(), max_iter=65, line_search_fn="strong_wolfe")

    def fit():
        optimizer.zero_grad()
        scores = model(mean_vectors).flatten()
        loss = torch.nn.functional.binary_cross_entropy_with_logits(scores, targets, pos_weight=positive_weight)
        loss += regularization * model.weight.square().sum()
        loss.backward()
        return loss

    optimizer.step(fit)
    return model.eval()


def predict(model, windows):
    counts = np.asarray([len(track) for track in windows])
    with torch.inference_mode():
        scores = model(torch.from_numpy(np.concatenate(windows))).sigmoid().flatten().numpy()
    return np.add.reduceat(scores, np.r_[0, np.cumsum(counts)[:-1]]) / counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("corpus", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--expand", action="store_true", help="keep shipped probes and tune new labels on validation only")
    parser.add_argument("--mood-expansion", action="store_true", help="expand with exact Energetic, Calm and Sad labels")
    parser.add_argument("--balanced-label", action="append", default=[],
                        help="compare positive-class weights using validation average precision for this label")
    parser.add_argument("--focused-cohorts", type=Path,
                        help="additional training samples and separate test cohorts from prepare_music_probes.py")
    args = parser.parse_args()
    args.expand |= args.mood_expansion or args.focused_cohorts is not None
    torch.manual_seed(2044)
    torch.set_num_threads(3)
    records = catalog(args.corpus)
    verify_artist_splits(args.corpus, records)
    sources = {f.stem: f for f in (args.corpus / "vectors").glob("*.npy")}
    vectors = {}
    for path in records:
        source = sources.get(Path(path).name)
        if source is not None:
            vec = np.load(source, allow_pickle=False)
            if vec.ndim == 2 and vec.shape[1] == 1536 and len(vec):
                vectors[path] = vec.astype(np.float32)
    prior = json.loads(args.manifest.read_text())
    released = set(prior["labels"])
    if args.expand:
        released.update(item["label"] for item in prior.get("supplementalProbes", []))
    cohorts = json.loads(args.focused_cohorts.read_text()) if args.focused_cohorts else None
    baseline = {fold: set(files) for fold, files in cohorts["baseline"].items()} if cohorts else {}
    focused_train = {name for folds in cohorts["added"].values() for name in folds["train"]} if cohorts else set()
    report = []
    for group, names in ({"Mood": ["energetic", "calm", "sad"]} if args.mood_expansion else CANDIDATES).items():
        partitions = [[p for p in vectors if records[p].get(group, (None,))[0] == split
                       and (not cohorts or Path(p).name in baseline[split]
                            or (split == "train" and Path(p).name in focused_train))]
                      for split in ("train", "val", "test")]
        train_windows, val_windows, test_windows = [[vectors[p] for p in part] for part in partitions]
        for name in names:
            label = PREFIXES[group] + "---" + name
            if label in released:
                continue
            labels = [np.array([label in records[p][group][1] for p in part], dtype=int)
                      for part in partitions]
            y, yv, yt = labels
            if min(y.sum(), yv.sum(), yt.sum()) < 8:
                print(label, "insufficient positives", [int(x.sum()) for x in labels])
                continue
            strengths = [0, 0.5, 1.0] if args.expand else ([0.25, 0.5, 0.75, 1.0] if label in args.balanced_label else [0])
            regularizers = [.00015, .0005, .002] if args.expand else [.0005]
            choices = [(train(train_windows, y, balance, regularizer), balance, regularizer)
                       for balance in strengths for regularizer in regularizers]
            models = []
            for model, balance, regularizer in choices:
                scores = predict(model, val_windows)
                threshold = float(max(np.quantile(scores, np.linspace(.5, .998, 120)),
                                      key=lambda cut: metrics(scores, yv, cut)["F1_at_validation_threshold"]))
                quality = metrics(scores, yv, threshold)
                models.append((quality["F1_at_validation_threshold"], quality["AP"], model, balance, regularizer, threshold, scores))
            _, _, model, balance, regularizer, threshold, val = max(models, key=lambda row: row[:2])
            v = metrics(val, yv, threshold)
            t = metrics(predict(model, test_windows), yt, threshold)
            print(label, "validation", v, "test", t)
            companion = None
            if cohorts and label in cohorts["added"]:
                extra = set(cohorts["added"][label]["test"])
                extra -= baseline["test"]
                qualified = [p for p in vectors if records[p].get(group, (None,))[0] == "test"
                             and Path(p).name in extra]
                if qualified:
                    scores = predict(model, [vectors[p] for p in qualified])
                    truth = np.array([label in records[p][group][1] for p in qualified])
                    companion = {"positives": int(truth.sum()), "samples": len(truth),
                                 "recallAtValidationThreshold": float(np.mean(scores[truth] >= threshold)) if truth.any() else 0}
                    print(label, "independent focused positives", companion)
            if (v["AUROC"] < .62 or v["AP"] <= float(yv.mean()) + .04
                or v["F1_at_validation_threshold"] < .24 or t["AUROC"] < .65
                or t["AP"] <= float(yt.mean()) + .04 or t["F1_at_validation_threshold"] < .22):
                continue
            report.append({"label": label, "weights": model.weight.detach().flatten().tolist(),
                           "bias": float(model.bias.detach()[0]), "trainingTracks": len(y),
                           "validationThreshold": threshold, "validation": v, "test": t,
                           "architecture": f"linear, positive-class weight exponent {balance:g}, L2 {regularizer:g}"})
            if companion is not None:
                report[-1]["focusedTest"] = companion
    if not report:
        raise ValueError("No supplemental probe passed the release gate")
    if args.expand:
        previous = (prior.get("supplementalRevision") or "").rsplit("-v", 1)[-1]
        version = int(previous) + 1 if previous.isdigit() else 3
        prior["supplementalRevision"] = f"mtg-jamendo-mert-supplemental-v{version}"
    else:
        prior["supplementalRevision"] = "mtg-jamendo-mert-supplemental-v2" if args.balanced_label else "mtg-jamendo-mert-supplemental-v1"
    metadata = [{k: v for k, v in row.items() if k not in ("weights", "bias")} for row in report]
    weights = {row["label"]: {"weights": row["weights"], "bias": row["bias"]} for row in report}
    prior["supplementalProbes"] = (prior.get("supplementalProbes", []) if args.expand else []) + metadata
    prior["supplementalWeights"] = (prior.get("supplementalWeights", {}) if args.expand else {}) | weights
    args.output.write_text(json.dumps(prior, indent=2) + "\n")
    print("Selected", [row["label"] for row in report])


if __name__ == "__main__":
    main()
