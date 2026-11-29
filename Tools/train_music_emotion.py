import argparse
import json
from collections import defaultdict
from pathlib import Path
import subprocess
import numpy as np
import pyarrow.parquet as pq
import torch
from convert_mert import load_encoder

parser = argparse.ArgumentParser(description="Fit experimental valence/arousal regressors on MERP")
parser.add_argument("root", type=Path, help="directory containing MERP annotations and the audio excerpts")
parser.add_argument("snapshot", type=Path, help="pinned MERT checkpoint")
parser.add_argument("output", type=Path, help="regression weights and validation metrics")
args = parser.parse_args()
root = args.root
labels = defaultdict(lambda: defaultdict(list))
for row in pq.read_table(root / 'annotations.parquet').to_pylist():
    if row['song_id'].startswith('deam_'):
        continue
    for key in ('valence', 'arousal'):
        values = row[key]
        if len(values) >= 100:
            labels[row['song_id']][key].append(np.mean(values[70:100]))
vectors, targets, ids = [], [], []
encoder = None
with torch.inference_mode():
    for id, target in sorted(labels.items()):
        sample = root / (id + '.wav')
        if not sample.exists() or any(len(target[k]) < 6 for k in ('valence', 'arousal')):
            continue
        cache = root / (id + '.npy')
        if cache.exists():
            output = np.load(cache)
        else:
            pcm = subprocess.run(['ffmpeg','-v','quiet','-ss','7','-i',sample,'-t','3','-ac','1','-ar','24000','-f','f32le','-'],capture_output=True).stdout
            x = np.frombuffer(pcm,dtype='<f4').astype(np.float64)
            if len(x)!=72000 or x.std()<1e-6:
                continue
            if encoder is None:
                encoder = load_encoder(args.snapshot)
            x = torch.tensor(((x-x.mean())/np.sqrt(x.var()+1e-7)).astype(np.float32))[None,:]
            output = encoder(x).numpy().reshape(2,768)
            output /= np.linalg.norm(output,axis=-1,keepdims=True)
            output = output.flatten()/np.sqrt(2)
            np.save(cache,output)
        vectors.append(output)
        targets.append([np.median(target[k]) for k in ('valence','arousal')])
        ids.append(id)
        if len(ids)%10==0:
            print('embedded',len(ids),flush=True)
X,y=np.stack(vectors),np.asarray(targets)
print('tracks',len(X),'SD',y.std(axis=0),flush=True)
if len(X)<40:
    raise ValueError('not enough data')
def regress(train, column, penalty):
    features = X[train]
    targets = y[train, column]
    mean_x, mean_y = features.mean(axis=0), targets.mean()
    centered = features - mean_x
    coeff = centered.T @ np.linalg.solve(centered @ centered.T + penalty * np.eye(len(train)),
                                         targets - mean_y)
    return coeff, mean_y - mean_x @ coeff

def choose(train, column):
    folds = np.array_split(np.random.default_rng(448).permutation(train), 4)
    best = (float("inf"), 1.0)
    for penalty in (0.03, 0.2, 1.0, 3.0):
        errors = []
        for valid in folds:
            weights, bias = regress(np.setdiff1d(train, valid), column, penalty)
            errors.extend(np.abs(np.clip(X[valid] @ weights + bias, -1, 1) - y[valid, column]))
        best = min(best, (np.mean(errors), penalty))
    return best[1]

indices = np.arange(len(X))
folds = np.array_split(np.random.default_rng(317).permutation(indices), 5)
weights, biases, descriptors = [], [], []
for column, name in enumerate(("valence", "arousal")):
    predicted, baseline = np.zeros(len(X)), np.zeros(len(X))
    chosen = []
    for test in folds:
        train = np.setdiff1d(indices, test)
        penalty = choose(train, column)
        chosen.append(penalty)
        w, b = regress(train, column, penalty)
        predicted[test] = np.clip(X[test] @ w + b, -1, 1)
        baseline[test] = y[train, column].mean()
    expected = y[:, column]
    mae = float(np.mean(np.abs(predicted - expected)))
    mean_mae = float(np.mean(np.abs(baseline - expected)))
    improvement = 1 - mae / max(.001, mean_mae)
    ccc = float(2 * np.cov(predicted, expected, ddof=0)[0,1] /
                (predicted.var() + expected.var() + (predicted.mean() - expected.mean()) ** 2))
    print(name, mae, mean_mae, improvement, ccc, chosen, flush=True)
    if improvement < .10 or ccc < .2:
        continue
    w, b = regress(indices, column, choose(indices, column))
    weights.append(w)
    biases.append(b)
    descriptors.append(dict(label="mood/theme---" + name, mae=mae, baselineMAE=mean_mae,
                            improvement=improvement, concordance=ccc))
if not descriptors:
    raise ValueError("No regression outputs improved over the mean predictor")
metadata = dict(dataset="https://huggingface.co/datasets/amaai-lab/MERP",
                revision="04d90b60d92f079f2e25759e48f233094f7af84a", tracks=len(X),
                evaluation="Nested five-fold validation by recording, one aligned window per recording",
                source="7-10 s annotation medians; DEAM anchor recordings excluded",
                metrics=descriptors)
np.savez(args.output, weights=np.stack(weights).astype(np.float32),
         biases=np.array(biases, dtype=np.float32), metadata=json.dumps(metadata))
