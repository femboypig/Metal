"""Align DEAM continuous annotations to four three-second MERT windows."""
import argparse
import csv
from io import TextIOWrapper
import json
import hashlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
from zipfile import ZipFile

STARTS = (15, 23, 31, 41)
ANNOTATIONS = "DEAM_Annotations/annotations/annotations averaged per song/dynamic (per second annotations)/"


def collect_labels(archive, column):
    data = {}
    with archive.open(ANNOTATIONS + column + ".csv") as entry:
        for row in csv.DictReader(TextIOWrapper(entry, encoding="utf-8-sig")):
            recording = str(int(row["song_id"]))
            windows = []
            for start in STARTS:
                cells = [row.get(f"sample_{ms}ms") for ms in range(start * 1000, (start + 3) * 1000, 500)]
                try:
                    values = [float(cell) for cell in cells]
                except (TypeError, ValueError):
                    break
                if not all(-1 <= value <= 1 for value in values):
                    break
                windows.append(sum(values) / len(values))
            if len(windows) == len(STARTS):
                data[recording] = windows
    return data


def artist_tag(path):
    metadata = subprocess.run(["ffprobe", "-v", "error", "-of", "json", "-show_entries",
                               "format_tags=artist,album_artist", path], capture_output=True, text=True)
    if metadata.returncode:
        return None
    raw = {k.lower(): v for k, v in json.loads(metadata.stdout).get("format", {}).get("tags", {}).items()}
    artist = raw.get("artist") or raw.get("album_artist") or ""
    artist = re.sub(r"\W+", "", artist.casefold())
    return artist if artist and artist not in {"unknown", "various", "variousartists", "deam", "emomusic"} else None


def main():
    cli = argparse.ArgumentParser()
    cli.add_argument("archive", type=Path)
    cli.add_argument("output", type=Path)
    args = cli.parse_args()
    root = args.output.resolve()
    clips = root / "audio"
    clips.mkdir(parents=True, exist_ok=True)
    paths = []
    rows = []
    seen = set()
    with ZipFile(args.archive) as archive:
        valence, arousal = [collect_labels(archive, measure) for measure in ("valence", "arousal")]
        for entry in archive.infolist():
            path = Path(entry.filename)
            key = path.stem
            if path.parts[0] != "DEAM_audio" or path.suffix != ".mp3" or key not in valence or key not in arousal:
                continue
            if entry.file_size > 40_000_000:
                raise ValueError(f"Unexpected DEAM entry size: {path}")
            audio = archive.read(entry)
            digest = hashlib.sha256(audio).hexdigest()
            if digest in seen:
                continue
            seen.add(digest)
            clip = clips / f"{key}.mp3"
            clip.write_bytes(audio)
            paths.append(clip)
            rows.append({"id": key, "windows": list(zip(valence[key], arousal[key])), "sha256": digest})
    if shutil.which("ffprobe"):
        with ThreadPoolExecutor(10) as pool:
            for row, artist in zip(rows, pool.map(artist_tag, paths)):
                if artist:
                    row["artist"] = artist
    if len(rows) < 1000:
        raise ValueError("Incomplete DEAM corpus")
    print(f"{len(rows)} unique DEAM clips; {sum('artist' in row for row in rows)} provide an artist tag")
    (root / "paths.txt").write_text("".join(f"{path}\n" for path in paths))
    (root / "targets.json").write_text(json.dumps({"starts": STARTS, "recordings": rows}))


if __name__ == "__main__":
    main()
