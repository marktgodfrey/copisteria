"""Losslessly crop this experiment's source pages into individual hymn samples.

Coordinates are in the original image pixels; originals are never overwritten.
The manifest records provenance and explicitly excludes the lyrics-only entry
from recognition. Run again after adjusting a boundary to reproduce the set.
"""
import argparse
import html
import json
from pathlib import Path

from PIL import Image


SAMPLES = [
    ("0006=1.jpg", "0006-1_001_a-charge-to-keep-boylston", "A Charge to Keep I Have (Boylston)", 145, 570, True),
    ("0006=1.jpg", "0006-1_001_a-charge-to-keep-laban", "A Charge to Keep I Have (Laban)", 570, None, True),
    ("0120=117.jpg", "0120-117_106_do-not-i-love-thee", "Do Not I Love Thee, O My Lord?", 0, 730, True),
    ("0120=117.jpg", "0120-117_107_hosanna", "Hosanna! Be the Children's Song", 730, None, True),
    ("0123=118.jpg", "0123-118_170_king-jesus-reign", "King Jesus, Reign", 0, 1525, True),
    ("0123=118.jpg", "0123-118_171_know-my-soul", "Know, My Soul, Thy Full Salvation", 1525, 2195, False),
    ("0123=118.jpg", "0123-118_172_lamp-of-our-feet", "Lamp of Our Feet", 2195, None, True),
    ("0174=169.jpg", "0174-169_250_praise-god", "Praise God, From Whom All Blessings Flow", 0, 1475, True),
    ("0174=169.jpg", "0174-169_251_praise-the-lord", "Praise the Lord, Ye Heavens, Adore Him", 1475, None, True),
    ("0224=217.jpg", "0224-217_the-happy-land", "The Happy Land", 0, 585, True),
    ("0224=217.jpg", "0224-217_298_do-not-i-love-thee", "Do Not I Love Thee", 585, None, True),
    ("0246=241.jpg", "0246-241_352_we-give-thee", "We Give Thee But Thine Own", 0, 390, True),
    ("0246=241.jpg", "0246-241_353_we-praise-thee", "We Praise Thee, O God", 390, None, True),
    ("0271=264.jpg", "0271-264_363_tis-a-point", "'Tis a Point I Long to Know", 0, 820, True),
    ("0271=264.jpg", "0271-264_364_and-let-this-feeble-body-fail", "And Let This Feeble Body Fail", 820, None, True),
    ("swinglow.jpg", "swinglow_009_swing-low", "Swing Low", 0, None, True),
]


def split(examples):
    output = examples / "samples"
    output.mkdir(exist_ok=True)
    manifest = []
    for filename, sample_id, title, top, bottom, notation in SAMPLES:
        # Moving a source into _ignore removes it from the active test set.
        if not (examples / filename).is_file():
            continue
        with Image.open(examples / filename) as source:
            box = (0, top, source.width, bottom or source.height)
            assert 0 <= box[1] < box[3] <= source.height
            destination = output / (sample_id + ".png")
            source.crop(box).save(destination)
        manifest.append({"id": sample_id, "title": title, "image": destination.name,
                         "source": "../" + filename, "crop_xyxy": box, "has_notation": notation})
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    cards = []
    for sample in manifest:
        label = html.escape(sample["title"])
        kind = "Score" if sample["has_notation"] else "Lyrics only — no notation on this page"
        cards.append(f'<section><h2>{label}</h2><p>{kind} · {html.escape(sample["source"][3:])}</p>'
                     f'<a href="{sample["image"]}"><img loading="lazy" src="{sample["image"]}" alt="{label}"></a></section>')
    (output / "index.html").write_text(
        '<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
        '<title>Individual hymn samples</title><style>body{margin:30px auto;max-width:1200px;padding:0 20px;'
        'font:16px system-ui;background:#f4f1eb;color:#282621}section{background:white;padding:24px;margin:24px 0;'
        'border-radius:12px}h2{font-size:22px}p{color:#655e54}img{display:block;max-width:100%;height:auto;margin:auto}'
        'a{color:#72522d}</style><h1>Individual hymn samples</h1><p>Original pages are retained. '
        'Each sample is a lossless crop with provenance in manifest.json.</p>'
        '<p><a href="../shape-notes/samples/index.html">Open shape-note renders</a></p>' + ''.join(cards) + '</html>')
    (output / "README.md").write_text(
        "# Individual hymn samples\n\n"
        "Lossless PNG crops; original pages are retained in the parent folder. "
        "`manifest.json` records titles, source pages and crop rectangles.\n\n"
        f"{sum(s['has_notation'] for s in manifest)} samples contain notation. "
        "Sources moved out of the examples folder (including into `_ignore/`) "
        "are omitted from the active manifest. Lyrics-only entries are retained "
        "for reference and skipped during recognition.\n")
    notation_count = sum(s['has_notation'] for s in manifest)
    print(f"{len(manifest)} samples: {notation_count} with notation, {len(manifest) - notation_count} lyrics-only")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--examples", type=Path, default=Path("../examples"))
    split(parser.parse_args().examples)
