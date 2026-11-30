"""Measure Metal’s YIN estimator against Vocadito F0 and reference vocal stems."""
import argparse
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile
from io import BytesIO
import subprocess
import json
import numpy as np

def predict(audio):
    mono=audio[:len(audio)//5*5].reshape(-1,5).mean(1)
    output=[]
    if len(mono)<384:
        return output
    a=np.lib.stride_tricks.sliding_window_view(mono,384)[::221]
    mask=np.mean(a**2, axis=1)>1e-6
    a=a[mask]
    sums=np.stack([np.sum((a[:,:256]-a[:,lag:lag+256])**2,axis=1) for lag in range(1,128)], axis=1)
    n=sums*np.arange(1,128)/np.maximum(1e-10,np.cumsum(sums,axis=1))
    n=np.pad(n,((0,0),(1,0)),constant_values=1)
    for start, values in zip(np.flatnonzero(mask)*221,n):
        chosen=np.flatnonzero((values[12:127]<.17)&(values[12:127]<=values[11:126])&(values[12:127]<values[13:128]))
        if not len(chosen):
            continue
        k=int(chosen[0])+12
        left,mid,right=values[k-1:k+2]
        curve=left-2*mid+right
        d=np.clip((left-right)/(2*curve),-.5,.5) if curve>1e-6 else 0
        output.append(((start+(256+k)//2)/8820,8820/(k+d)))
    return np.array(output).reshape(-1,2)

def measures(predicted, truth):
    pitch=truth[:,1]
    times=np.arange(384/2/8820, truth[-1,0]-192/8820,221/8820)
    reference=np.interp(times,truth[:,0],pitch)
    correct_ref=reference>0
    estimates=np.zeros(len(times))
    if len(predicted):
        loc=np.rint((predicted[:,0]-times[0])/(221/8820)).astype(int)
        valid=(loc>=0)&(loc<len(times))
        estimates[loc[valid]]=predicted[valid,1]
    hits=estimates>0
    jointly=hits&correct_ref
    errors=np.abs(1200*np.log2(estimates[jointly]/reference[jointly]))
    return dict(recall=float(np.sum(jointly)/np.maximum(1,correct_ref.sum())),
                precision=float(np.sum(jointly)/np.maximum(1,hits.sum())),
                raw_pitch_accuracy_50_cents=float(np.sum(errors<=50)/np.maximum(1,correct_ref.sum())),
                median_absolute_cents=float(np.median(errors)) if len(errors) else None)

def evaluate_solo(corpus):
    result = {}
    with ZipFile(corpus) as dataset:
        for i in range(1,41):
            voice=dataset.read(f'Audio/vocadito_{i}.wav')
            audio=subprocess.check_output(['ffmpeg','-v','error','-i','pipe:0','-ar','44100','-ac','1','-f','f32le','pipe:1'],input=voice)
            audio=np.frombuffer(audio,dtype='<f4')
            truth=np.loadtxt(BytesIO(dataset.read(f'Annotations/F0/vocadito_{i}_f0.csv')),delimiter=',')
            result[i]=measures(predict(audio),truth)

    return {key: float(np.mean([row[key] for row in result.values() if row[key] is not None]))
            for key in result[1]}


def evaluate_mixtures(source, checkpoint, corpus):
    import torch
    from evaluate_open_unmix import LENGTH, stream, separation, load

    def estimate(waveform):
        return predict(waveform[:, 2048:-2048].mean(dim=0).numpy())

    def compare(reference, detected):
        times = reference[:, 0]
        nearest = np.argmin(np.abs(times[:, None] - detected[None, :, 0]), axis=1)
        matched = np.abs(detected[nearest, 0] - times) < 0.013
        errors = np.abs(1200 * np.log2(reference[matched, 1] / detected[nearest[matched], 1]))
        if len(errors) < 12:
            return None

        reference_semitones = 12 * np.log2(reference[:, 1])
        detected_semitones = 12 * np.log2(detected[:, 1])
        reference_span = np.ptp(np.quantile(reference_semitones, [.1, .9]))
        detected_span = np.ptp(np.quantile(detected_semitones, [.1, .9]))
        return (len(errors) / len(times), np.mean(errors <= 50), np.median(errors),
                abs(np.median(reference_semitones) - np.median(detected_semitones)),
                abs(reference_span - detected_span))

    torch.set_num_threads(2)
    model = load(source, checkpoint)
    qualified = 0
    reports = []
    with ZipFile(corpus) as dataset, TemporaryDirectory() as folder, torch.inference_mode():
        for name in dataset.namelist():
            if not (name.endswith(".stem.mp4") and "/test/" in "/" + name):
                continue
            path = Path(folder) / "track.stem.mp4"
            path.write_bytes(dataset.read(name))
            mixture, length = stream(path, 0)
            stem, stem_length = stream(path, 4)
            if min(length, stem_length) < LENGTH:
                continue
            reference = estimate(stem)
            if len(reference) < 24:
                continue
            qualified += 1
            detected = estimate(separation(model, mixture))
            if len(detected) >= 24:
                result = compare(reference, detected)
                if result is not None:
                    reports.append(result)
    if not reports:
        raise ValueError("The corpus has no comparable vocal windows")
    names = ("coverage", "frames_within_50_cents", "error_cents", "median_pitch_error_semitones",
             "range_error_semitones")
    return qualified, len(reports), dict(zip(names, np.median(reports, axis=0)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("vocadito", type=Path)
    parser.add_argument("openunmix_source", type=Path)
    parser.add_argument("openunmix_checkpoint", type=Path)
    parser.add_argument("musdb18_7", type=Path)
    args = parser.parse_args()
    solo = evaluate_solo(args.vocadito)
    qualified, measurable, medians = evaluate_mixtures(
        args.openunmix_source, args.openunmix_checkpoint, args.musdb18_7)
    print(json.dumps(dict(soloRecordings=40, soloMetrics=solo, qualifiedMixtures=qualified,
                          measurableMixtures=measurable, mixtureMedians=medians,
                          data="Vocadito manual F0, 40 solo recordings. MUSDB18-7 test clips compare "
                               "identical estimators on estimated and reference stems, excluding silence "
                               "and windows with fewer than 24 periodic frames."), indent=2))


if __name__ == "__main__":
    main()
