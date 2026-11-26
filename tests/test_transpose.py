import xml.etree.ElementTree as ET

import pytest

from copisteria.transpose import key_info, parse_key, transpose


def score(step="D", octave=4, alter=None, accidental=None):
    root = ET.Element("score-partwise")
    part = ET.SubElement(root, "part")
    measure = ET.SubElement(part, "measure")
    attrs = ET.SubElement(measure, "attributes")
    key = ET.SubElement(attrs, "key")
    ET.SubElement(key, "fifths").text = "-1"
    ET.SubElement(key, "mode").text = "major"
    note = ET.SubElement(measure, "note")
    pitch = ET.SubElement(note, "pitch")
    ET.SubElement(pitch, "step").text = step
    if alter is not None:
        ET.SubElement(pitch, "alter").text = str(alter)
    ET.SubElement(pitch, "octave").text = str(octave)
    ET.SubElement(note, "duration").text = "3"
    ET.SubElement(note, "tie", type="start")
    ET.SubElement(note, "notehead", smufl="noteheadDiamondBlack").text = "diamond"
    if accidental is not None:
        ET.SubElement(note, "accidental").text = accidental
    return ET.ElementTree(root)


def pitch(tree):
    node = next(e for e in tree.getroot().iter() if e.tag == "pitch")
    return (node.findtext("step"), node.findtext("alter"), node.findtext("octave"))


def key(tree):
    node = next(e for e in tree.getroot().iter() if e.tag == "key")
    return int(node.findtext("fifths")), node.findtext("mode")


def test_key_tables_and_parse():
    assert key_info(-7, "major") == {"step": "C", "alter": -1, "name": "Cb"}
    assert key_info(7, "minor") == {"step": "A", "alter": 1, "name": "A#m"}
    assert parse_key("F#m") == (3, "minor")
    assert parse_key("C♯ major") == (7, "major")
    assert parse_key("D♭") == (-5, "major")
    assert parse_key("A♭ minor") == (-7, "minor")
    with pytest.raises(ValueError):
        parse_key("G##")


def test_d_minor_to_f_sharp_minor_and_key():
    source = score("D", 4)
    source.find(".//mode").text = "minor"
    out = transpose(source, 4, 2, fifths_delta=4)
    assert key(out) == (3, "minor")
    assert pitch(out) == ("F", "1", "4")
    assert pitch(source) == ("D", None, "4")


def test_sharp_spelling_natural_flat_and_enharmonic_negative():
    assert pitch(transpose(score("C", 4, alter=1), 4, 2)) == ("E", "1", "4")  # C# -> E#
    assert pitch(transpose(score("B", 4, alter=-1, accidental="flat"), 4, 2)) == ("D", None, "5")
    assert pitch(transpose(score("C", 4), -1, -1)) == ("B", None, "3")


def test_octave_crossing_and_preservation_and_accidental_remap():
    source = score("B", 4, alter=1, accidental="sharp")
    out = transpose(source, 2, 1)
    assert pitch(out) == ("C", "2", "5")
    note = next(e for e in out.getroot().iter() if e.tag == "note")
    assert note.findtext("accidental") == "double-sharp"
    assert note.findtext("duration") == "3"
    assert note.find("tie").get("type") == "start"
    assert note.find("notehead") is None


def test_rejects_key_overflow_and_double_accidental_limit():
    with pytest.raises(ValueError):
        transpose(score(), 0, 0, fifths_delta=-7)
    with pytest.raises(ValueError):
        transpose(score("C", 4), 3, 0)
