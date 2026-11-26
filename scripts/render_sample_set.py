"""Recognize and render individual song crops from the sample manifest."""
import argparse
import json
from pathlib import Path
import xml.etree.ElementTree as ET

from copisteria.coreml_runtime import run
from copisteria.registers import arrange_for_singing
from copisteria.shapenotes import transform
from render_score import render


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=Path("../examples/samples/manifest.json"))
    parser.add_argument("--out", type=Path, default=Path("../examples/shape-notes/samples"))
    parser.add_argument("--ids", nargs="*", help="process only these sample IDs")
    parser.add_argument("--reuse-transcription", action="store_true", help="rerender saved recognition with current arrangement rules")
    args = parser.parse_args()
    rows = json.loads(args.manifest.read_text())
    failures = []
    for sample in rows:
        if not sample["has_notation"] or (args.ids and sample["id"] not in args.ids):
            continue
        dest = args.out / sample["id"]
        dest.mkdir(parents=True, exist_ok=True)
        try:
            page = args.manifest.parent / sample["image"]
            transcription = dest / (page.stem + ".musicxml")
            if not args.reuse_transcription or not transcription.exists():
                run(page, Path("out/coreml"), dest, clean_layout=True)
            tree, report = arrange_for_singing(transcription, preserve_ambiguous_chords=True)
            shaped, _ = transform(ET.tostring(tree.getroot(), encoding="utf-8"))
            work = ET.Element("work")
            ET.SubElement(work, "work-title").text = sample["title"]
            shaped.getroot().insert(0, work)
            output = dest / (sample["id"] + ".4staff.shapes.musicxml")
            shaped.write(output, encoding="utf-8", xml_declaration=True)
            (dest / "arrangement.json").write_text(json.dumps(report, indent=2) + "\n")
            render(output, dest / "score", breaks="auto")
            print(json.dumps({"sample": sample["id"], "rendered": True, "key": report["register_fit"]["target_key"],
                              "ranges": report["register_fit"]["ranges"], "review_notes": report["review_needed_count"]}), flush=True)
        except Exception as exc:
            failures.append({"sample": sample["id"], "error": str(exc)})
            print(json.dumps(failures[-1]), flush=True)
    if failures:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
