import xml.etree.ElementTree as ET
from fractions import Fraction

import pytest

from copisteria.satb import arrange, choose_octave_shift


def _note(step, octave, duration=2, voice="1", staff=1, stem=None, extra=""):
    stem_xml = f"<stem>{stem}</stem>" if stem else ""
    return (f"<note>{extra}<pitch><step>{step}</step><octave>{octave}</octave></pitch>"
            f"<duration>{duration}</duration><voice>{voice}</voice><staff>{staff}</staff>{stem_xml}"
            f"<type>half</type></note>")


def _score(parts_xml, names):
    plist = "".join(f'<score-part id="P{i}"><part-name>{n}</part-name></score-part>'
                    for i, n in enumerate(names, 1))
    return (f'<score-partwise version="4.0"><work><work-title>Test</work-title></work>'
            f'<part-list>{plist}</part-list>{parts_xml}</score-partwise>').encode()


def _notes(tree, part_name):
    root = tree.getroot()
    pid = next(p.get("id") for p in root.iter() if p.tag.endswith("score-part") and
               p.findtext("part-name") == part_name)
    part = next(p for p in root if p.tag.endswith("part") and p.get("id") == pid)
    return [n for n in part.iter() if n.tag.endswith("note")]


def _positions(part):
    cursor = Fraction(0)
    result = []
    last = {}
    for item in part.find("measure"):
        tag = item.tag.split("}")[-1]
        if tag in ("backup", "forward"):
            d = Fraction(int(item.findtext("duration")), int(part.find("measure/attributes/divisions").text))
            cursor += d if tag == "forward" else -d
        elif tag == "note":
            voice = item.findtext("voice")
            chord = item.find("chord") is not None
            onset = last.get(voice, cursor) if chord else cursor
            result.append((onset, item.findtext("pitch/step"), item.findtext("voice")))
            duration = Fraction(int(item.findtext("duration")), int(part.find("measure/attributes/divisions").text))
            if not chord:
                last[voice] = onset
                cursor += duration
    return result


def test_two_staff_timeline_maps_source_tenor_to_treble_and_preserves_rhythm():
    part = f'''<part id="P1"><measure number="1"><attributes><divisions>2</divisions>
      <key number="1"><fifths>1</fifths><mode>major</mode></key><key number="2"><fifths>-1</fifths><mode>minor</mode></key>
      <time><beats>4</beats><beat-type>4</beat-type></time></attributes>
      {_note('C', 5, 2, '1', 1, 'up')}{_note('D', 5, 2, '1', 1, 'up')}
      <backup><duration>4</duration></backup>
      {_note('G', 4, 2, '2', 1, 'down')}{_note('A', 4, 2, '2', 1, 'down')}
      <backup><duration>4</duration></backup>
      {_note('C', 4, 2, '5', 2, 'up')}{_note('D', 4, 2, '5', 2, 'up')}
      <backup><duration>4</duration></backup>
      {_note('G', 2, 2, '6', 2, 'down')}{_note('A', 2, 2, '6', 2, 'down')}
      <barline location="right"><bar-style>light-heavy</bar-style></barline></measure></part>'''
    tree, report = arrange(_score(part, ["Piano"]))
    assert [n.findtext("pitch/step") for n in _notes(tree, "Treble")] == ["C", "D"]
    assert [n.findtext("pitch/step") for n in _notes(tree, "Alto")] == ["G", "A"]
    assert [n.findtext("pitch/step") for n in _notes(tree, "Tenor")] == ["C", "D"]
    assert [n.findtext("pitch/step") for n in _notes(tree, "Bass")] == ["G", "A"]
    parts = {p.findtext("part-name"): p.get("id") for p in tree.getroot().find("part-list")}
    treble = next(p for p in tree.getroot() if p.tag == "part" and p.get("id") == parts["Treble"])
    assert _positions(treble)[:2] == [(Fraction(0), "C", "1"), (Fraction(1), "D", "1")]
    for name in ("Treble", "Alto", "Tenor", "Bass"):
        notes = _notes(tree, name)
        assert all(n.find("staff") is None and n.findtext("voice") == "1" for n in notes)
        part = next(p for p in tree.getroot() if p.tag == "part" and p.get("id") == parts[name])
        clef = part.find("measure/attributes/clef")
        assert clef is not None
        expected_clef = ("F", "4") if name == "Bass" else ("G", "2")
        assert (clef.findtext("sign"), clef.findtext("line")) == expected_clef
        assert len([e for e in part.iter() if e.tag.endswith("clef")]) == 1
    assert all(len([e for e in part.iter() if e.tag.endswith("barline")]) == 1
               for part in tree.getroot() if part.tag.endswith("part"))
    assert report["layout"] == "two-staves-one-part"


def test_two_parts_single_staff_pairing_and_octave_optimizer():
    upper = f'<part id="P1"><measure number="1"><attributes><divisions>1</divisions></attributes>{_note("C", 5, 1, "1")}{_note("A", 4, 1, "2")}</measure></part>'
    lower = f'<part id="P2"><measure number="1"><attributes><divisions>1</divisions></attributes>{_note("C", 4, 1, "1")}{_note("G", 2, 1, "2")}</measure></part>'
    tree, report = arrange(_score(upper + lower, ["Upper", "Lower"]))
    assert report["layout"] == "two-parts-one-staff"
    assert [n.findtext("pitch/step") for n in _notes(tree, "Tenor")] == ["C"]
    assert [n.findtext("pitch/step") for n in _notes(tree, "Bass")] == ["G"]
    assert _notes(tree, "Treble")[0].findtext("pitch/octave") == "5"
    assert _notes(tree, "Tenor")[0].findtext("pitch/octave") == "5"
    assert report["octave_shifts"]["Tenor"] == report["octave_shifts"]["Alto"] == 0
    assert report["octave_shifts"]["Treble"] == 1  # C4 moves into a comfortable treble range
    assert report["octave_shifts"]["Bass"] == 1  # tie in ledger count; center-distance tie-break wins


def test_chord_pair_same_voice_splits_by_pitch_and_reports_fallback():
    pair = f'''<note><pitch><step>C</step><octave>5</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff><type>half</type></note>
      <note><chord/><pitch><step>G</step><octave>4</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff><type>half</type></note>'''
    source = _score(f'<part id="P1"><measure number="1"><attributes><divisions>1</divisions><staves>2</staves></attributes>{pair}</measure></part>', ["Piano"])
    tree, report = arrange(source, octave_shifts={"Treble": 0, "Alto": 0, "Tenor": 0, "Bass": 0})
    assert len(_notes(tree, "Tenor")) == len(_notes(tree, "Alto")) == 1
    assert _notes(tree, "Tenor")[0].find("chord") is None
    assert report["fallback_notes"] == 2
    assert any("fused chord" in x for x in report["ambiguities"])


def test_isolated_singletons_in_fused_staff_are_copied_as_reviewed_unisons():
    top_chord = '''<note><pitch><step>C</step><octave>5</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note>
      <note><chord/><pitch><step>G</step><octave>4</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note>'''
    bottom_chord = '''<note><pitch><step>C</step><octave>4</octave></pitch><duration>2</duration><voice>1</voice><staff>2</staff></note>
      <note><chord/><pitch><step>G</step><octave>3</octave></pitch><duration>2</duration><voice>1</voice><staff>2</staff></note>'''
    top_open = '<note><pitch><step>E</step><alter>-1</alter><octave>4</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note>'
    bottom_open = '<note><pitch><step>E</step><alter>-1</alter><octave>3</octave></pitch><duration>2</duration><voice>1</voice><staff>2</staff></note>'
    music = f'''<measure number="1"><attributes><divisions>2</divisions><staves>2</staves></attributes>
      {top_open}<note print-object="no"><rest/><duration>6</duration><voice>1</voice><staff>1</staff><type>whole</type><dot/></note>
      <backup><duration>8</duration></backup>
      {bottom_open}<note print-object="no"><rest/><duration>6</duration><voice>1</voice><staff>2</staff><type>whole</type><dot/></note>
      </measure><measure number="2">{top_chord}<backup><duration>2</duration></backup>{bottom_chord}</measure>
      <measure number="3">{_note("C", 5, 2, "1", 1, "up")}<backup><duration>2</duration></backup>
      {_note("G", 4, 2, "2", 1, "down")}<backup><duration>2</duration></backup>
      {_note("C", 4, 2, "1", 2, "up")}<backup><duration>2</duration></backup>
      {_note("G", 3, 2, "2", 2, "down")}</measure>'''
    source = _score(f'<part id="P1">{music}</part>', ["Choir"])
    tree, report = arrange(source, octave_shifts={name: 0 for name in ("Treble", "Alto", "Tenor", "Bass")})

    for part, octave in (("Tenor", "4"), ("Alto", "4"), ("Treble", "3"), ("Bass", "3")):
        opening = _notes(tree, part)[0]
        assert (opening.findtext("pitch/step"), opening.findtext("pitch/octave")) == ("E", octave)
        assert opening.findtext("pitch/alter") == "-1"
        divisions = int(next(p for p in tree.getroot() if p.tag == "part" and
                             p.get("id") == next(sp.get("id") for sp in tree.getroot().find("part-list")
                                                 if sp.findtext("part-name") == part))
                        .findtext("measure/attributes/divisions"))
        assert Fraction(int(opening.findtext("duration")), divisions) == Fraction(1)
    assert all(_positions(next(p for p in tree.getroot() if p.tag == "part" and
                               p.get("id") == next(sp.get("id") for sp in tree.getroot().find("part-list")
                                                   if sp.findtext("part-name") == name)))[0][0] == Fraction(0)
               for name in ("Tenor", "Alto", "Treble", "Bass"))
    assert report["fallback_notes"] == 6  # four fused chord members plus two inferred source events
    assert sum("copied to both lines as an inferred unison" in item for item in report["ambiguities"]) == 2


def test_visible_rest_overlapping_singleton_prevents_unison_inference():
    chord = '''<note><pitch><step>C</step><octave>5</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note>
      <note><chord/><pitch><step>G</step><octave>4</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note>'''
    music = f'''<measure number="1"><attributes><divisions>2</divisions><staves>2</staves></attributes>
      {_note("E", 4, 2, "1", 1)}<backup><duration>2</duration></backup>
      <note><rest/><duration>2</duration><staff>1</staff><stem>down</stem></note>
      <backup><duration>2</duration></backup>{_note("E", 3, 2, "1", 2)}</measure>
      <measure number="2">{chord}<backup><duration>2</duration></backup>{_note("C", 3, 2, "1", 2)}</measure>'''
    tree, report = arrange(_score(f'<part id="P1">{music}</part>', ["Choir"]),
                           octave_shifts={name: 0 for name in ("Treble", "Alto", "Tenor", "Bass")})
    assert [n.findtext("pitch/step") for n in _notes(tree, "Tenor") if n.find("pitch") is not None] == ["E", "C"]
    assert not any("inferred unison" in item for item in report["ambiguities"])


def test_explicit_two_voice_staff_does_not_infer_singleton_unisons():
    chord = '''<note><pitch><step>C</step><octave>5</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note>
      <note><chord/><pitch><step>G</step><octave>4</octave></pitch><duration>2</duration><voice>1</voice><staff>1</staff></note>'''
    music = f'''<measure number="1"><attributes><divisions>2</divisions><staves>2</staves></attributes>
      {_note("E", 4, 2, "1", 1)}{_note("D", 4, 2, "2", 1)}{_note("C", 3, 2, "1", 2)}</measure>
      <measure number="2">{chord}<backup><duration>2</duration></backup>{_note("C", 3, 2, "1", 2)}</measure>'''
    tree, report = arrange(_score(f'<part id="P1">{music}</part>', ["Choir"]),
                           octave_shifts={name: 0 for name in ("Treble", "Alto", "Tenor", "Bass")})
    assert [n.findtext("pitch/step") for n in _notes(tree, "Tenor")] == ["E", "C"]
    assert [n.findtext("pitch/step") for n in _notes(tree, "Alto")] == ["D", "G"]
    assert not any("inferred unison" in item for item in report["ambiguities"])


def test_ambiguous_chord_preservation_is_opt_in_and_keeps_all_notes():
    pitches = [("C", 4), ("E", 4), ("G", 4), ("B", 4)]
    chord = "".join(
        f'<note>{"<chord/>" if i else ""}<pitch><step>{step}</step><octave>{octave}</octave></pitch>'
        f'<duration>2</duration><voice>1</voice><staff>1</staff><type>half</type></note>'
        for i, (step, octave) in enumerate(pitches))
    source = _score(f'<part id="P1"><measure number="1"><attributes><divisions>1</divisions><staves>2</staves></attributes>{chord}</measure></part>', ["Piano"])
    with pytest.raises(ValueError, match="chord larger than two notes"):
        arrange(source)

    tree, report = arrange(source, preserve_ambiguous_chords=True,
                           octave_shifts={name: 0 for name in ("Treble", "Alto", "Tenor", "Bass")})
    upper, lower = _notes(tree, "Tenor"), _notes(tree, "Alto")
    assert len(upper) + len(lower) == 4
    assert len(upper) == len(lower) == 2
    assert sum(n.find("chord") is not None for n in upper) == 1
    assert sum(n.find("chord") is not None for n in lower) == 1
    assert report["fallback_notes"] == 4
    assert any("preserved ambiguous chord with 4 notes" in x for x in report["ambiguities"])


def test_two_voice_identity_survives_pitch_crossings_and_opposite_stems():
    music = f'''{_note("C", 5, 1, "1", 1, "up")}{_note("G", 4, 1, "1", 1, "up")}
      <backup><duration>2</duration></backup>{_note("A", 4, 1, "2", 1, "down")}
      {_note("D", 5, 1, "2", 1, "down")}'''
    source = _score(f'<part id="P1"><measure number="1"><attributes><divisions>1</divisions><staves>2</staves></attributes>{music}</measure></part>', ["Piano"])
    tree, _ = arrange(source, octave_shifts={name: 0 for name in ("Treble", "Alto", "Tenor", "Bass")})
    assert [n.findtext("pitch/step") for n in _notes(tree, "Tenor")] == ["C", "G"]
    assert [n.findtext("pitch/step") for n in _notes(tree, "Alto")] == ["A", "D"]


def test_durations_accidentals_ties_lyrics_rest_and_forward_gaps_survive():
    music = '''<note><pitch><step>F</step><alter>1</alter><octave>4</octave></pitch><duration>1</duration><tie type="start"/><voice>1</voice><staff>1</staff><type>quarter</type><dot/><notations><tied type="start"/></notations><lyric><text>Joy</text></lyric></note>
      <forward><duration>1</duration></forward><note><rest/><duration>2</duration><voice>2</voice><staff>1</staff><type>half</type></note>'''
    tree, _ = arrange(_score(f'<part id="P1"><measure number="1"><attributes><divisions>2</divisions><staves>2</staves></attributes>{music}</measure></part>', ["Piano"]),
                      octave_shifts={"Treble": 0, "Alto": 0, "Tenor": 0, "Bass": 0})
    treble = _notes(tree, "Tenor")[0]
    assert treble.findtext("pitch/alter") == "1" and treble.findtext("duration") == "1"
    assert treble.find("tie") is not None and treble.find("notations/tied") is not None
    assert treble.find("lyric/text").text == "Joy" and treble.find("dot") is not None
    assert any(e.tag.endswith("forward") for e in tree.getroot().iter())


def test_staff_specific_key_changes_inherit_by_source_staff():
    source = _score(f'''<part id="P1"><measure number="1"><attributes><divisions>1</divisions>
      <key number="1"><fifths>0</fifths></key><key number="2"><fifths>2</fifths></key></attributes>
      {_note("C", 5, 1, "1", 1)}{_note("C", 4, 1, "2", 2)}</measure>
      <measure number="2"><attributes><key number="2"><fifths>-1</fifths></key></attributes>
      {_note("C", 5, 1, "1", 1)}{_note("C", 4, 1, "2", 2)}</measure></part>''', ["Piano"])
    tree, _ = arrange(source)
    keys = {}
    for name in ("Treble", "Tenor"):
        pid = next(p.get("id") for p in tree.getroot().find("part-list") if p.findtext("part-name") == name)
        part = next(p for p in tree.getroot() if p.tag == "part" and p.get("id") == pid)
        keys[name] = [m.findtext("attributes/key/fifths") for m in part.findall("measure")]
    assert keys["Treble"] == ["2", "-1"]
    assert keys["Tenor"] == ["0", None]


def test_octave_optimizer_uses_range_and_tie_breaks():
    notes = [type("N", (), {"pitch": 21, "rest": False})(), type("N", (), {"pitch": 22, "rest": False})()]
    assert choose_octave_shift(notes, "Treble") == 2


@pytest.mark.parametrize("parts", ["", "<part id='P1'><measure/></part><part id='P2'><measure/><measure/></part>",
                                    "<part id='1'><measure/></part><part id='2'><measure/></part><part id='3'><measure/></part>"])
def test_rejects_unsupported_input_layouts(parts):
    with pytest.raises(ValueError):
        arrange(f"<score-partwise><part-list/>{parts}</score-partwise>".encode())


def test_missing_source_voice_gets_valid_musicxml_child_order():
    source = _score('''<part id="P1"><measure number="1"><attributes><staves>2</staves></attributes>
      <note><pitch><step>C</step><octave>5</octave></pitch><duration>1</duration><type>quarter</type>
      <lyric><text>Sing</text></lyric></note></measure></part>''', ["Choir"])
    tree, _ = arrange(source)
    note = _notes(tree, "Tenor")[0]
    order = [child.tag for child in note]
    assert order.index("duration") < order.index("voice") < order.index("type") < order.index("lyric")
