"""Prepare the published Emotify excerpts and aggregate their listener votes."""

import argparse
from collections import defaultdict
import csv
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import zipfile

from mutagen.easyid3 import EasyID3


ROOT = "https://www.projects.science.uu.nl/memotion/emotifydata/"
GENRE_OFFSET = {"classical": 0, "rock": 100, "electronic": 200, "pop": 300}
ANNOTATIONS = {"nostalgia": "nostalgic", "tension": "tense"}


def prepare(root):
    root.mkdir(parents=True, exist_ok=True)
    for name in ("data.csv", "emotifymusic.zip"):
        subprocess.run(["curl", "-fsSL", "--retry", "2", "--max-time", "180", ROOT + name,
                        "-o", root / name], check=True)

    votes = defaultdict(list)
    with (root / "data.csv").open(newline="") as stream:
        for record in csv.DictReader(stream):
            row = {key.strip(): value for key, value in record.items()}
            genre = row["genre"]
            song = int(row["track id"]) - GENRE_OFFSET[genre]
            votes[genre, song].append({name: int(row[name]) for name in ANNOTATIONS})

    paths = []
    cohorts = {}
    clips = root / "clips"
    clips.mkdir(exist_ok=True)
    with zipfile.ZipFile(root / "emotifymusic.zip") as archive:
        for (genre, song), ratings in sorted(votes.items()):
            if len(ratings) < 5:
                continue
            path = clips / f"emotify_{genre}_{song}.mp3"
            path.write_bytes(archive.read(f"{genre}/{song}.mp3"))
            artist = EasyID3(path).get("artist", [""])[0].casefold().strip()
            if not artist:
                continue
            group = int.from_bytes(sha256(artist.encode()).digest()[:8], "big") % 10
            split = "training" if group < 6 else "validation" if group < 8 else "test"
            # A label needs endorsement by at least 35% of the listeners.
            labels = [tag for name, tag in ANNOTATIONS.items()
                      if sum(row[name] for row in ratings) / len(ratings) >= 0.35]
            paths.append(path)
            cohorts[path.name] = [song, artist, split, ROOT, labels]
    (root / "paths.txt").write_text("".join(f"{path}\n" for path in paths))
    (root / "emotify-cohorts.json").write_text(json.dumps(cohorts, indent=2))
    print("Selected", len(paths), "excerpts from Emotify", flush=True)
    if len(paths) < 350:
        raise RuntimeError("Too many Emotify recordings lack known artists")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    prepare(parser.parse_args().root)
