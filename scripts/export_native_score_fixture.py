"""Save the gallery reader's intermediate data as a native-port parity oracle."""
import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps


def export(page, out, models, detection_json=None):
    from copisteria import features, front, write
    from copisteria.coreml_runtime import CoreMLDetector, CoreMLEvidence
    from copisteria.detect import imgsz_for, measure_space, staff_space
    from copisteria.revise import read_revised
    from copisteria.vision.page.staves import find_staves
    from copisteria.vocab import CLASSES
    import torch
    torch.set_num_threads(4)
    out.mkdir(parents=True, exist_ok=True)
    image = ImageOps.exif_transpose(Image.open(page)).convert('L')
    image.save(out / 'page.png')
    layout_image = Image.fromarray(front.clean_page(np.asarray(image)))
    if detection_json:
        data = json.loads(detection_json.read_text())
        if isinstance(data, list):
            dets = data
        else:
            detector = CoreMLDetector.__new__(CoreMLDetector)
            manifest = json.loads((models / 'manifest.json').read_text())['detector']
            from copisteria.detector.small.data import ATTR_OFFSETS, ATTR_SIZES
            from copisteria.detector.small.export import ATTRS
            from copisteria.detector.small import models as M
            detector.classes = manifest['classes']
            detector.attr_cls = [c.partition('_')[0] in M.ATTR_CLASS_PREFIXES for c in detector.classes]
            detector.slices = {a: (ATTR_OFFSETS[a], ATTR_SIZES[a]) for a in ATTRS}
            detector.vocab = manifest['attributes']
            d = data['detections']
            converted = {'attrs': torch.tensor([v['attributes'] for v in d]),
                         'boxes': torch.tensor([v['box'] for v in d]),
                         'scores': torch.tensor([v['score'] for v in d]),
                         'cls': torch.tensor([v['classIndex'] for v in d])}
            dets = detector._records(converted, 1)
    else:
        detector = CoreMLDetector(models)
        arr, scale = detector.prepare(image, 2048)
        dets = detector.run_array(arr, scale)
        size = imgsz_for(staff_space(find_staves(image).spacing, measure_space(dets)), max(image.size))
        if size != 2048:
            arr, scale = detector.prepare(image, size)
            dets = detector.run_array(arr, scale)
    (out / 'detections.json').write_text(json.dumps(dets))
    layout = front.build(dets, image.width, image.height, image=layout_image)
    arrays = features.page_arrays(layout)
    evidence = CoreMLEvidence(models)
    reading = read_revised(dets, image.width, image.height, evidence, attention=False, image=layout_image)
    # Revision can alter structure. Preserve the first-pass arrays separately.
    payload = {
        'width': image.width, 'height': image.height, 'classes': CLASSES,
        'symbols': [s.to_dict() for s in layout.syms],
        'staves': [vars(s) for s in layout.staves], 'systems': [vars(s) for s in layout.systems],
        'arrays': {k: v.tolist() for k, v in arrays.items()},
        'reading': reading.tok,
    }
    (out / 'oracle.json').write_text(json.dumps(payload))
    transcription = write.write(reading, image=layout_image)
    (out / 'transcription.musicxml').write_text(transcription)
    from copisteria.registers import arrange_for_singing
    from copisteria.shapenotes import transform
    import xml.etree.ElementTree as ET
    arranged, report = arrange_for_singing(out / 'transcription.musicxml', preserve_ambiguous_chords=True)
    shaped, _ = transform(ET.tostring(arranged.getroot(), encoding='utf-8'))
    shaped.write(out / 'score.shapes.musicxml', encoding='utf-8', xml_declaration=True)
    (out / 'arrangement.json').write_text(json.dumps(report, indent=2))
    print(json.dumps({'staves': len(layout.staves), 'systems': len(layout.systems), 'tokens': len(reading.tok), 'out': str(out)}))


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('page', type=Path)
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--models', type=Path, default=Path('out/coreml'))
    p.add_argument('--detection-json', type=Path)
    a = p.parse_args()
    export(a.page, a.out, a.models, a.detection_json)
