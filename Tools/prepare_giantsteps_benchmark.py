"""Fetch a deterministic GiantSteps+ sample without downloading the whole ZIP."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import random
import struct
import subprocess
import sys
import zipfile

BASE = "https://zenodo.org/records/4153506/files/"
SIZE = 855761126


def fetch(url, start=None, end=None):
    command = ["curl", "-fsSL", "--retry", "2", "--max-time", "30"]
    if start is not None:
        command += ["--range", f"{start}-{end}", "--max-filesize", str(end-start+1)]
        url += f"&rangeStart={start}"
    result = subprocess.check_output(command + [url])
    if start is not None and len(result) != end - start + 1:
        raise ValueError("Unexpected size for ZIP byte range")
    return result


def read_json_zip(root, name):
    archive = root / name
    archive.write_bytes(fetch(BASE + name + "?download=1"))
    with zipfile.ZipFile(archive) as z:
        rows = []
        for item in z.namelist():
            if not item.endswith(".json") or not Path(item).name[0].isdigit() or item.startswith("__MACOSX/"):
                continue
            try:
                row = json.loads(z.read(item))
                if isinstance(row, dict):
                    rows.append(row)
            except (json.JSONDecodeError, UnicodeError):
                # Some legacy Beatport metadata entries are malformed.
                if name != "original_metadata.zip":
                    raise
        return rows


def prepare(root, seed):
    root.mkdir(parents=True, exist_ok=True)
    keys = {str(d["id"]): d for d in read_json_zip(root, "annotations.zip")
            if len(d.get("key") or []) == 1 and "|" not in d["key"][0]
            and len(d["key"][0].split()) >= 2 and d["key"][0].split()[1] in {"major", "minor"}}
    bpms = {str(d["id"]): d.get("bpm") for d in read_json_zip(root, "original_metadata.zip") if "id" in d}
    url = BASE + "audio.zip?download=1"
    tail = fetch(url, SIZE - 100000, SIZE - 1)
    offset = tail.rfind(b"PK\x05\x06")
    header = struct.unpack_from("<4s4H2LH", tail, offset)
    central = header[-2]
    if not SIZE - 100000 <= central < SIZE:
        raise ValueError("Unexpected layout of the pinned archive")
    archive = root / "giantsteps.sparse.zip"
    with archive.open("wb") as stream:
        stream.seek(SIZE - len(tail))
        stream.write(tail)
    with zipfile.ZipFile(archive) as z:
        candidates = []
        for item in z.infolist():
            filename = Path(item.filename).name
            stem = filename.split(maxsplit=1)[0].split(".")[0] if filename else ""
            if stem in keys and stem.isdecimal() and filename.endswith(".mp3") and not item.filename.startswith("__MACOSX/"):
                candidates.append((stem, item))
    candidates.sort(key=lambda x: x[0])
    sample = random.Random(seed).sample(candidates, min(24, len(candidates)))
    def extract(entry):
        stem, item = entry
        try:
            data = fetch(url, item.header_offset, item.header_offset + item.compress_size + 8191)
            return stem, item, data
        except (subprocess.CalledProcessError, ValueError):
            return stem, item, None
    with ThreadPoolExecutor(max_workers=16) as executor, archive.open("r+b") as stream:
        completed = list(executor.map(extract, sample))
        for _, item, data in completed:
            if data:
                stream.seek(item.header_offset)
                stream.write(data)
    labels = []
    with zipfile.ZipFile(archive) as z:
        for stem, item, data in completed:
            if not data:
                continue
            filename = stem + ".mp3"
            (root / filename).write_bytes(z.read(item))
            bpm = bpms.get(stem)
            labels.append(dict(file=filename, key=keys[stem]["key"][0],
                               bpm=float(bpm) if isinstance(bpm, (float,int)) and bpm > 0 else None))
    if len(labels) < 16:
        raise ValueError(f"Only {len(labels)} annotated previews accessible")
    (root / "reference.json").write_text(json.dumps(labels))


if __name__ == "__main__":
    prepare(Path(sys.argv[1]), int(sys.argv[2]) if len(sys.argv) > 2 else 1703)
