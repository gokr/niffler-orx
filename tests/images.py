"""Offline tests: python3 tests/images.py"""
import json
import os
import sys
import tempfile
from pathlib import Path
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'orx'))
from images import main

with tempfile.TemporaryDirectory(dir='var') as work:
    root = Path(work).resolve()
    im = Image.new('RGB', (10, 10))
    im.save(root / 'a.png')
    im.putpixel((0, 0), (0, 12, 0))
    im.save(root / 'b.tga')
    im.convert('L').save(root / 'mask.png')
    Image.new('RGB', (1, 1)).save(root / 'small.png')
    Image.new('L', (10, 10), 255).save(root / 'all.png')
    (root / 'symlink.png').symlink_to('a.png')
    os.mkfifo(root / 'pipe.png')

    def compare(**kwargs):
        return main(dict(cwd=str(root), baseline='a.png', actual='b.tga') | kwargs)

    result = compare()
    assert result['changed'] == 1 and not result['passed'] and result['maxDelta'] == 12
    assert json.loads((root / result['metadata']).read_text()) == result
    assert compare(maxChanged=1)['passed'] and compare(tolerance=12)['passed']
    assert not compare(tolerance=11)['passed']
    masked = compare(mask='mask.png')
    assert masked['passed'] and masked['compared'] == 99
    for bad in [dict(actual=name) for name in ['../a.png', '/a.png', 'symlink.png', 'pipe.png', 'small.png']] + [dict(mask='all.png'), dict(tolerance=-1)]:
        try:
            compare(**bad)
            raise AssertionError(bad)
        except (ValueError, OSError):
            pass
    try:
        main(dict(cwd=str(root), source='a.png', since=2**63))
        raise AssertionError('stale image accepted')
    except ValueError:
        pass
print('Image thresholds, masks, metadata and path checks passed')
