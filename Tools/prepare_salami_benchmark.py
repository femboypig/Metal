"""Select matching archived recordings and coarse structural reference labels."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import urlparse
import csv
import io
import json
import random
import subprocess
import sys

BASE = "https://raw.githubusercontent.com/DDMAL/salami-data-public/8e4f95d18a3ab628c53011fa5a43e9d3be27965d/"


def request(url):
    return subprocess.check_output(["curl", "-fsSL", "--max-time", "25", url], stderr=subprocess.DEVNULL)


def main(root):
    root.mkdir(parents=True, exist_ok=True)
    rows = list(csv.DictReader(io.StringIO(request(BASE + "metadata/id_index_internetarchive.csv").decode())))
    available = [r for r in rows if r["SONG_DURATION"].isdecimal() and 120 <= int(r["SONG_DURATION"]) <= 360]
    sample = random.Random(970).sample(available, min(18, len(available)))

    def fetch(row):
        identifier = row["SONG_ID"]
        if not identifier.isdecimal():
            return None
        try:
            text = request(BASE + f"annotations/{identifier}/parsed/textfile1_uppercase.txt").decode()
            times = sorted(set(float(line.split()[0]) for line in text.splitlines() if line.strip()))
            # The Archive renamed the same track's transcoded MP3 files.
            url = urlparse(row["URL"])
            if url.hostname not in {"www.archive.org", "archive.org"} or not url.path.startswith("/download/"):
                return None
            base = "https://archive.org" + url.path
            try:
                audio = request(base.replace("_vbr.mp3", ".mp3"))
            except subprocess.CalledProcessError:
                audio = request(base)
            name = identifier + ".mp3"
            if len(times) < 4 or len(audio) < 20_000:
                return None
            (root / name).write_bytes(audio)
            return dict(file=name, duration=times[-1], boundaries=times[1:-1])
        except (subprocess.CalledProcessError, ValueError, UnicodeError):
            return None
    with ThreadPoolExecutor(max_workers=12) as executor:
        refs = [x for x in executor.map(fetch, sample) if x is not None]
    if len(refs) < 6:
        raise ValueError(f"Only {len(refs)} matched SALAMI recordings")
    (root / "structure.json").write_text(json.dumps(refs))
    print(f"Prepared {len(refs)} SALAMI coarse annotations and their matching recordings")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
