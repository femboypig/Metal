"""Fit supplemental MERT heads from exported vectors and MTG-Jamendo annotations."""

import argparse
from collections import Counter
import csv
from hashlib import sha256
import json
from pathlib import Path

import numpy as np
from scipy.optimize import minimize
from scipy.special import expit

from train_music_tags import metrics


SPLITS = ("train", "val", "test")
ANNOTATED_LABELS = {
    "mood/theme---sad": ("mood_sad", "sad"),
    "mood/theme---aggressive": ("mood_aggressive", "aggressive"),
    "genre---alternative": ("genre_dortmund", "alternative"),
}


def track_id(path):
    return Path(path).name.split(".", 1)[0]


def annotation_rows(path):
    with path.open(newline="") as stream:
        return list(csv.reader(stream, delimiter="\t"))[1:]


def uploader_samples(metadata, cohorts, vectors, family, label):
    artists = {}
    samples = []
    for split in SPLITS:
        included = set(cohorts["baseline"][split])
        if split == "train":
            for extra in cohorts["added"].values():
                included.update(extra["train"])
        ids = {track_id(path) for path in included}
        rows = annotation_rows(metadata / f"autotagging_{family}-{split.replace('val', 'validation')}.tsv")
        fold = []
        for _, artist, _, path, _, *labels in rows:
            if artists.setdefault(artist, split) != split:
                raise ValueError(f"Artist appears across folds: {artist}")
            identity = track_id(path)
            if identity in ids and identity in vectors:
                fold.append((artist, vectors[identity], int(label in labels)))
        samples.append(fold)
    return samples


def listening_samples(annotations, vectors, task, positive, stratify):
    by_artist = {}
    folds = [[], [], []]
    for _, artist, _, path, _, *labels in annotation_rows(annotations):
        identity = track_id(path)
        if identity not in vectors:
            continue
        votes = next((values.split(",") for name, values in
                      (item.split("---", 1) for item in labels) if name == task), [])
        if len(votes) != 3 or len(set(votes)) != 1:
            continue
        sample = (artist, vectors[identity], int(votes[0] == positive))
        if stratify:
            by_artist.setdefault(artist, []).append(sample)
        else:
            group = int.from_bytes(sha256(artist.encode()).digest()[:8], "big") % 10
            fold = 0 if group < 6 else 1 if group < 8 else 2
            folds[fold].append(sample)
    if stratify:
        # Assign whole artists before fitting so rare positives are represented in every fold.
        positives = [0, 0, 0]
        totals = [0, 0, 0]
        proportions = [0.6, 0.2, 0.2]
        ordered = sorted(by_artist.items(), key=lambda entry: (
            -sum(row[2] for row in entry[1]), -len(entry[1]), sha256(entry[0].encode()).digest()))
        for _, rows in ordered:
            count = sum(row[2] for row in rows)
            fold = min(range(3), key=lambda index: (
                (positives[index] + count / 2) / proportions[index] if count else 0,
                (totals[index] + len(rows) / 2) / proportions[index]))
            positives[fold] += count
            totals[fold] += len(rows)
            folds[fold].extend(rows)
    return folds


def expert_samples(directory, metadata, vectors, family, name):
    import pyarrow.parquet as parquet

    group = {"mood/theme": "mood", "genre": "genre", "instrument": "instrument"}[family]
    taxonomy = "moodtheme" if group == "mood" else group
    artists = {}
    for split in SPLITS:
        rows = annotation_rows(metadata / f"autotagging_{taxonomy}-{split.replace('val', 'validation')}.tsv")
        for identity, artist, _, path, _, *_ in rows:
            artists[identity] = (artist, track_id(path))

    def tagged(path, field):
        mapped = []
        for row in parquet.read_table(path, columns=["source_id", field]).to_pylist():
            if row["source_id"] not in artists:
                continue
            artist, identity = artists[row["source_id"]]
            tags = {tag.strip() for tag in (row[field] or "").split(",")}
            mapped.append((artist, identity, int(name in tags)))
        return sorted(mapped, key=lambda row: row[1])

    expert = tagged(directory / f"{group}-expert-test.parquet", "tags_expert")
    training = tagged(directory / f"{group}-clear-train.parquet", "tags_clear")
    heldout_artists = {artist for artist, _, _ in expert}
    folds = [[], [], []]
    for artist, identity, truth in training:
        if artist in heldout_artists or identity not in vectors:
            continue
        group = int.from_bytes(sha256(artist.encode()).digest()[:8], "big") % 5
        folds[int(group == 0)].append((artist, vectors[identity], truth))
    folds[2] = [(artist, vectors[identity], truth) for artist, identity, truth in expert if identity in vectors]
    return folds


def recorded_samples(cohorts, vectors, name):
    folds = {"training": [], "validation": [], "test": []}
    artists = {}
    for path, (_, artist, split, _, tags) in cohorts.items():
        if artists.setdefault(artist, split) != split:
            raise ValueError(f"Artist appears in more than one fold: {artist}")
        identity = track_id(path)
        if identity in vectors:
            folds[split].append((artist, vectors[identity], int(name in tags)))
    return list(folds.values())


def fit(label, samples):
    truth = [np.asarray([label for _, _, label in fold], dtype=int) for fold in samples]
    support = [min(int(y.sum()), len(y) - int(y.sum())) for y in truth]
    if min(support) < 8:
        return {"label": label, "support": support, "accepted": False}, None

    train, validation, test = truth
    pooled = np.stack([embeddings.mean(axis=0) for _, embeddings, _ in samples[0]])
    counts = [np.asarray([len(embeddings) for _, embeddings, _ in fold]) for fold in samples]
    windows = [np.concatenate([embeddings for _, embeddings, _ in fold]) for fold in samples]
    starts = [np.r_[0, np.cumsum(count)[:-1]] for count in counts]

    def predict(fold, weights, bias):
        return np.add.reduceat(expit(windows[fold] @ weights + bias), starts[fold]) / counts[fold]

    artists = Counter(artist for artist, _, _ in samples[0])
    artist_balance = np.asarray([artists[artist] ** -.5 for artist, _, _ in samples[0]])
    odds = train.mean() / (1 - train.mean())
    best = None
    for positive_balance in (0, .5):
        for penalty in (.00005, .0002, .0008, .0032):
            for balance_artists in (False, True):
                sample_weights = np.where(train == 1, odds ** -positive_balance, 1.0)
                if balance_artists:
                    sample_weights *= artist_balance
                sample_weights /= sample_weights.sum()

                def objective(parameters):
                    coefficients = parameters[:-1]
                    logits = pooled @ coefficients + parameters[-1]
                    loss = sample_weights @ (np.logaddexp(0, logits) - logits * train)
                    error = sample_weights * (expit(logits) - train)
                    return (loss + penalty * (coefficients @ coefficients),
                            np.r_[pooled.T @ error + 2 * penalty * coefficients, error.sum()])

                model = minimize(objective, np.r_[np.zeros(pooled.shape[1]), np.log(odds)],
                                 jac=True, method="L-BFGS-B", options={"maxiter": 100})
                weights, bias = model.x[:-1], model.x[-1]
                estimate = predict(1, weights, bias)
                threshold = max(np.unique(estimate), key=lambda cutoff:
                                2 * ((estimate >= cutoff) & (validation == 1)).sum()
                                / ((estimate >= cutoff).sum() + validation.sum()))
                quality = metrics(estimate, validation, threshold)
                key = (quality["F1_at_validation_threshold"], quality["AP"])
                if best is None or key > best[0]:
                    best = (key, weights, bias, threshold, quality, positive_balance, penalty, balance_artists)

    _, weights, bias, threshold, validation_metrics, balance, penalty, independent = best
    test_metrics = metrics(predict(2, weights, bias), test, threshold)

    def qualifies(stats, auc, f1):
        return (stats["AUROC"] >= auc and stats["F1_at_validation_threshold"] >= f1
                and stats["AP"] > stats["positives"] / stats["samples"] + .04)

    accepted = qualifies(validation_metrics, .62, .24) and qualifies(test_metrics, .65, .22)
    result = {"label": label, "trainingTracks": len(train), "validationThreshold": float(threshold),
              "validation": validation_metrics, "test": test_metrics, "accepted": accepted,
              "architecture": f"linear, positive-class weight exponent {balance:g}, L2 {penalty:g}, "
                              f"inverse-sqrt artist balancing {independent}"}
    return result, {"weights": weights.tolist(), "bias": float(bias)} if accepted else None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vectors", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--metadata", type=Path)
    parser.add_argument("--cohorts", type=Path)
    parser.add_argument("--fma-cohorts", type=Path)
    parser.add_argument("--emotify-cohorts", type=Path)
    parser.add_argument("--listening-annotations", type=Path)
    parser.add_argument("--expert-benchmark", type=Path,
                        help="Directory with CLEAR *-clear-train.parquet and ExpertEval *-expert-test.parquet files")
    parser.add_argument("labels", nargs="+")
    args = parser.parse_args()
    vectors = {}
    for path in sorted(args.vectors.glob("*.npy")):
        rows = np.load(path, allow_pickle=False)
        if rows.ndim == 2 and rows.shape[1] == 1536 and len(rows) and np.isfinite(rows).all():
            vectors[track_id(path)] = rows.astype(np.float64)
    results, weights = [], {}
    fma = json.loads(args.fma_cohorts.read_text()) if args.fma_cohorts else None
    emotify = json.loads(args.emotify_cohorts.read_text()) if args.emotify_cohorts else None
    for label in args.labels:
        family, name = label.split("---", 1)
        if fma is not None and family == "genre":
            samples = recorded_samples(fma, vectors, name)
        elif emotify is not None and family == "mood/theme":
            samples = recorded_samples(emotify, vectors, name)
        elif args.expert_benchmark and args.metadata:
            samples = expert_samples(args.expert_benchmark, args.metadata, vectors, family, name)
        elif args.listening_annotations and label in ANNOTATED_LABELS:
            task, positive = ANNOTATED_LABELS[label]
            samples = listening_samples(args.listening_annotations, vectors, task, positive,
                                        stratify=task != "mood_sad")
        elif args.metadata and args.cohorts:
            cohorts = json.loads(args.cohorts.read_text())
            samples = uploader_samples(args.metadata, cohorts, vectors, family.replace("mood/theme", "moodtheme"), label)
        else:
            parser.error(f"Missing annotation source for {label}")
        metric, probe = fit(label, samples)
        results.append(metric)
        if probe:
            weights[label] = probe
        print(json.dumps(metric), flush=True)
    args.output.write_text(json.dumps({"probes": results, "weights": weights}, indent=2) + "\n")


if __name__ == "__main__":
    main()
