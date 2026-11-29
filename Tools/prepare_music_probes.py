"""Download short excerpts and prepare paths for the macOS Core ML extractor."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys

from train_music_tags import BASE, TASKS, catalog, choose, verify_artist_splits


def main(root, train, evaluation):
    (root / "metadata").mkdir(parents=True, exist_ok=True)
    (root / "clips").mkdir(exist_ok=True)
    files = [f"MTG{group}.{split}.jsonl" for group in TASKS for split in ("train", "val", "test")]
    def metadata(name):
        subprocess.run(["curl", "-fsSL", "--retry", "2", BASE + name, "-o", root / "metadata" / name], check=True)
    with ThreadPoolExecutor(9) as executor:
        list(executor.map(metadata, files))
    records = catalog(root)
    verify_artist_splits(root, records)
    paths = list(dict.fromkeys(sum([choose(records, split, size, 700+i)
        for i, (split, size) in enumerate([("train", train), ("val", evaluation), ("test", evaluation)])], [])))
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
    if len(clips) < len(paths) * .75:
        raise RuntimeError("Too few licensed samples downloaded")


if __name__ == "__main__":
    main(Path(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]))
