"""Sample labelled CC-licensed excerpts from the official FMA archives over HTTP ranges."""

import argparse
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
import copy
import csv
import io
import json
from pathlib import Path
import random
import threading
from urllib.request import Request, urlopen
import zipfile


BASE = "https://os.unil.cloud.switch.ch/fma/"
LABELS = {25: "punk", 38: "experimental", 539: "rap"}
SPLITS = ("training", "validation", "test")


class RemoteZip(io.RawIOBase):
    def __init__(self, path):
        self.url = BASE + path
        with urlopen(Request(self.url, method="HEAD"), timeout=30) as reply:
            self.length = int(reply.headers["Content-Length"])
        self.position = 0

    def seekable(self):
        return True

    def readable(self):
        return True

    def tell(self):
        return self.position

    def seek(self, offset, whence=io.SEEK_SET):
        origin = {io.SEEK_SET: 0, io.SEEK_CUR: self.position, io.SEEK_END: self.length}[whence]
        self.position = max(0, origin + offset)
        return self.position

    def read(self, size=-1):
        end = self.length if size < 0 else min(self.length, self.position + size)
        if end <= self.position:
            return b""
        request = Request(self.url, headers={"Range": f"bytes={self.position}-{end - 1}"})
        for attempt in range(3):
            try:
                with urlopen(request, timeout=35) as reply:
                    if reply.status != 206:
                        raise OSError("FMA did not honor the byte range request")
                    data = reply.read()
                if len(data) != end - self.position:
                    raise OSError("Truncated FMA archive range")
                self.position = end
                return data
            except OSError:
                if attempt == 2:
                    raise


def archive_rows():
    with zipfile.ZipFile(RemoteZip("fma_metadata.zip")) as archive:
        print("Reading the compressed FMA track manifest", flush=True)
        with io.TextIOWrapper(io.BytesIO(archive.read("fma_metadata/tracks.csv")), encoding="utf-8") as data:
            rows = csv.reader(data)
            columns = {key: i for i, key in enumerate(zip(next(rows), next(rows)))}
            next(rows)
            for row in rows:
                def value(group, field):
                    return row[columns[(group, field)]]
                artist, split = value("artist", "id"), value("set", "split")
                license_name = value("track", "license")
                license_key = license_name.casefold()
                if (split not in SPLITS or not artist or "no deriv" in license_key or "noderiv" in license_key
                        or not any(word in license_key for word in ("attribution", "cc0", "public domain"))):
                    continue
                tags = json.loads(value("track", "genres_all"))
                classes = sorted(LABELS[tag] for tag in tags if tag in LABELS)
                if tags:
                    yield int(row[0]), artist, split, license_name, classes


def sample(rows):
    assigned = defaultdict(set)
    for _, artist, split, *_ in rows:
        assigned[artist].add(split)
    rng = random.Random(1903)
    result = {}
    for split in SPLITS:
        pool = [row for row in rows if row[2] == split and len(assigned[row[1]]) == 1]
        rng.shuffle(pool)
        for label in [*LABELS.values(), None]:
            artists = {}
            for row in pool:
                if (label in row[4] if label is not None else not row[4]):
                    artists.setdefault(row[1], row)
            limit = (180 if split == "training" else 60) if label else (550 if split == "training" else 170)
            for row in list(artists.values())[:limit]:
                result[row[0]] = row
    return list(result.values())


def prepare(root):
    root.mkdir(parents=True, exist_ok=True)
    clips = root / "clips"
    clips.mkdir(exist_ok=True)
    cohorts = sample(list(archive_rows()))
    print("Selected", len(cohorts), "FMA tracks", flush=True)
    with zipfile.ZipFile(RemoteZip("fma_large.zip")) as archive:
        # ZipFile serializes seek/read on its backing object. Use one reader
        # per worker with the already loaded central directory.
        worker = threading.local()

        def extract(row):
            track_id = row[0]
            filename = f"{track_id:06d}"
            if not hasattr(worker, "archive"):
                reader = copy.copy(archive)
                reader.fp = RemoteZip("fma_large.zip")
                reader._lock = threading.RLock()
                worker.archive = reader
            target = clips / f"fma_{filename}.mp3"
            if target.is_file() and target.stat().st_size:
                return target, row
            try:
                with worker.archive.open(f"fma_large/{filename[:3]}/{filename}.mp3") as excerpt:
                    # The last inference window ends at 8 s. Retain at least
                    # 13 s even at 320 kbps to keep partial downloads bounded.
                    audio = excerpt.read(540_000)
                target.write_bytes(audio)
                return target, row
            except (OSError, KeyError, zipfile.BadZipFile) as error:
                print(filename, str(error), flush=True)
                return None

        completed = []
        with ThreadPoolExecutor(max_workers=24) as executor:
            for index, item in enumerate(executor.map(extract, cohorts), start=1):
                if item is not None:
                    completed.append(item)
                if index % 100 == 0:
                    print("Fetched", len(completed), "of", index, "requested excerpts", flush=True)
    (root / "paths.txt").write_text("".join(f"{path}\n" for path, _ in completed))
    (root / "fma-cohorts.json").write_text(json.dumps({path.name: row for path, row in completed}, indent=2))
    print("Fetched", len(completed), "FMA excerpts", flush=True)
    if len(completed) < len(cohorts) * 0.75:
        raise RuntimeError("Too many missing FMA excerpts")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    prepare(parser.parse_args().root)
