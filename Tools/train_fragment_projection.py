"""Fit a compact local search projection and measure nearest-neighbor recall."""
import argparse
from pathlib import Path
import json

import numpy as np
from sklearn.utils.extmath import randomized_svd

from train_music_tags import catalog, verify_artist_splits

DIMENSIONS, ORIGINAL = 256, 1536


def ranked(similarities, k):
    return np.argpartition(-similarities, k - 1, axis=1)[:, :k]


def compact(vectors):
    norms = np.linalg.norm(vectors, axis=1, keepdims=True)
    vectors = np.round(127 * vectors / np.maximum(1e-8, norms)).astype(np.int8).astype(np.float32)
    return vectors / np.maximum(1e-8, np.linalg.norm(vectors, axis=1, keepdims=True))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("corpus", type=Path)
    parser.add_argument("weights", type=Path)
    parser.add_argument("report", type=Path)
    args = parser.parse_args()
    manifests = catalog(args.corpus)
    verify_artist_splits(args.corpus, manifests)
    files = {Path(path).name: {annotations[0] for annotations in groups.values()}
             for path, groups in manifests.items()}
    train, test, ids = [], [], []
    for path in sorted((args.corpus / "vectors").glob("*.npy")):
        split = files.get(path.name.removesuffix(".npy"))
        if split not in ({"train"}, {"test"}):
            continue
        x = np.load(path)
        if x.ndim != 2 or x.shape[1] != ORIGINAL or not np.isfinite(x).all():
            continue
        if split == {"train"}:
            train.append(x)
        else:
            test.append(x)
            ids.extend([path.stem] * len(x))
    x, y, ids = np.concatenate(train), np.concatenate(test), np.asarray(ids)
    if len(x) < 500 or len(y) < 350:
        raise ValueError("Need complete artist-disjoint train and test embeddings")
    _, _, projection = randomized_svd(x, n_components=DIMENSIONS, n_iter=5, random_state=39)
    fp16 = projection.astype("<f2")
    reference = y @ y.T
    group = ids[:, None] == ids[None, :]
    reference[group] = -np.inf
    target = ranked(reference, 10)
    compressed = compact(y @ fp16.astype(np.float32).T)
    scores = compressed @ compressed.T
    differences = np.abs(scores[~group] - reference[~group])
    scores[group] = -np.inf
    retrieved = ranked(scores, 10)
    recall = float(np.mean([len(set(a) & set(b)) / 10 for a, b in zip(target, retrieved)]))
    if recall < .85:
        raise ValueError(f"Fragment projection recall fell below .85: {recall}")
    args.weights.write_bytes(fp16.tobytes(order="C"))
    data = dict(revision="mert-l6l12-mtg-fragment-svd-int8-v1", dimensions=DIMENSIONS,
                sourceDimensions=ORIGINAL, trainWindows=len(x), trainRecordings=len(train), testWindows=len(y),
                testRecordings=len(test), recallAt10=recall, cosineMAE=float(differences.mean()),
                procedure="MTG-Jamendo artist-disjoint split; exact raw MERT cosine neighbors excluding the query recording",
                weights="Row-major little-endian FP16; individual search vectors quantized to signed INT8")
    args.report.write_text(json.dumps(data, indent=2) + "\n")
    print(json.dumps(data, indent=2))


if __name__ == "__main__":
    main()
