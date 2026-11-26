import xml.etree.ElementTree as ET

import pytest

from copisteria.shapenotes import transform


NS = "http://www.musicxml.org/ns/musicxml"
Q = lambda name: f"{{{NS}}}{name}"


def score(body: str) -> bytes:
    return f'''<score-partwise xmlns="{NS}" version="4.0">
      <part-list><score-part id="P1"><part-name>SATB</part-name></score-part></part-list>
      <part id="P1">{body}</part>
    </score-partwise>'''.encode()


def note(step: str, extra: str = "", staff: int = 1) -> str:
    return f"<note>{extra}<pitch><step>{step}</step><octave>4</octave></pitch><duration>1</duration><voice>1</voice><staff>{staff}</staff></note>"


def shapes(tree):
    return [n.find(Q("notehead")).text for n in tree.getroot().iter(Q("note"))
            if n.find(Q("pitch")) is not None]


def test_missing_key_assumes_c_major_and_modifies_only_pitched_notes():
    xml = score(f'''<measure number="1"><attributes><divisions>1</divisions></attributes>
      {note("C", '<grace/><chord/>')}<note><rest/><duration>1</duration><voice>1</voice></note>
      {note("B", '<accidental>sharp</accidental>')}<note><unpitched><display-step>C</display-step><display-octave>4</display-octave></unpitched><duration>1</duration></note>
      </measure>''')
    tree, assumed = transform(xml)
    assert assumed
    ns = tree.getroot().find(".//" + Q("note"))
    assert ns.find(Q("grace")) is not None and ns.find(Q("chord")) is not None
    assert shapes(tree) == ["fa", "mi"]  # the sharp does not alter its diatonic shape
    assert tree.getroot().tag == Q("score-partwise")


def test_key_changes_apply_in_order_and_existing_notehead_attributes_survive():
    xml = score(f'''<measure number="1"><attributes><key><fifths>2</fifths><mode>major</mode></key></attributes>
      {note("D", '<notehead parentheses="yes">diamond</notehead>')}{note("C")}</measure>
      <measure number="2"><attributes><key><fifths>-1</fifths><mode>major</mode></key></attributes>{note("F")}</measure>''')
    tree, assumed = transform(xml)
    assert not assumed
    assert shapes(tree) == ["fa", "mi", "fa"]  # D major tonic D; then F major tonic F
    head = tree.getroot().find(".//" + Q("notehead"))
    assert head.get("parentheses") == "yes"
    assert head.text == "fa"
    note_el = tree.getroot().find(".//" + Q("note"))
    names = [e.tag.split("}")[-1] for e in note_el]
    assert names.index("notehead") < names.index("staff")


def test_natural_minor_uses_relative_major_shape_pattern():
    xml = score(f'''<measure number="1"><attributes><key><fifths>0</fifths><mode>minor</mode></key></attributes>
      {''.join(note(s) for s in 'ABCDEFG')}</measure>''')
    tree, _ = transform(xml)
    assert shapes(tree) == ["la", "mi", "fa", "so", "la", "fa", "so"]


def test_numbered_staff_keys_are_independent_and_inherited():
    xml = score(f'''<measure number="1"><attributes><key number="1"><fifths>0</fifths><mode>major</mode></key>
      <key number="2"><fifths>2</fifths><mode>major</mode></key></attributes>
      {note("C", staff=1)}{note("C", staff=2)}</measure>
      <measure number="2">{note("D", staff=1)}{note("D", staff=2)}</measure>''')
    tree, assumed = transform(xml)
    assert not assumed
    assert shapes(tree) == ["fa", "mi", "so", "fa"]


def test_satb_parts_keep_independent_keys_on_shared_staff_numbers():
    parts = []
    for part_id, fifths in zip(("S", "A", "T", "B"), (0, 1, -1, 2)):
        parts.append(f'<part id="{part_id}"><measure number="1"><attributes><key><fifths>{fifths}</fifths>'
                     f'</key></attributes>{note("C")}</measure></part>')
    body = ''.join(f'<score-part id="{p}"><part-name>{p}</part-name></score-part>' for p in "SATB")
    xml = (f'<score-partwise xmlns="{NS}"><part-list>{body}</part-list>{"".join(parts)}</score-partwise>').encode()
    tree, _ = transform(xml)
    assert shapes(tree) == ["fa", "fa", "so", "mi"]


@pytest.mark.parametrize("key", ["<key><fifths>8</fifths><mode>major</mode></key>",
                                  "<key><fifths>0</fifths><mode>dorian</mode></key>",
                                  "<key><key-step>C</key-step><key-alter>0</key-alter></key>"])
def test_rejects_nontraditional_signatures_and_modes(key):
    with pytest.raises(ValueError):
        transform(score(f"<measure number='1'><attributes>{key}</attributes>{note('C')}</measure>"))


def test_explicit_override_and_requires_both_values():
    tree, assumed = transform(score(f"<measure number='1'>{note('A')}</measure>"), tonic="A", mode="minor")
    assert not assumed and shapes(tree) == ["la"]
    with pytest.raises(ValueError, match="supplied together"):
        transform(score(f"<measure number='1'>{note('C')}</measure>"), tonic="C")


def test_chord_grace_lyrics_and_namespace_survive_round_trip():
    xml = score(f'''<measure number="1"><attributes><key><fifths>0</fifths></key></attributes>
      <note><grace/><pitch><step>G</step><octave>4</octave></pitch><voice>1</voice><staff>1</staff>
      <lyric><syllabic>single</syllabic><text>Harbor</text></lyric></note>
      <note><chord/><pitch><step>E</step><octave>4</octave></pitch><duration>1</duration><voice>1</voice><staff>1</staff></note>
      </measure>''')
    tree, _ = transform(xml)
    rendered = ET.tostring(tree.getroot(), encoding="unicode")
    assert f'xmlns="{NS}"' in rendered
    assert "Harbor" in rendered and "<grace" in rendered and "<chord" in rendered
    assert shapes(tree) == ["so", "la"]


def test_old_explicit_glyph_does_not_override_new_shape():
    tree, _ = transform(score(f'''<measure number="1">{note("C", '<notehead smufl="noteheadBlack" parentheses="yes">normal</notehead>')}</measure>'''))
    head = tree.getroot().find(".//" + Q("notehead"))
    assert head.text == "fa"
    assert "smufl" not in head.attrib
    assert head.get("parentheses") == "yes"
