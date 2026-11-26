"""Build an offline gallery and an overview image from rendered example scores."""
import argparse
import html
import json
import os
from pathlib import Path
from urllib.parse import quote

from PIL import Image, ImageDraw, ImageFont


def build(root, manifest=None):
    samples = {row["id"]: row for row in json.loads(manifest.read_text())} if manifest else {}
    scores = sorted(root.glob("*/score.png"))
    if manifest:
        scores = [png for png in scores if samples.get(png.parent.name, {}).get("has_notation")]
    if not scores:
        raise ValueError("No rendered scores found")
    navigation, cards = [], []
    tiles = []
    for png in scores:
        folder = png.parent
        sample = samples.get(folder.name, {})
        label = sample.get("title", folder.name)
        safe = html.escape(label)
        url = quote(folder.name)
        original = quote(os.path.relpath(manifest.parent / sample["image"], root)) if sample else "../" + url + ".jpg"
        navigation.append(f'<a href="#{url}">{safe}</a>')
        music = next(folder.glob("*.4staff.shapes.musicxml"))
        report_path = folder / "arrangement.json"
        fitted = json.loads(report_path.read_text()).get("register_fit", {}) if report_path.exists() else {}
        description = ""
        if fitted:
            def pitch_label(value):
                return value.replace("#", "♯").replace("b", "♭")
            ranges = fitted["ranges"]
            key = fitted["target_key"]
            key = pitch_label(key[:-1]) + " minor" if key.endswith("m") else pitch_label(key) + " major"
            text = f'{key} · Tenor {"–".join(map(pitch_label, ranges["Tenor"]))} · Alto {"–".join(map(pitch_label, ranges["Alto"]))}'
            if fitted.get("tenor_above_F5") or fitted.get("tenor_below_E4"):
                text += " · Melody extends beyond the target staff range"
            if fitted.get("mode_needs_review"):
                text += " · Major/minor reading needs review"
            description = f'<p class="range">{html.escape(text)}</p>'
        cards.append(f'''<section id="{url}"><header><h2>{safe}</h2><div class="links">
          <a href="{url}/score.svg" target="_blank">Full SVG</a>
          <a href="{url}/score.png" target="_blank">Full PNG</a>
          <a href="{url}/{quote(music.name)}" download>MusicXML</a></div></header>
          {description}<details><summary>Compare with original scan</summary><img loading="lazy" src="{original}" alt="Original scan {safe}"></details>
          <a href="{url}/score.svg" target="_blank"><img class="score" loading="lazy" src="{url}/score.svg" alt="Complete four-staff shape-note score for {safe}"></a>
        </section>''')
        image = Image.open(png).convert("RGB")
        # An overview of the opening system; full scores remain available in the gallery.
        opening = image.crop((0, 0, image.width, min(image.height, 870)))
        opening.thumbnail((700, 340))
        tile = Image.new("RGB", (730, 395), "white")
        draw = ImageDraw.Draw(tile)
        draw.text((20, 12), label, fill="#262220", font=ImageFont.load_default(size=21))
        tile.paste(opening, ((730 - opening.width) // 2, 48))
        tiles.append(tile)
    for sample in samples.values():
        if sample["has_notation"]:
            continue
        original = quote(os.path.relpath(manifest.parent / sample["image"], root))
        cards.append(f'<section><header><h2>{html.escape(sample["title"])}</h2><span>Lyrics only — no score on this page</span></header><img class="score" src="{original}" alt="Lyrics-only sample"></section>')
    doc = '''<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Four-shape score gallery</title><style>
    *{box-sizing:border-box}body{margin:0;background:#f4f1eb;color:#272622;font:16px/1.5 system-ui,sans-serif}
    main{max-width:1260px;margin:auto;padding:36px 24px}h1{font:500 36px Georgia,serif;margin:0 0 8px}
    .intro{color:#625d55;margin:0 0 18px}nav{display:flex;gap:10px;flex-wrap:wrap;margin-bottom:28px}
    a{color:#72522d}nav a{padding:8px 14px;background:white;border-radius:8px;text-decoration:none;border:1px solid #ded8ce}
    section{background:white;border:1px solid #ded8ce;border-radius:12px;overflow:hidden;margin:0 0 32px;scroll-margin:20px}
    header{display:flex;justify-content:space-between;align-items:center;gap:15px;padding:18px 24px;border-bottom:1px solid #eee9e1;flex-wrap:wrap}
    h2{font-size:20px;margin:0}.links{display:flex;gap:18px}.score{display:block;width:100%;height:auto}
    details{padding:12px 24px;color:#625d55}details img{display:block;max-width:100%;max-height:1000px;margin:16px auto}
    .range{padding:10px 24px 0;margin:0;color:#625d55;font-size:14px}
    summary{cursor:pointer}footer{color:#625d55;font-size:14px} @media(max-width:600px){main{padding:24px 10px}header{padding:14px}.links{font-size:14px}}
    </style><main><h1>Four-shape scores</h1><p class="intro">Treble · Alto · Tenor · Bass. Original soprano and tenor exchanged. Each song’s key and octaves are chosen by the same rules: keep the tenor on the staff from E to F, with a low alto.</p>
    <p class="intro">These are uncorrected OMR drafts. Notes and voice separation need review; scan lyrics are not transcribed.</p>
    <nav>''' + "".join(navigation) + "</nav>" + "".join(cards) + "<footer>Exact SMuFL shape-note glyphs from Bravura.</footer></main></html>"
    (root / "index.html").write_text(doc)
    columns = 3 if len(tiles) > 6 else 2
    overview = Image.new("RGB", (columns * 750 + 20, ((len(tiles) + columns - 1) // columns) * 415 + 20), "#eae6df")
    for i, tile in enumerate(tiles):
        overview.paste(tile, (20 + (i % columns) * 750, 20 + (i // columns) * 415))
    overview.save(root / "overview.png")
    print(root / "index.html")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--root", type=Path, default=Path("../examples/shape-notes"))
    p.add_argument("--manifest", type=Path)
    args = p.parse_args()
    build(args.root, args.manifest)
