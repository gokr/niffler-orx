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
with tempfile.TemporaryDirectory(dir='var') as work:
    root = Path(work).resolve()
    for i, colour in enumerate([(0, 0, 0), (40, 40, 40)]):
        Image.new('RGB', (8, 6), colour).save(root / f'f{i}.png')
    sheet = main(dict(cwd=str(root), frames=['f0.png', 'f1.png'], columns=2, labels=False))
    assert sheet['size'] == [16, 6] and sheet['rows'] == 1
    assert Image.open(root / sheet['image']).size == (16, 6)
    assert json.loads((root / sheet['metadata']).read_text())['columns'] == 2
    for bad in [dict(frames=[]), dict(frames=['f0.png', '../a.png']), dict(frames=['f0.png'], columns=0)]:
        try:
            main(dict(cwd=str(root), **bad))
            raise AssertionError(bad)
        except (ValueError, OSError):
            pass

with tempfile.TemporaryDirectory(dir='var') as work:
    root = Path(work).resolve()
    Image.new('RGB', (32, 32), (0, 0, 30)).save(root / 'shot.png')
    geometry = {
        'viewports': [{'name': 'Main', 'enabled': True, 'bounds': [0, 0, 32, 32],
                       'cameraPosition': [16.0, 8.0, -10.0]}],
        'objects': [{'name': 'Hero', 'enabled': True,
                     'bounds': {'corners': [], 'center': [16.0, 16.0, 0.0],
                                'screen': {'Main': [[8, 8, 0], [24, 8, 0], [24, 24, 0], [8, 24, 0]]}},
                     'shapes': [{'type': 'sphere', 'center': [16.0, 16.0, 0.0],
                                 'radius': 5, 'screen': {'Main': [16.0, 16.0, 0.0]}}]}]}
    over = main(dict(cwd=str(root), source='shot.png', geometry=geometry, labels=True))
    drawn = Image.open(root / over['image']).convert('RGB')
    assert over['drawn'] >= 3 and drawn.getpixel((8, 8)) != (0, 0, 30)
    assert over['overlay'] == {'viewports': True, 'bounds': True, 'labels': True}
    assert Image.open(root / 'shot.png').getpixel((8, 8)) == (0, 0, 30)  # source untouched
    hidden = main(dict(cwd=str(root), source='shot.png', geometry=geometry,
                       viewports=False, bounds=False, labels=False))
    assert hidden['drawn'] == 1
    try:
        main(dict(cwd=str(root), source='shot.png', geometry='bad'))
        raise AssertionError('bad geometry accepted')
    except ValueError:
        pass
print('Image thresholds, masks, sheets, overlays and path checks passed')
