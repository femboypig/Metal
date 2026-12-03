"""Download short excerpts and prepare paths for the macOS Core ML extractor."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
from itertools import zip_longest
import subprocess
import numpy as np

from train_music_tags import BASE, TASKS, catalog, choose, verify_artist_splits

EXPERT_REVISION = "719367d1e693c67fabc6a121223dc3d29c32f4d0"


def expert_genre_tracks(root, records, artists):
    import pyarrow.parquet as parquet

    labels = {"indie", "alternative", "experimental", "rnb", "rap", "atmospheric", "punkrock"}
    by_id = {int(Path(path).name.split(".", 1)[0]): path for path in records if "Genre" in records[path]}
    selected = []
    for kind, split, field in (("expert", "test", "tags_expert"), ("clear", "train", "tags_clear")):
        target = root / "metadata" / f"genre-{kind}-{split}.parquet"
        url = (f"https://huggingface.co/datasets/lanw1/clear-musictags/resolve/{EXPERT_REVISION}"
               f"/data/{kind}/mtg_genre/{split}.parquet")
        subprocess.run(["curl", "-fsSL", "--retry", "2", url, "-o", target], check=True)
        paths = []
        for row in parquet.read_table(target, columns=["source_id", field]).to_pylist():
            path = by_id.get(int(row["source_id"].split("_", 1)[1]))
            if path is not None:
                paths.append((path, {tag.strip() for tag in (row[field] or "").split(",")}))
        if kind == "expert":
            selected.extend(path for path, _ in paths)
        else:
            rng = np.random.default_rng(216)
            for label in sorted(labels):
                samples = {}
                for index in rng.permutation(len(paths)):
                    path, tags = paths[index]
                    if label in tags:
                        samples.setdefault(artists[path], path)
                selected.extend(list(samples.values())[:190])
    return list(dict.fromkeys(selected))


def focused_tracks(records, artists, baseline, labels):
    rng = np.random.default_rng(815)
    budget = {"train": 120, "val": 40, "test": 45}
    selections = {}
    for label in sorted(set(labels)):
        group = next(group for group, prefix in TASKS.items() if label.startswith(prefix + "---"))
        folds = {}
        for split, limit in budget.items():
            paths = [path for path, tasks in records.items()
                     if group in tasks and tasks[group][0] == split and label in tasks[group][1]
                     and tasks[group][2] > 30 and path not in baseline[split]]
            first_by_artist = {}
            for path in rng.permutation(sorted(paths)):
                first_by_artist.setdefault(artists[path], str(path))
            folds[split] = list(first_by_artist.values())[:limit]
        selections[label] = folds
    return selections


def main(root, train, evaluation, focus, expert_genre):
    (root / "metadata").mkdir(parents=True, exist_ok=True)
    (root / "clips").mkdir(exist_ok=True)
    files = [f"MTG{group}.{split}.jsonl" for group in TASKS for split in ("train", "val", "test")]
    def metadata(name):
        subprocess.run(["curl", "-fsSL", "--retry", "2", BASE + name, "-o", root / "metadata" / name], check=True)
    with ThreadPoolExecutor(9) as executor:
        list(executor.map(metadata, files))
    records = catalog(root)
    artists = verify_artist_splits(root, records)
    by_split = {split: choose(records, split, size, 700+i)
                for i, (split, size) in enumerate([("train", train), ("val", evaluation), ("test", evaluation)])}
    baseline = {split: set(paths) for split, paths in by_split.items()}
    selections = focused_tracks(records, artists, baseline, focus)
    extra_folds = [selections[label][split] for label in selections for split in by_split]
    if expert_genre:
        extra_folds.append(expert_genre_tracks(root, records, artists))
    paths = list(dict.fromkeys(path for batch in zip_longest(*by_split.values(), *extra_folds) for path in batch if path))
    def fetch(path):
        target = root / "clips" / Path(path).name
        if target.exists():
            return target
        status = subprocess.run(["curl", "-fsSL", "--retry", "2", "--max-time", "75", "--range", "0-419999",
                                 BASE + path + "?download=true&clip=1", "-o", target], capture_output=True)
        return target if status.returncode == 0 else None
    with ThreadPoolExecutor(32) as executor:
        clips = [value for value in executor.map(fetch, paths) if value is not None]
    (root / "paths.txt").write_text("".join(f"{item}\n" for item in clips))
    print(f"Obtained {len(clips)}/{len(paths)} annotated excerpts", flush=True)
    available = {p.name for p in clips}
    for split, chosen in by_split.items():
        retrieved = sum(Path(path).name in available for path in chosen)
        print(f"{split}: {retrieved}/{len(chosen)} excerpts")
        if retrieved < len(chosen) * .75:
            raise RuntimeError(f"Too few licensed samples downloaded for {split}")
    if focus:
        def names(paths):
            return [Path(path).name for path in paths if Path(path).name in available]

        included = {label: {split: names(paths) for split, paths in folds.items()}
                    for label, folds in selections.items()}
        print({label: {split: len(paths) for split, paths in folds.items()} for label, folds in included.items()})
        (root / "focused-cohorts.json").write_text(json.dumps({
            "baseline": {split: names(paths) for split, paths in by_split.items()},
            "added": included,
        }, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("train", type=int)
    parser.add_argument("evaluation", type=int)
    parser.add_argument("--focus-label", action="append", default=[])
    parser.add_argument("--expert-genre", action="store_true")
    args = parser.parse_args()
    if any(not any(label.startswith(prefix + "---") for prefix in TASKS.values()) for label in args.focus_label):
        parser.error("Use complete MTG-Jamendo labels, such as mood/theme---calm")
    main(args.root, args.train, args.evaluation, args.focus_label, args.expert_genre)
