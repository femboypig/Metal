"""Fit reproducible compact probes on real, held-out MTG-Jamendo recordings."""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess

import numpy as np

REV = "259bf7803a3abc66473811d103d8e916940f1042"
BASE = f"https://huggingface.co/datasets/m-a-p/MTG/resolve/{REV}/"
TASKS = {"Genre": "genre", "Mood": "mood/theme", "Instrument": "instrument"}


def catalog(root):
    splits = defaultdict(dict)
    for group in TASKS:
        for split in ("train", "val", "test"):
            with (root / "metadata" / f"MTG{group}.{split}.jsonl").open() as rows:
                for row in map(json.loads, rows):
                    path = row["audio_path"].removeprefix("data/MTG/")
                    splits[path][group] = (split, set(row["label"]), row["duration"])
    return splits


def choose(records, split, cap, seed):
    rng = np.random.default_rng(seed)
    groups = []
    for name in TASKS:
        candidates = []
        for path, annotations in records.items():
            if name not in annotations or any(x[0] != split for x in annotations.values()):
                continue
            _, labels, duration = annotations[name]
            if duration > 30:
                candidates.append((path, labels, duration))
        count = Counter(tag for _, labels, _ in candidates for tag in labels)
        weights = np.array([sum(max(25, count[tag]) ** -.67 for tag in labels) for _, labels, _ in candidates])
        take = rng.choice(len(candidates), size=min(cap, len(candidates)), replace=False, p=weights / weights.sum())
        groups.extend(candidates[i][0] for i in take)
    return list(dict.fromkeys(groups))


def metrics(scores, labels, threshold=.5):
    order = np.argsort(-scores)
    hits = labels[order]
    count = int(hits.sum())
    if count == 0 or count == len(hits):
        return None
    ranks = np.arange(1, len(hits) + 1)
    ap = float((np.cumsum(hits) / ranks * hits).sum() / count)
    negatives_after = np.cumsum((1 - hits)[::-1])[::-1]
    auc = float((negatives_after * hits).sum() / (count * (len(hits) - count)))
    tp = int(((scores >= .5) & (labels == 1)).sum())
    f1 = 2 * tp / (count + int((scores >= .5).sum()))
    decisions = scores >= threshold
    threshold_f1 = 2 * int((decisions & (labels == 1)).sum()) / (count + int(decisions.sum()))
    return {"AP": ap, "AUROC": auc, "F1_at_half": f1, "F1_at_validation_threshold": threshold_f1,
            "positives": count, "samples": len(hits)}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("root", type=Path)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--train-per-task", type=int, default=180)
    parser.add_argument("--evaluation-per-task", type=int, default=90)
    parser.add_argument("--vectors-only", action="store_true")
    parser.add_argument("--emotion-head", type=Path)
    args = parser.parse_args()
    import coremltools as ct
    import torch
    from convert_mert import load_encoder
    root = args.root
    records = catalog(root)
    splits = {split: choose(records, split, cap, 700 + i)
              for i, (split, cap) in enumerate([("train", args.train_per_task), ("val", args.evaluation_per_task), ("test", args.evaluation_per_task)])}
    print({k: len(v) for k, v in splits.items()}, flush=True)
    torch.manual_seed(71)
    torch.set_num_threads(4)
    encoder = None if args.vectors_only else load_encoder(args.checkpoint)
    (root / "clips").mkdir(exist_ok=True)
    (root / "vectors").mkdir(exist_ok=True)

    def fetch(path):
        name = path.split("/")[-1]
        target = root / "clips" / name
        cache = root / "vectors" / (name + ".npy")
        if cache.exists():
            return path, cache, None
        if args.vectors_only:
            return path, cache, None
        if not target.exists():
            temporary = target.with_suffix(".partial")
            result = subprocess.run(["curl", "-fsSL", "--retry", "1", "--max-time", "90",
                                     "--range", "0-419999", BASE + path + "?download=true&clip=1", "-o", temporary], capture_output=True)
            if result.returncode:
                return path, cache, None
            temporary.rename(target)
        chunks = []
        for start in (1.5, 5.0):
            pcm = subprocess.run(["ffmpeg", "-v", "error", "-ss", str(start), "-i",
                                  target, "-t", "3", "-ac", "1", "-ar", "24000", "-f", "f32le", "-"],
                                 capture_output=True).stdout
            wave = np.frombuffer(pcm, dtype="<f4").astype(np.float64)
            if len(wave) == 72_000 and wave.std() > .0001:
                chunks.append(((wave - wave.mean()) / np.sqrt(wave.var() + 1e-7)).astype(np.float32))
        return path, cache, chunks

    features = {}
    paths = sum(splits.values(), [])
    with ThreadPoolExecutor(max_workers=36) as ex, torch.inference_mode():
        for i, (path, cache, chunks) in enumerate(ex.map(fetch, paths)):
            if cache.exists():
                features[path] = np.load(cache)
            elif chunks:
                x = encoder(torch.from_numpy(np.stack(chunks))).numpy()
                x = x.reshape(-1, 2, 768)
                x /= np.maximum(1e-9, np.linalg.norm(x, axis=-1, keepdims=True))
                x = x.reshape(-1, 1536) / np.sqrt(2)
                features[path] = x.astype(np.float32)
                np.save(cache, features[path])
            if i % 25 == 0:
                print("audio", i, "of", len(paths), "usable", len(features), flush=True)

    weights, biases, labels, report = [], [], [], []
    for group in TASKS:
        def data(split):
            usable = [p for p in splits[split] if p in features and group in records[p]]
            return [features[p] for p in usable], [records[p][group][1] for p in usable]

        train, train_labels = data("train")
        val, val_labels = data("val")
        test, test_labels = data("test")
        for tag in sorted(set().union(*train_labels)):
            y = [tag in tags for tags in train_labels]
            yval = np.array([tag in tags for tags in val_labels], dtype=int)
            ytest = np.array([tag in tags for tags in test_labels], dtype=int)
            if sum(y) < 12 or yval.sum() < 4 or ytest.sum() < 3:
                continue
            x = torch.from_numpy(np.concatenate(train))
            target = torch.tensor(np.repeat(y, [len(a) for a in train]), dtype=torch.float32)
            head = torch.nn.Linear(1536, 1)
            opt = torch.optim.LBFGS(head.parameters(), max_iter=45, line_search_fn="strong_wolfe")
            def objective():
                opt.zero_grad()
                logits = head(x).flatten()
                loss = torch.nn.functional.binary_cross_entropy_with_logits(logits, target)
                loss += .0007 * head.weight.square().sum()
                loss.backward()
                return loss
            opt.step(objective)
            def predict(segments):
                with torch.no_grad():
                    return np.array([head(torch.from_numpy(a)).sigmoid().mean().item() for a in segments])
            val_scores = predict(val)
            threshold = max(np.quantile(val_scores, np.linspace(.4, .96, 29)),
                            key=lambda t: metrics(val_scores, yval, t)["F1_at_validation_threshold"])
            valid = metrics(val_scores, yval, threshold)
            if not valid or valid["AP"] < max(.16, 1.25 * float(yval.mean())) or valid["AUROC"] < .60:
                continue
            labels.append(tag)
            weights.append(head.weight.detach()[0])
            biases.append(head.bias.detach()[0])
            report.append({"label": tag, "validation": valid, "test": metrics(predict(test), ytest, threshold),
                           "validationThreshold": float(threshold)})
    if not labels:
        raise ValueError("No tags passed the validation criteria")
    head = torch.nn.Sequential(torch.nn.Linear(1536, len(labels)), torch.nn.Sigmoid()).eval()
    with torch.no_grad():
        head[0].weight.copy_(torch.stack(weights))
        head[0].bias.copy_(torch.stack(biases))
    output_names = ["scores"]
    emotion = None
    export = head
    if args.emotion_head:
        data = np.load(args.emotion_head)
        emotion = json.loads(str(data["metadata"]))
        names = [item["label"] for item in emotion["metrics"]]
        regressor = torch.nn.Linear(1536, len(names)).eval()
        with torch.no_grad():
            regressor.weight.copy_(torch.from_numpy(data["weights"]))
            regressor.bias.copy_(torch.from_numpy(data["biases"]))

        class Probes(torch.nn.Module):
            def __init__(self):
                super().__init__()
                self.tags, self.emotion = head, regressor

            def forward(self, embedding):
                return self.tags(embedding), self.emotion(embedding).clamp(-1, 1)

        export = Probes().eval()
        output_names.append("emotion")
    sample = torch.from_numpy(next(iter(features.values()))[:1])
    model = ct.convert(torch.jit.trace(export, sample),
        inputs=[ct.TensorType(name="embedding", shape=(1, 1536), dtype=np.float32)],
        outputs=[ct.TensorType(name=name, dtype=np.float32) for name in output_names],
        minimum_deployment_target=ct.target.iOS16, compute_precision=ct.precision.FLOAT16, skip_model_load=True)
    model.license = "Noncommercial. MERT CC BY-NC 4.0 and MTG-Jamendo annotations CC BY-NC-SA 4.0."
    model.save(str(args.output / "MusicTags.mlpackage"))
    with torch.no_grad():
        fixture = {"embedding": sample.flatten().tolist(), "scores": head(sample).flatten().tolist()}
        if emotion:
            fixture["emotion"] = export(sample)[1].flatten().tolist()
    manifest = dict(revision="mtg-merp-mert-probes-2", dataset=BASE, labels=labels, metrics=report,
                    emotion=emotion, trackCounts={k: sum(p in features for p in v) for k, v in splits.items()})
    (args.output / "MusicTags.json").write_text(json.dumps(manifest, indent=2) + "\n")
    Path("Tests/MusicTagsReference.json").write_text(json.dumps(fixture) + "\n")
    print("Exported", len(labels), "validated tags", flush=True)


if __name__ == "__main__":
    main()
