"""Render editable four-part shape-note MusicXML with the bundled Bravura glyphs."""
import argparse
from pathlib import Path
import xml.etree.ElementTree as ET

from make_satb_fixture import render


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("input", type=Path)
    p.add_argument("--out", type=Path, required=True, help="output prefix, without an extension")
    p.add_argument("--measures", type=int, help="preview only the first N measures")
    p.add_argument("--title")
    a = p.parse_args()
    tree = ET.parse(a.input)
    root = tree.getroot()
    if a.measures is not None:
        if a.measures < 1:
            p.error("--measures must be positive")
        for part in root.findall("part"):
            for m in part.findall("measure")[a.measures:]:
                part.remove(m)
    if a.title:
        for old in root.findall("work") + root.findall("movement-title"):
            root.remove(old)
        work = ET.Element("work")
        ET.SubElement(work, "work-title").text = a.title
        root.insert(0, work)
    a.out.parent.mkdir(parents=True, exist_ok=True)
    # The rendering bridge recognizes the semantic-shape interchange suffix.
    preview_xml = Path(str(a.out) + ".shapes.musicxml")
    tree.write(preview_xml, encoding="utf-8", xml_declaration=True)
    render(preview_xml, a.out, breaks="auto")


if __name__ == "__main__":
    main()
