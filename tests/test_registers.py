import xml.etree.ElementTree as ET

import pytest

from copisteria.registers import fit_registers


def score(voices, fifths=-1, mode=None):
    root = ET.Element("score-partwise")
    listing = ET.SubElement(root, "part-list")
    for index, (name, pitches) in enumerate(voices.items(), 1):
        identifier = f"P{index}"
        sp = ET.SubElement(listing, "score-part", id=identifier)
        ET.SubElement(sp, "part-name").text = name
        part = ET.SubElement(root, "part", id=identifier)
        measure = ET.SubElement(part, "measure", number="1")
        attributes = ET.SubElement(measure, "attributes")
        ET.SubElement(attributes, "divisions").text = "1"
        key = ET.SubElement(attributes, "key")
        ET.SubElement(key, "fifths").text = str(fifths)
        if mode:
            ET.SubElement(key, "mode").text = mode
        for text in pitches.split():
            note = ET.SubElement(measure, "note")
            pitch = ET.SubElement(note, "pitch")
            ET.SubElement(pitch, "step").text = text[0]
            if "#" in text:
                ET.SubElement(pitch, "alter").text = "1"
            ET.SubElement(pitch, "octave").text = text[-1]
            ET.SubElement(note, "duration").text = "1"
            ET.SubElement(note, "type").text = "quarter"
            ET.SubElement(note, "notehead").text = "normal"
    return ET.ElementTree(root)


def minor_example(mode=None):
    return score({"Treble": "F4 A4 D5 E4 F4", "Alto": "A4 D5 C#5 G5 A4",
                  "Tenor": "D4 F4 G4 D5 C#4 D4", "Bass": "D3 A2 G3 D3"}, mode=mode)


def midi_notes(tree):
    natural = {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11}
    return [[12 * (int(n.findtext("pitch/octave")) + 1) + natural[n.findtext("pitch/step")]
             + int(n.findtext("pitch/alter", "0")) for n in part.findall("measure/note")]
            for part in tree.getroot().findall("part")]


def test_tenor_led_policy_reproduces_f_sharp_minor_and_low_alto():
    source = minor_example()
    result, report = fit_registers(source)
    assert report["source_key"] == "Dm"
    assert report["target_key"] == "F#m"
    assert report["ranges"]["Tenor"] == ["E#4", "F#5"]
    assert report["ranges"]["Alto"] == ["C#4", "B4"]
    assert report["octave_adjustments"]["Alto"] == -1
    assert report["tenor_below_E4"] == 0
    assert report["tenor_above_F5"] == 0
    assert not report["explicit_target"]
    assert not report["mode_needs_review"]
    for part, before, after in zip(("Treble", "Alto", "Tenor", "Bass"), midi_notes(source), midi_notes(result)):
        expected = report["semitones"] + 12 * report["octave_adjustments"][part]
        assert [b - a for a, b in zip(before, after)] == [expected] * len(before)
    assert source.getroot().findtext("part/measure/attributes/key/fifths") == "-1"
    assert result.getroot().findtext("part/measure/attributes/key/fifths") == "3"
    assert result.getroot().findtext("part/measure/attributes/key/mode") == "minor"
    assert {(k.findtext("fifths"), k.findtext("mode")) for k in result.getroot().findall(".//key")} == {("3", "minor")}


def test_key_selection_ignores_song_identity():
    source = minor_example()
    _, expected = fit_registers(source)
    work = ET.SubElement(source.getroot(), "work")
    ET.SubElement(work, "work-title").text = "A completely different song"
    _, actual = fit_registers(source)
    assert actual == expected


def test_namespaced_musicxml_uses_the_same_rules():
    source = minor_example()
    _, expected = fit_registers(source)
    namespace = "{http://www.musicxml.org/ns/musicxml}"
    for element in source.getroot().iter():
        element.tag = namespace + element.tag
    result, actual = fit_registers(source)
    assert actual == expected
    assert all(k.findtext(namespace + "mode") == "minor"
               for k in result.getroot().iter(namespace + "key"))


def test_explicit_correction_overrides_wrong_mode_and_is_reproducible():
    result, report = fit_registers(minor_example("major"), target_key="F#m", source_mode="minor",
                                   fixed_octaves={"Alto": -1})
    assert report["explicit_target"]
    assert report["ranges"]["Alto"] == ["C#4", "B4"]
    assert all(k.findtext("mode") == "minor" for k in result.getroot().findall(".//key"))


def test_other_songs_are_not_forced_to_f_sharp_minor():
    source = score({"Treble": "G4 C5", "Alto": "D5 F5 E5", "Tenor": "E4 E5 C5",
                    "Bass": "C3 G3 C3"}, fifths=0, mode="major")
    _, report = fit_registers(source)
    assert report["target_key"] == "C"
    assert report["octave_adjustments"]["Alto"] == -1
    assert report["tenor_below_E4"] == 0


def test_uncertain_mode_is_reported_and_mode_change_is_rejected():
    source = score({"Treble": "C5", "Alto": "E4", "Tenor": "G4", "Bass": "D3"}, fifths=0)
    _, report = fit_registers(source)
    assert report["mode_needs_review"]
    with pytest.raises(ValueError, match="preserve the source mode"):
        fit_registers(source, target_key="F#m", source_mode="major")
