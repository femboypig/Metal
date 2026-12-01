"""Evaluate audio-source activations on the labelled OpenMIC-2018 test split."""
import argparse
import json
from pathlib import Path
import subprocess
import numpy as np
import pyarrow.parquet as pq
import torch
from convert_yamnet import Yamnet

VOCAB = ["accordion", "banjo", "bass", "cello", "clarinet", "cymbals", "drums", "flute", "guitar",
         "mallet_percussion", "mandolin", "organ", "piano", "saxophone", "synthesizer", "trombone",
         "trumpet", "ukulele", "violin", "voice"]
SOURCES = [[204], [142], [137], [188], [193], [166], [157, 159], [191], [135], [174], [144],
           [150], [148], [192], [153], [183], [182], [146], [186], [24, 25, 31, 32, 249]]
FAMILIES = {
    "strings": (["cello", "violin"], [184, 185, 186, 188]),
    "brass": (["trombone", "trumpet"], [180, 182, 183]),
}
FRAMES = 15600


def scores(y_true, predicted, threshold):
    order = np.argsort(-predicted)
    y = y_true[order].astype(int)
    change = np.r_[np.flatnonzero(np.diff(predicted[order])), len(y)-1]
    positives, negatives = sum(y), len(y)-sum(y)
    if min(positives, negatives) < 1:
        return None
    tp = np.cumsum(y)[change]
    recall = tp / positives
    precision = tp / (change+1)
    fpr = (change+1-tp)/negatives
    decision = predicted >= threshold
    return dict(AP=float(precision @ np.diff(np.r_[0,recall])),
                AUROC=float(np.trapz(np.r_[0,recall], np.r_[0,fpr])),
                F1=float(2 * np.sum(decision & y_true) / max(1,np.sum(decision)+positives)),
                samples=len(y), positives=int(positives))

def main():
    torch.set_num_threads(2)
    torch.backends.nnpack.set_flags(False)
    parser = argparse.ArgumentParser()
    parser.add_argument("weights", type=Path)
    parser.add_argument("audio_parquet", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--family", choices=FAMILIES, help="evaluate one family on explicitly labelled clips")
    args = parser.parse_args()
    model = Yamnet(args.weights).eval()
    dataset = pq.ParquetFile(args.audio_parquet)
    annotation = dataset.read(columns=["mask", "true"])
    masks = np.asarray(annotation.column("mask").to_pylist())
    targets = np.asarray(annotation.column("true").to_pylist())
    rng = np.random.default_rng(171)
    families = {args.family: FAMILIES[args.family]} if args.family else FAMILIES
    validation_ids = set()
    if args.family:
        members, _ = families[args.family]
        columns = [VOCAB.index(member) for member in members]
        known = masks[:, columns] > 0
        present = targets[:, columns] >= 0.5
        positive = np.flatnonzero((known & present).any(axis=1))
        negative = np.flatnonzero((known & ~present).all(axis=1))
        # OpenMIC's annotation mask is sparse. Stratify by verified membership,
        # and keep the held-out decisions independent of threshold selection.
        selected = set()
        for cohort in (positive, negative):
            count = min(len(cohort), 2 * len(negative))
            chosen = rng.choice(cohort, count, replace=False)
            selected.update(chosen)
            validation_ids.update(chosen[:count // 3])
    else:
        selected = set(rng.choice(dataset.metadata.num_rows, 950, replace=False))
        selected |= set(np.flatnonzero(masks[:, 19] > 0))
    labels, masks, probs, ids, rows = [], [], [], [], []
    offset = 0
    with torch.inference_mode():
        for batch in dataset.iter_batches(batch_size=32):
            for local in range(len(batch)):
                if (offset+local) not in selected:
                    continue
                row = {name: batch.column(i)[local].as_py() for i,name in enumerate(batch.schema.names)}
                data = subprocess.run(["ffmpeg","-v","error","-i","pipe:0","-ac","1","-ar","16000",
                    "-f","f32le","-"], input=row["mp3_bytes"], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                signal = np.frombuffer(data.stdout,dtype="<f4")
                if signal.size < FRAMES: continue
                positions = np.linspace(0,signal.size-FRAMES,5,dtype=int)
                samples = np.stack([signal[p:p+FRAMES] for p in positions])
                prediction = model(torch.from_numpy(samples)).numpy()
                indices = SOURCES + [family[1] for family in families.values()]
                probs.append([prediction[:, source].max(axis=1).mean() for source in indices])
                labels.append(row["true"])
                masks.append(row["mask"])
                ids.append(row["filename"])
                rows.append(offset + local)
                if len(labels)%100==0: print("Audio excerpts:",len(labels),flush=True)
            offset += len(batch)
    labels, masks, probs = np.asarray(labels), np.asarray(masks), np.asarray(probs)
    val = np.isin(rows, list(validation_ids)) if args.family else np.arange(len(labels)) % 3 == 0
    result = {}
    for offset, (name, (members, sources)) in enumerate(families.items()):
        columns = [VOCAB.index(member) for member in members]
        target = labels[:, columns] >= 0.5
        observed = masks[:, columns] > 0
        # A family example is positive when a member is labelled present.
        # Negatives require confirmed absence of every reference instrument.
        positive = (target & observed).any(axis=1)
        known = positive | ((~target) & observed).all(axis=1)
        a, b = val & known, ~val & known
        if min(positive[a].sum(), (~positive[a]).sum(), positive[b].sum(), (~positive[b]).sum()) < 8:
            print(name, "insufficient confirmed positives or negatives", flush=True)
            continue
        activations = probs[:, len(VOCAB) + offset]
        options = [(cut, scores(positive[a], activations[a], cut))
                   for cut in np.quantile(activations[a], np.linspace(.1, .98, 60))]
        threshold, validation = max(options, key=lambda row: row[1]["F1"])
        holdout = scores(positive[b], activations[b], threshold)
        if holdout["AUROC"] >= .65 and holdout["F1"] >= .5:
            result[name] = dict(indices=sources, threshold=float(threshold), validation=validation,
                                test=holdout, evaluatedWith=members)
    for i,name in enumerate(VOCAB if args.family is None else []):
        a,b = val & (masks[:,i]>0), (~val) & (masks[:,i]>0)
        inputs = probs[a,i]
        test = labels[b,i]>=0.5
        if min(len(inputs),np.sum(test)) < 5:
            continue
        y = labels[a,i]>=.5
        candidates = [(cut, scores(y,inputs,cut)) for cut in np.quantile(inputs,np.linspace(.1,.98,60))]
        candidates = [(c,v) for c,v in candidates if v]
        if not candidates: continue
        threshold, validation = max(candidates, key=lambda item: item[1]["F1"])
        holdout = scores(test, probs[b,i], threshold)
        if holdout:
            result[name] = dict(indices=SOURCES[i], threshold=float(threshold), validation=validation, test=holdout)
    args.output.write_text(json.dumps(dict(metrics=result, count=len(labels), usedIDs=ids),indent=2))
    for k,v in result.items():
        print(k,v["test"],flush=True)
if __name__ == "__main__": main()
