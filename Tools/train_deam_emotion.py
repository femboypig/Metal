"""Compare valence/arousal probes on unseen DEAM recordings using shipped MERT embeddings."""
import argparse
import json
from pathlib import Path

import numpy as np
from sklearn.linear_model import Ridge
from sklearn.model_selection import GroupShuffleSplit
from sklearn.neural_network import MLPRegressor

TARGETS = ("valence", "arousal")
SOURCE = "https://cvml.unige.ch/databases/DEAM/"


def metrics(expected, predicted):
    expected, predicted = np.asarray(expected), np.asarray(predicted)
    x = expected.flatten()
    y = predicted.flatten()
    variance = x.var() + y.var() + (x.mean() - y.mean()) ** 2
    correlation = np.corrcoef(x, y)[0, 1] if x.std() > 0 and y.std() > 0 else 0.0
    covariance = ((x - x.mean()) * (y - y.mean())).mean()
    return dict(mae=float(np.mean(abs(x - y))), concordance=float(2 * covariance / max(1e-9, variance)),
                pearson=float(correlation))


def inspect(expected, predicted):
    predicted = np.clip(predicted, -1, 1)
    return dict(window=metrics(expected, predicted),
        recording=metrics(expected.mean(axis=1), predicted.mean(axis=1)),
        withinRecording=metrics(expected - expected.mean(axis=1, keepdims=True),
                                predicted - predicted.mean(axis=1, keepdims=True)))


def main():
    cli = argparse.ArgumentParser()
    cli.add_argument("extracted", type=Path)
    cli.add_argument("output", type=Path)
    cli.add_argument("--baseline", type=Path, required=True, help="previous MERP weights")
    args = cli.parse_args()
    data = json.loads((args.extracted / "targets.json").read_text())
    sources, labels, groups, artist_known = [], [], [], []
    for row in data["recordings"]:
        filename = args.extracted / "vectors-raw" / f"{row['id']}.mp3.f32"
        if not filename.is_file():
            continue
        vector = np.fromfile(filename, dtype="<f4")
        if vector.size != 1536 * len(data["starts"]) or not np.isfinite(vector).all():
            continue
        sources.append(vector.reshape(-1, 1536))
        labels.append(row["windows"])
        groups.append("artist:" + row["artist"] if "artist" in row else "recording:" + row["sha256"])
        artist_known.append("artist" in row)
    x, y, groups = np.stack(sources), np.array(labels), np.array(groups)
    if len(x) < 1000:
        raise ValueError("Need at least a thousand fully aligned recordings for comparison")
    development, test = next(GroupShuffleSplit(n_splits=1, test_size=.2, random_state=739).split(x, groups=groups))
    train, valid = next(GroupShuffleSplit(n_splits=1, test_size=.25, random_state=613).split(x[development], groups=groups[development]))
    train, valid = development[train], development[valid]
    assert not any(set(groups[a]) & set(groups[b]) for a, b in [(train, valid), (train, test), (valid, test)])
    windows = x.shape[1]
    old = np.load(args.baseline)
    old_names = [m["label"].split("---")[-1] for m in json.loads(str(old["metadata"]))["metrics"]]
    parameters, report = {}, []
    for axis, name in enumerate(TARGETS):
        ye = y[test, :, axis]
        typical = np.full_like(ye, y[development, :, axis].mean())
        old_axis = old_names.index(name)
        baseline = x[test] @ old["weights"][old_axis] + old["biases"][old_axis]
        alternatives = []
        constructors = [(f"ridge-{alpha}", lambda a=alpha: Ridge(alpha=a)) for alpha in (.03, .2, 1, 3, 10)]
        constructors += [(f"mlp-{hidden}", lambda h=hidden: MLPRegressor(
            hidden_layer_sizes=(h,), activation="tanh", alpha=.03, max_iter=400,
            learning_rate_init=.002, random_state=364, early_stopping=False)) for hidden in (12, 32)]
        for tag, constructor in constructors:
            model = constructor()
            model.fit(x[train].reshape(-1, 1536), y[train, :, axis].flatten())
            scores = model.predict(x[valid].reshape(-1, 1536)).reshape(-1, windows)
            validation = inspect(y[valid, :, axis], scores)
            alternatives.append((tag, constructor, validation))
        tag, constructor, _ = min(alternatives, key=lambda row: row[2]["window"]["mae"]
                                  + (0.002 if row[0].startswith("mlp") else 0))
        model = constructor().fit(x[development].reshape(-1, 1536), y[development, :, axis].flatten())
        projected = model.predict(x[test].reshape(-1, 1536)).reshape(-1, windows)
        base_report, old_report, outcome = [inspect(ye, scores) for scores in (typical, baseline, projected)]
        row = dict(label="mood/theme---" + name, architecture=tag, validationArchitectures={
                m: result for m, _, result in alternatives},
            holdout=outcome, merpBaseline=old_report, meanBaseline=base_report,
            mae=outcome["window"]["mae"], baselineMAE=base_report["window"]["mae"],
            concordance=outcome["window"]["concordance"],
            improvement=1 - outcome["window"]["mae"] / base_report["window"]["mae"])
        print(json.dumps(row, indent=2))
        if row["improvement"] < .1 or row["concordance"] < .25 or row["mae"] >= old_report["window"]["mae"]:
            raise ValueError(f"DEAM {name} did not improve over the appropriate baselines")
        report.append(row)
        coefs = model.coefs_ if tag.startswith("mlp") else [model.coef_[:, None]]
        intercepts = model.intercepts_ if tag.startswith("mlp") else [np.atleast_1d(model.intercept_)]
        for layer, (matrix, bias) in enumerate(zip(coefs, intercepts)):
            parameters[f"weights_{axis}_{layer}"] = np.asarray(matrix.T, dtype=np.float32)
            parameters[f"biases_{axis}_{layer}"] = np.asarray(bias, dtype=np.float32)
    metadata = dict(dataset=SOURCE, revision="deam-mediaeval-dataset-v1", tracks=len(x),
        evaluation="Exact recording duplicates removed; split by known artist or by recording if artist tags unavailable",
        source="Mean human ratings over 3 s, aligned to the shipped two-layer Core ML MERT representation",
        splitCounts=dict(train=len(train), validation=len(valid), test=len(test)),
        artistMetadataCount=sum(artist_known), windowsPerRecording=windows, metrics=report)
    np.savez(args.output, metadata=json.dumps(metadata), **parameters)


if __name__ == "__main__":
    main()
