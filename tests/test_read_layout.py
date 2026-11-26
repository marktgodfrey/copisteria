import torch

from copisteria import front, read
from copisteria.model import EvidenceNet
from copisteria.vocab import CLS_ID

from .test_front_write import det, staff_row


def _model():
    torch.manual_seed(7)
    return EvidenceNet(d=16, layers=1, heads=2, ff=32, drop=0).eval()


def test_read_layout_matches_read_and_reads_appended_note_without_rebuilding(monkeypatch):
    dets = staff_row(100, [0, 200]) + [det("note_quarter", (45, 115, 55, 125), staff_position=0)]
    model = _model()

    ordinary = read.read(dets, 240, 300, model, attention=False)
    L = front.build(dets, 240, 300)
    fixed = read.read_layout(L, model, attention=False)
    assert fixed.tok == ordinary.tok
    assert fixed.layout is L

    # Reading is observational: it preserves existing symbols, bar membership and column indexing.
    before = [(s.i, s.cls, s.staff, s.bar, s.box) for s in L.syms]
    bars = [list(st.bars) for st in L.staves]
    columns = [[list(c) for c in sy.columns] for sy in L.systems]

    prior_note = next(s for s in L.syms if s.fam == "note")
    appended_i = len(L.syms)
    L.syms.append(front.Sym(
        i=appended_i, cls="note_quarter", post={CLS_ID["note_quarter"]: 1.0}, p=0.9, n=1,
        box=(75, 115, 85, 125), attrs={"staff_position": "2"}, attr_p={"staff_position": 0.9},
        staff=prior_note.staff, bar=prior_note.bar,
    ))

    def unexpected_build(*args, **kwargs):
        raise AssertionError("read_layout must not rebuild the supplied layout")

    monkeypatch.setattr(front, "build", unexpected_build)
    appended = read.read_layout(L, model, attention=False)
    assert appended.layout is L
    assert appended_i in appended.tok
    assert appended.tok[appended_i]["cls"]["v"] in {"note_quarter", "note_half", "note_eighth", "note_whole"}
    assert [(s.i, s.cls, s.staff, s.bar, s.box) for s in L.syms[:-1]] == before
    assert [list(st.bars) for st in L.staves] == bars
    assert [[list(c) for c in sy.columns] for sy in L.systems] == columns
