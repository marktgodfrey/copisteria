"""Make an original SATB calibration page, its ground truth, and shape-note preview.

This deliberately simple synthetic example is a wiring check, not an accuracy benchmark.
Requires the experiment extras (verovio and cairosvg) and a system Cairo library.
"""
from pathlib import Path
import argparse
import xml.etree.ElementTree as ET


def score():
    root = ET.Element("score-partwise", version="4.0")
    work = ET.SubElement(root, "work")
    ET.SubElement(work, "work-title").text = "SATB Four-Shape"
    pl = ET.SubElement(root, "part-list")
    parts = [("Soprano", "G", 2, "C5 D5 E5 F5 G5 A5 B5 C6"),
             ("Alto", "G", 2, "G4 A4 G4 A4 B4 C5 D5 E5"),
             ("Tenor", "G", 2, "E4 F4 E4 D4 G4 F4 G4 G4"),
             ("Bass", "F", 4, "C3 F3 C3 D3 G2 F3 G3 C3")]
    for idx, (name, sign, line, pitches) in enumerate(parts, 1):
        pid = f"P{idx}"
        sp = ET.SubElement(pl, "score-part", id=pid)
        ET.SubElement(sp, "part-name").text = name
        part = ET.SubElement(root, "part", id=pid)
        notes = pitches.split()
        for m in range(4):
            measure = ET.SubElement(part, "measure", number=str(m + 1))
            if m == 0:
                a = ET.SubElement(measure, "attributes")
                ET.SubElement(a, "divisions").text = "1"
                key = ET.SubElement(a, "key")
                ET.SubElement(key, "fifths").text = "0"
                ET.SubElement(key, "mode").text = "major"
                time = ET.SubElement(a, "time")
                ET.SubElement(time, "beats").text = "4"
                ET.SubElement(time, "beat-type").text = "4"
                clef = ET.SubElement(a, "clef")
                ET.SubElement(clef, "sign").text = sign
                ET.SubElement(clef, "line").text = str(line)
            for text in notes[m * 2:m * 2 + 2]:
                note = ET.SubElement(measure, "note")
                pitch = ET.SubElement(note, "pitch")
                ET.SubElement(pitch, "step").text = text[0]
                ET.SubElement(pitch, "octave").text = text[1:]
                ET.SubElement(note, "duration").text = "2"
                ET.SubElement(note, "voice").text = "1"
                ET.SubElement(note, "type").text = "half"
            if m == 3:
                bar = ET.SubElement(measure, "barline", location="right")
                ET.SubElement(bar, "bar-style").text = "light-heavy"
    return ET.ElementTree(root)


def render(path, out, *, breaks="none"):
    import verovio
    import cairosvg
    v = verovio.toolkit()
    v.setOptions({"pageWidth": 2100, "pageHeight": 60000 if breaks == "auto" else 1500, "scale": 50,
                  "adjustPageHeight": True, "breaks": breaks, "footer": "none"})
    # Hide staff labels in the rendering copy; keep named parts in editable XML.
    display = ET.parse(path)
    for element in display.getroot().iter():
        if _local(element.tag) in ("part-name", "part-abbreviation"):
            element.set("print-object", "no")
    if not v.loadData(ET.tostring(display.getroot(), encoding="unicode")):
        raise RuntimeError(f"Cannot render {path}")
    svg = v.renderToSVG(1)
    if path.name.endswith(".shapes.musicxml"):
        mei = _shape_mei(v.getMEI(), path)
        Path(str(out) + ".mei").write_text(mei)
        # Verovio's bundled glyph subset omits shape notes. Substitute the exact
        # outlines from the bundled, OFL-licensed Bravura reference font.
        svg = _shape_svg(svg, mei)
    Path(str(out) + ".svg").write_text(svg)
    cairosvg.svg2png(bytestring=svg.encode(), write_to=str(out) + ".png", scale=2, background_color="white")


def _local(tag):
    return tag.rsplit("}", 1)[-1]


def _child(node, name):
    return next((e for e in node if _local(e.tag) == name), None)


def _shape_mei(mei_text, musicxml_path):
    """Translate the fixture's semantic noteheads to duration-aware SMuFL MEI glyphs.

    Verovio 6.4 imports MusicXML notehead words as ordinary noteheads, so this
    rendering bridge pairs notes within each ordered measure/staff and patches
    the exported MEI directly. The source MusicXML remains semantically fa/so/
    la/mi as produced by the core transformer.
    """
    source = ET.parse(musicxml_path).getroot()
    mei_root = ET.fromstring(mei_text)
    mei_ns = mei_root.tag[1:].split("}", 1)[0]
    ET.register_namespace("", mei_ns)
    qmei = lambda name: f"{{{mei_ns}}}{name}"
    xml_id = "{http://www.w3.org/XML/1998/namespace}id"
    staff_defs = {e.get(xml_id): e for e in mei_root.iter() if _local(e.tag) == "staffDef"}
    measures = [e for e in mei_root.iter() if _local(e.tag) == "measure"]
    parts = [e for e in source if _local(e.tag) == "part"]
    if not parts:
        raise ValueError("shape preview requires a partwise MusicXML score")
    if len(measures) != len(parts[0].findall("measure")):
        raise ValueError("MusicXML to MEI measure mapping changed unexpectedly")

    # The fixture writes one staff per SATB part. Verovio preserves the part id
    # on its staffDef and assigns those staves in the same part order.
    for part_index, part in enumerate(parts):
        part_id = part.get("id")
        staff_def = staff_defs.get(part_id)
        if staff_def is None:
            raise ValueError(f"MEI has no staff definition for part {part_id}")
        staff_n = staff_def.get("n", str(part_index + 1))
        clef_sign, clef_line = "G", 2
        for measure_index, source_measure in enumerate(e for e in part if _local(e.tag) == "measure"):
            for attrs in (e for e in source_measure if _local(e.tag) == "attributes"):
                clef = _child(attrs, "clef")
                if clef is not None:
                    clef_sign = _child(clef, "sign").text
                    clef_line = int(_child(clef, "line").text)
            mei_measure = measures[measure_index]
            mei_staff = next((e for e in mei_measure if _local(e.tag) == "staff" and e.get("n") == staff_n), None)
            if mei_staff is None:
                raise ValueError(f"MEI measure {measure_index + 1} has no staff {staff_n}")
            source_notes = []
            for note in source_measure.iter():
                if _local(note.tag) != "note":
                    continue
                pitch = _child(note, "pitch")
                step = _child(pitch, "step") if pitch is not None else None
                if step is not None:
                    source_notes.append((note, step.text.lower(), _child(pitch, "octave").text))
            mei_notes = [e for e in mei_staff.iter() if _local(e.tag) == "note" and e.get("pname")]
            if len(source_notes) != len(mei_notes):
                raise ValueError(f"MusicXML/MEI note count differs in part {part_id}, measure {measure_index + 1}")
            for (src_note, pname, octave), mei_note in zip(source_notes, mei_notes):
                if (mei_note.get("pname"), mei_note.get("oct")) != (pname, octave):
                    raise ValueError(f"MusicXML/MEI note order differs in part {part_id}, measure {measure_index + 1}")
                shape = _child(src_note, "notehead")
                if shape is None or shape.text not in ("fa", "so", "la", "mi"):
                    continue
                # Use the ordinary stem rule around the staff's middle line,
                # while forcing its direction so the fa triangle orientation agrees.
                anchor = {"G": ("G", 4), "F": ("F", 3), "C": ("C", 4)}.get(clef_sign)
                if anchor is None:
                    raise ValueError(f"unsupported clef for shape preview: {clef_sign}")
                letters = "CDEFGAB"
                anchor_pos = anchor[1] * 7 + letters.index(anchor[0]) + 2 * (3 - clef_line)
                note_pos = int(octave) * 7 + letters.index(pname.upper())
                stem = _child(src_note, "stem")
                direction = stem.text if stem is not None and stem.text in ("up", "down") else (
                    "down" if note_pos > anchor_pos else "up")
                mei_note.set("stem.dir", direction)
                filled = _child(src_note, "type")
                white = filled is not None and filled.text in ("long", "breve", "whole", "half")
                glyph = {
                    "fa": {("up", True): "E1B6", ("up", False): "E1B7",
                           ("down", True): "E1B4", ("down", False): "E1B5"},
                    "so": {True: "E1B0", False: "E1B1"},
                    "la": {True: "E1B2", False: "E1B3"},
                    "mi": {True: "E1B8", False: "E1B9"},
                }[shape.text]
                code = glyph[(direction, white)] if shape.text == "fa" else glyph[white]
                mei_note.set("head.auth", "smufl")
                mei_note.set("head.shape", f"U+{code}")
    return ET.tostring(mei_root, encoding="unicode")


def _shape_svg(svg_text, mei_text):
    """Render exact Bravura SMuFL outlines, preserving Verovio's staff layout."""
    from fontTools.ttLib import TTFont
    from fontTools.pens.svgPathPen import SVGPathPen
    svg_root = ET.fromstring(svg_text)
    mei_root = ET.fromstring(mei_text)
    svg_ns = svg_root.tag[1:].split("}", 1)[0]
    ET.register_namespace("", svg_ns)
    ET.register_namespace("xlink", "http://www.w3.org/1999/xlink")
    qsvg = lambda name: f"{{{svg_ns}}}{name}"
    smufl = {"E1B0": ("so", True, None), "E1B1": ("so", False, None),
             "E1B2": ("la", True, None), "E1B3": ("la", False, None),
             "E1B4": ("fa", True, "down"), "E1B5": ("fa", False, "down"),
             "E1B6": ("fa", True, "up"), "E1B7": ("fa", False, "up"),
             "E1B8": ("mi", True, None), "E1B9": ("mi", False, None)}
    targets = []
    for staff in (e for e in mei_root.iter() if _local(e.tag) == "staff"):
        shapes = []
        for note in (e for e in staff.iter() if _local(e.tag) == "note" and e.get("pname")):
            raw = note.get("head.shape", "").upper().replace("U+", "")
            if raw not in smufl:
                raise ValueError(f"MEI note is missing a four-shape SMuFL notehead: {raw!r}")
            shapes.append(smufl[raw])
        targets.append((staff.get("n"), shapes))

    staff_groups = [e for e in svg_root.iter() if _local(e.tag) == "g" and "staff" in e.get("class", "").split()]
    if len(staff_groups) != len(targets):
        raise ValueError(f"preview has {len(staff_groups)} rendered staff blocks, expected {len(targets)}")
    xlink_href = "{http://www.w3.org/1999/xlink}href"
    font_path = Path(__file__).resolve().parents[1] / "assets/fonts/Bravura.otf"
    font = TTFont(font_path)
    cmap = font.getBestCmap()
    glyphs = font.getGlyphSet()
    outlines = {}
    for code in smufl:
        glyph = glyphs[cmap[int(code, 16)]]
        pen = SVGPathPen(glyphs)
        glyph.draw(pen)
        outlines[code] = pen.getCommands()
    defs = next(e for e in svg_root if _local(e.tag) == "defs")
    for code, outline in outlines.items():
        group = ET.SubElement(defs, qsvg("g"), id="shape-" + code)
        ET.SubElement(group, qsvg("path"), {"d": outline, "transform": "scale(1,-1)"})
    for staff_group, (staff_n, shapes) in zip(staff_groups, targets):
        note_groups = [e for e in staff_group.iter() if _local(e.tag) == "g" and "note" in e.get("class", "").split()]
        if len(note_groups) != len(shapes):
            raise ValueError(f"rendered staff {staff_n} has {len(note_groups)} notes, expected {len(shapes)}")
        for note_group, (shape, white, direction) in zip(note_groups, shapes):
            head_group = next((e for e in note_group if _local(e.tag) == "g" and "notehead" in e.get("class", "").split()), None)
            use = next((e for e in head_group if _local(e.tag) == "use"), None) if head_group is not None else None
            if use is None:
                raise ValueError("rendered note has no replaceable notehead glyph")
            transform = use.get("transform", "")
            head_group.remove(use)
            code = next(k for k, v in smufl.items() if v == (shape, white, direction))
            replacement = ET.Element(qsvg("use"), {xlink_href: "#shape-" + code, "transform": transform,
                                                    "data-shape": shape, "data-smufl": "U+" + code})
            head_group.append(replacement)
    font.close()
    return ET.tostring(svg_root, encoding="unicode")


def main():
    from copisteria.shapenotes import transform
    p = argparse.ArgumentParser()
    p.add_argument("--out", type=Path, default=Path("out/satb"))
    a = p.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    plain = a.out / "satb.musicxml"
    score().write(plain, encoding="utf-8", xml_declaration=True)
    shaped = a.out / "satb.shapes.musicxml"
    transform(plain)[0].write(shaped, encoding="utf-8", xml_declaration=True)
    render(plain, a.out / "satb")
    render(shaped, a.out / "satb.shapes")
    print(plain)


if __name__ == "__main__":
    main()
