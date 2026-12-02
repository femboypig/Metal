"""Fit reproducible compact probes on real, held-out MTG-Jamendo recordings."""
import argparse
from collections import Counter, defaultdict
import csv
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess

import numpy as np

REV = "259bf7803a3abc66473811d103d8e916940f1042"
BASE = f"https://huggingface.co/datasets/m-a-p/MTG/resolve/{REV}/"
JAMENDO_REV = "cafd8e20c265ed84f1e61f1c875327971f43a62f"
ARTISTS_URL = f"https://raw.githubusercontent.com/MTG/mtg-jamendo-dataset/{JAMENDO_REV}/data/raw_30s_cleantags_50artists.tsv"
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


def verify_artist_splits(root, records):
    manifest = root / "metadata" / "jamendo-artists.tsv"
    if not manifest.exists():
        subprocess.run(["curl", "-fsSL", "--retry", "2", ARTISTS_URL, "-o", manifest], check=True)
    with manifest.open() as rows:
        id_to_artist = {str(int(row["TRACK_ID"].split("_")[1])): row["ARTIST_ID"]
                        for row in csv.DictReader(rows, delimiter="\t")}
    artists, assigned = {}, {}
    for path, tasks in records.items():
        track = Path(path).name.split(".")[0]
        artist = id_to_artist[track]
        artists[path] = artist
        for split, _, _ in tasks.values():
            if assigned.setdefault(artist, split) != split:
                raise ValueError(f"Jamendo artist appears in more than one split: {artist}")
    return artists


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
    # Take cumulative points at score boundaries so ties cannot inflate AP or AUROC.
    ends = np.r_[np.flatnonzero(np.diff(scores[order])), len(hits)-1]
    positives = np.cumsum(hits)[ends]
    precision = positives / (ends + 1)
    recall = positives / count
    fpr = (ends + 1 - positives) / (len(hits) - count)
    ap = float(np.dot(precision, np.diff(np.r_[0, recall])))
    recall_edges = np.r_[0, recall]
    auc = float(np.dot(np.diff(np.r_[0, fpr]), (recall_edges[1:] + recall_edges[:-1]) / 2))
    tp = int(((scores >= .5) & (labels == 1)).sum())
    f1 = 2 * tp / (count + int((scores >= .5).sum()))
    decisions = scores >= threshold
    threshold_f1 = 2 * int((decisions & (labels == 1)).sum()) / (count + int(decisions.sum()))
    return {"AP": ap, "AUROC": auc, "F1_at_half": f1, "F1_at_validation_threshold": threshold_f1,
            "positives": count, "samples": len(hits), "Brier": float(np.mean((scores-labels)**2))}


def read_linear_baseline(directory):
    from coremltools.libmilstoragepython import _BlobStorageReader
    from coremltools.models.utils import load_spec
    manifest = json.loads((directory / "MusicTags.json").read_text())
    package = directory / "MusicTags.mlpackage"
    model = load_spec(str(package))
    reader = _BlobStorageReader(str(package / "Data/com.apple.CoreML/weights/weight.bin"))
    weight = bias = None
    for block in model.mlProgram.functions["main"].block_specializations.values():
        for operation in block.operations:
            value = operation.attributes.get("val")
            if operation.type != "const" or not value or value.WhichOneof("value") != "blobFileValue":
                continue
            shape = tuple(d.constant.size for d in value.type.tensorType.dimensions)
            name = operation.outputs[0].name
            if name == "tags_0_weight_to_fp16" and shape == (len(manifest["labels"]), 1536):
                weight = reader.read_fp16_data(value.blobFileValue.offset).view(np.float16).reshape(shape).astype(np.float32)
            elif name == "tags_0_bias_to_fp16" and shape == (len(manifest["labels"]),):
                bias = reader.read_fp16_data(value.blobFileValue.offset).view(np.float16).astype(np.float32)
    if weight is None or bias is None:
        raise ValueError("Baseline must be the shipped joint linear probe (mtg-merp-mert-probes-2)")
    thresholds = {row["label"]: row.get("validationThreshold", .5) for row in manifest["metrics"]}
    return {label: (weight[i], bias[i], thresholds[label]) for i, label in enumerate(manifest["labels"])}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("root", type=Path)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--train-per-task", type=int, default=180)
    parser.add_argument("--evaluation-per-task", type=int, default=90)
    parser.add_argument("--test-per-task", type=int)
    parser.add_argument("--vectors-only", action="store_true")
    parser.add_argument("--emotion-head", type=Path)
    parser.add_argument("--compare-mlp", action="store_true")
    parser.add_argument("--baseline", type=Path, help="directory containing the previous joint linear probe and manifest")
    parser.add_argument("--preserve-baseline", action="store_true")
    parser.add_argument("--manifest-revision", default="mtg-merp-mert-probes-3")
    args = parser.parse_args()
    import coremltools as ct
    import torch
    if not args.vectors_only:
        from convert_mert import load_encoder
    root = args.root
    records = catalog(root)
    artists = verify_artist_splits(root, records)
    splits = {split: choose(records, split, cap, 700 + i)
              for i, (split, cap) in enumerate([("train", args.train_per_task), ("val", args.evaluation_per_task), ("test", args.test_per_task or args.evaluation_per_task)])}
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

    probes, labels, report = [], [], []
    baseline = read_linear_baseline(args.baseline) if args.baseline else {}
    if args.preserve_baseline and not baseline:
        raise ValueError("--preserve-baseline requires --baseline")
    prior_report = {}
    if args.preserve_baseline:
        previous_manifest = json.loads((args.baseline / "MusicTags.json").read_text())
        prior_report = {row["label"]: row for row in previous_manifest["metrics"]}
    validation_artists = sorted({artists[path] for path in splits["val"]})
    shuffled_artists = np.random.default_rng(621).permutation(validation_artists)
    calibration_artists = set(shuffled_artists[::3])

    def dataset(group, split):
        usable = [p for p in splits[split] if p in features and group in records[p]]
        tracks = [features[p] for p in usable]
        counts = np.array([len(track) for track in tracks])
        return (torch.from_numpy(np.concatenate(tracks)), counts,
                [records[p][group][1] for p in usable], usable)

    def predict(model, data, logits=False):
        x, counts, _, _ = data
        with torch.no_grad():
            values = model(x).flatten()
            if not logits:
                values = values.sigmoid()
            values = values.numpy()
        return np.add.reduceat(values, np.r_[0, np.cumsum(counts)[:-1]]) / counts

    def fit(train, y, hidden):
        x, counts, _, _ = train
        target = torch.tensor(np.repeat(y, counts), dtype=torch.float32)
        weight = torch.tensor(np.repeat(1 / counts, counts), dtype=torch.float32)
        model = (torch.nn.Sequential(torch.nn.Linear(1536, hidden), torch.nn.Tanh(), torch.nn.Linear(hidden, 1))
                 if hidden else torch.nn.Linear(1536, 1))
        optimizer = torch.optim.LBFGS(model.parameters(), max_iter=55, line_search_fn="strong_wolfe")
        def objective():
            optimizer.zero_grad()
            logits = model(x).flatten()
            loss = torch.nn.functional.binary_cross_entropy_with_logits(logits, target, weight=weight, reduction="sum")
            loss = loss / len(y) + .0007 * sum(p.square().sum() for n, p in model.named_parameters() if n.endswith("weight"))
            loss.backward()
            return loss
        optimizer.step(objective)
        return model.eval()

    for group in TASKS:
        train, val, test = [dataset(group, split) for split in ("train", "val", "test")]
        calibrate = np.array([artists[path] in calibration_artists for path in val[3]])
        select = ~calibrate
        for tag in sorted(set().union(*train[2])):
            y, yval, ytest = [np.array([tag in tags for tags in data[2]], dtype=int) for data in (train, val, test)]
            if args.preserve_baseline and tag in baseline:
                w, b, threshold = baseline[tag]
                model = torch.nn.Linear(1536, 1).eval()
                with torch.no_grad():
                    model.weight[0].copy_(torch.from_numpy(w))
                    model.bias.fill_(float(b))
                inherited = dict(prior_report[tag])
                inherited["test"] = metrics(predict(model, test), ytest, threshold)
                inherited["architecture"] = "existing linear"
                inherited["originalRevision"] = previous_manifest["revision"]
                probes.append(model)
                labels.append(tag)
                report.append(inherited)
                continue
            if y.sum() < 12 or yval[select].sum() < 4 or yval[calibrate].sum() < 3:
                continue
            if any(np.unique(yval[mask]).size < 2 for mask in (calibrate, select)):
                continue
            choices = []
            for hidden in (0, 12) if args.compare_mlp else (0,):
                model = fit(train, y, hidden)
                scores = predict(model, val)
                score = metrics(scores[select], yval[select])
                if score:
                    choices.append((model, hidden, score))
            if not choices:
                continue
            model, width, selection = max(choices, key=lambda x: x[2]["AP"] - (0.01 if x[1] else 0))
            if selection["AP"] < max(.16, 1.25 * float(yval[select].mean())) or selection["AUROC"] < .60:
                continue
            # Fit calibration with artists disjoint from both probe training and architecture selection.
            logits = torch.tensor(predict(model, val, logits=True)[calibrate], dtype=torch.float32)
            target = torch.tensor(yval[calibrate], dtype=torch.float32)
            log_scale = torch.nn.Parameter(torch.zeros(()))
            intercept = torch.nn.Parameter(torch.zeros(()))
            optimizer = torch.optim.LBFGS([log_scale, intercept], max_iter=30, line_search_fn="strong_wolfe")
            def calibration_objective():
                optimizer.zero_grad()
                loss = torch.nn.functional.binary_cross_entropy_with_logits(logits * log_scale.exp() + intercept, target)
                loss += .005 * (log_scale.square() + intercept.square())
                loss.backward()
                return loss
            optimizer.step(calibration_objective)
            last = model[-1] if width else model
            with torch.no_grad():
                last.weight.mul_(log_scale.exp())
                last.bias.mul_(log_scale.exp()).add_(intercept)
            cal_scores = predict(model, val)[calibrate]
            threshold = max(np.quantile(cal_scores, np.linspace(.05, .99, 60)),
                            key=lambda t: metrics(cal_scores, yval[calibrate], t)["F1_at_validation_threshold"])
            calibration = metrics(cal_scores, yval[calibrate], threshold)
            heldout = metrics(predict(model, test), ytest, threshold)
            if args.preserve_baseline:
                prevalence = float(yval[calibrate].mean())
                if (selection["AUROC"] < .62 or calibration["F1_at_validation_threshold"] < .25
                    or calibration["AP"] < max(.12, min(1.25 * prevalence, prevalence + .07))):
                    continue
                if heldout is None or ytest.sum() < 8 or heldout["AUROC"] < .65 or (
                    heldout["AP"] < float(ytest.mean()) + .025 or heldout["F1_at_validation_threshold"] < .20):
                    continue
            prior = None
            if tag in baseline:
                w, b, prior_threshold = baseline[tag]
                sample_scores = 1 / (1 + np.exp(-np.clip(test[0].numpy() @ w + b, -20, 20)))
                scores = np.add.reduceat(sample_scores, np.r_[0, np.cumsum(test[1])[:-1]]) / test[1]
                prior = metrics(scores, ytest, prior_threshold)
            labels.append(tag)
            probes.append(model)
            report.append({"label": tag, "validation": selection, "architecture": "mlp-12" if width else "linear",
                           "architecturesCompared": {("mlp-12" if w else "linear"): result
                                                      for _, w, result in choices},
                           "calibration": calibration,
                           "test": heldout, "previousProbeOnSameTest": prior,
                           "validationThreshold": float(threshold)})
    if not labels:
        raise ValueError("No tags passed the selection criteria")

    class Classifier(torch.nn.Module):
        def __init__(self):
            super().__init__()
            self.probes = torch.nn.ModuleList(probes)

        def forward(self, embedding):
            return torch.cat([probe(embedding) for probe in self.probes], dim=1).sigmoid()

    head = Classifier().eval()
    output_names = ["scores"]
    emotion = None
    export = head
    if args.emotion_head:
        data = np.load(args.emotion_head)
        emotion = json.loads(str(data["metadata"]))
        names = [item["label"] for item in emotion["metrics"]]
        if "weights" in data:
            regressor = torch.nn.Linear(1536, len(names)).eval()
            with torch.no_grad():
                regressor.weight.copy_(torch.from_numpy(data["weights"]))
                regressor.bias.copy_(torch.from_numpy(data["biases"]))
        else:
            class Regressors(torch.nn.Module):
                def __init__(self):
                    super().__init__()
                    self.heads = torch.nn.ModuleList()
                    for index in range(len(names)):
                        layers = []
                        for layer in range(2):
                            key = f"weights_{index}_{layer}"
                            if key not in data:
                                break
                            weights = torch.from_numpy(data[key])
                            bias = torch.from_numpy(data[f"biases_{index}_{layer}"])
                            linear = torch.nn.Linear(weights.shape[1], weights.shape[0])
                            with torch.no_grad():
                                linear.weight.copy_(weights)
                                linear.bias.copy_(bias)
                            if layers:
                                layers.append(torch.nn.Tanh())
                            layers.append(linear)
                        if not layers:
                            raise ValueError(f"Missing weights for {names[index]}")
                        self.heads.append(torch.nn.Sequential(*layers))

                def forward(self, embedding):
                    return torch.cat([head(embedding) for head in self.heads], dim=1)

            regressor = Regressors().eval()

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
    manifest = dict(revision=args.manifest_revision, dataset=BASE, labels=labels, metrics=report,
                    artistMapping=ARTISTS_URL,
                    splitPolicy=("Recording and artist disjoint; stratified excerpt sampling. "
                                 "New labels require a held-out release gate, so selection-adjusted results "
                                 "still need an external corpus." if args.preserve_baseline else
                                 "Recording and artist disjoint; stratified excerpt sampling"),
                    artistCounts={k: len({artists[p] for p in v if p in features}) for k, v in splits.items()},
                    emotion=emotion, trackCounts={k: sum(p in features for p in v) for k, v in splits.items()})
    (args.output / "MusicTags.json").write_text(json.dumps(manifest, indent=2) + "\n")
    (args.output / "MusicTagsReference.json").write_text(json.dumps(fixture) + "\n")
    print("Exported", len(labels), "validated tags", flush=True)


if __name__ == "__main__":
    main()
