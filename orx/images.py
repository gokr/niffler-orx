"""Embedded by visual.nim. All image names are leaves of the approved cwd."""
import json
import os
import stat
import sys
import time
import uuid
from contextlib import contextmanager
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw

MAX_PIXELS = 12_000_000
MAX_OVERLAY_ITEMS = 600


@contextmanager
def directory(path):
    flags = os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY
    if not os.path.isabs(path) or '..' in Path(path).parts:
        raise ValueError('Expected absolute workspace directory')
    fd = os.open('/', flags)
    try:
        for part in Path(path).parts[1:]:
            child = os.open(part, flags, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


def load(root, name, since=None):
    if not isinstance(name, str):
        raise ValueError('Expected image filename')
    if name.startswith('./'):
        name = name[2:]
    if '/' in name or '\\' in name or not name.lower().endswith(('.png', '.tga')):
        raise ValueError('Expected a local PNG or TGA filename')
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open(name, flags, dir_fd=root), 'rb') as f:
        info = os.fstat(f.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_size > 64 << 20:
            raise ValueError('Expected a regular image up to 64 MiB')
        if since is not None and info.st_mtime_ns < since:
            raise ValueError('Refusing stale screenshot')
        with Image.open(f, formats=['PNG', 'TGA']) as im:
            if im.width * im.height > MAX_PIXELS:
                raise ValueError('Image exceeds 12 megapixels')
            im.load()
            if os.fstat(f.fileno()).st_mtime_ns != info.st_mtime_ns:
                raise OSError('Image changed while reading')
            return im.convert('RGB')


def save(root, im, meta):
    key = 'orx-' + uuid.uuid4().hex
    meta.update(image=key + '.png', metadata=key + '.json')
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
    with os.fdopen(os.open(meta['image'], flags, 0o600, dir_fd=root), 'wb') as f:
        im.info.clear()
        im.save(f, format='PNG')
    with os.fdopen(os.open(meta['metadata'], flags, 0o600, dir_fd=root), 'w') as f:
        json.dump(meta, f)
    return meta


def compare(root, args):
    a, b = (load(root, args[k]) for k in ('baseline', 'actual'))
    if a.size != b.size:
        raise ValueError('Image dimensions differ')
    tolerance = args.get('tolerance', 0)
    allowed = args.get('maxChanged', 0)
    if type(tolerance) is not int or not 0 <= tolerance <= 255 or type(allowed) is not int or allowed < 0:
        raise ValueError('Invalid tolerance or maxChanged')
    r, g, blue = ImageChops.difference(a, b).split()
    error = ImageChops.lighter(ImageChops.lighter(r, g), blue)
    pixels = a.width * a.height
    if 'mask' in args:
        red, green, blue = load(root, args['mask']).split()
        mask = ImageChops.lighter(ImageChops.lighter(red, green), blue)
        if mask.size != a.size:
            raise ValueError('Mask dimensions differ')
        mask = mask.point(lambda p: 255 if p else 0)
        pixels = mask.histogram()[0]
        if not pixels:
            raise ValueError('Mask excludes every pixel')
        error.paste(0, mask=mask)
    changed = sum(error.histogram()[tolerance + 1:])
    preview = error.point(lambda p: 255 if p > tolerance else 0)
    preview.thumbnail((640, 480), Image.Resampling.BOX)
    return save(root, preview, dict(ok=True, passed=changed <= allowed, changed=changed,
                                    compared=pixels, maxDelta=error.getextrema()[1],
                                    size=list(a.size), **args))


def contact_sheet(root, args):
    """Tile local PNG/TGA frames row-major with frame labels. No game needed."""
    names = args.get('frames')
    if not isinstance(names, list) or not 1 <= len(names) <= 64:
        raise ValueError('frames must list 1..64 local images')
    columns = args.get('columns', min(4, len(names)))
    if type(columns) is not int or columns < 1:
        raise ValueError('columns must be a positive integer')
    images = [load(root, name) for name in names]
    cell_w = max(im.width for im in images)
    cell_h = max(im.height for im in images)
    rows = (len(images) + columns - 1) // columns
    if cell_w * columns * cell_h * rows > MAX_PIXELS * 4:
        raise ValueError('Contact sheet too large')
    labels = args.get('labels', True)
    pad = 18 if labels else 0
    sheet = Image.new('RGB', (cell_w * columns, (cell_h + pad) * rows), (20, 20, 20))
    draw = ImageDraw.Draw(sheet)
    for i, im in enumerate(images):
        x = (i % columns) * cell_w
        y = (i // columns) * (cell_h + pad)
        if labels:
            draw.text((x + 2, y + 2), f'{i}: {names[i]}'[:64], fill=(235, 235, 235))
        sheet.paste(im, (x, y + pad))
    return save(root, sheet, dict(ok=True, size=list(sheet.size), frames=names,
                                  columns=columns, rows=rows,
                                  viewport=dict(x=0, y=0, width=sheet.width,
                                                height=sheet.height, scope='contact sheet')))


OVERLAY_COLORS = {
    'object': (90, 200, 255), 'body': (255, 170, 60), 'bounds': (120, 255, 120),
    'viewport': (255, 90, 220), 'camera': (255, 240, 90), 'label': (255, 255, 255),
}


def _draw_polyline(draw, points, color):
    pts = [tuple(p[:2]) for p in points if p]
    if len(pts) >= 2:
        draw.line(pts, fill=color, width=1)
    if len(pts) >= 3:
        draw.line(pts + [pts[0]], fill=color, width=1)


def overlay(root, args):
    """Draw optional ORX geometry onto a copy of a screenshot. Projection came
    from the game's own viewport and camera; nothing here guesses a transform."""
    source = args['source']
    geometry = args['geometry']
    im = load(root, source)
    if not isinstance(geometry, dict):
        raise ValueError('geometry must be an object')
    layer = Image.new('RGBA', im.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer, 'RGBA')
    drawn = 0
    labels = []

    def color(name):
        return OVERLAY_COLORS[name] + (210,)

    if args.get('viewports', True):
        for view in geometry.get('viewports', []):
            if not view.get('enabled', True):
                continue
            bounds = view.get('bounds')
            if bounds and len(bounds) == 4:
                x0, y0, x1, y1 = bounds
                draw.rectangle([x0, y0, x1 - 1, y1 - 1], outline=color('viewport'))
                drawn += 1
                if args.get('labels', False) and view.get('name'):
                    labels.append((x0 + 2, y0 + 2, view['name'], 'viewport'))
            cam = view.get('cameraPosition')
            if cam and len(cam) == 3:
                draw.line([cam[0] - 4, cam[1], cam[0] + 4, cam[1]], fill=color('camera'))
                draw.line([cam[0], cam[1] - 4, cam[0], cam[1] + 4], fill=color('camera'))
    for obj in geometry.get('objects', []):
        if drawn >= MAX_OVERLAY_ITEMS:
            break
        if not obj.get('enabled', True):
            continue
        bounds = obj.get('bounds')
        if bounds and args.get('bounds', True):
            for pts in bounds.get('screen', {}).values():
                _draw_polyline(draw, pts, color('bounds'))
            drawn += 1
            if args.get('labels', False) and obj.get('name'):
                center = bounds.get('center')
                if center:
                    labels.append((center[0], center[1], obj['name'], 'label'))
        for shape in obj.get('shapes', []):
            if drawn >= MAX_OVERLAY_ITEMS:
                break
            kind = shape.get('type')
            if kind == 'sphere':
                radius = shape.get('radius', 0)
                for p in shape.get('screen', {}).values():
                    if p:
                        draw.ellipse([p[0] - radius, p[1] - radius,
                                      p[0] + radius, p[1] + radius], outline=color('body'))
                        draw.line([p[0] - 3, p[1], p[0] + 3, p[1]], fill=color('body'))
                        draw.line([p[0], p[1] - 3, p[0], p[1] + 3], fill=color('body'))
                        drawn += 1
            elif kind in ('box', 'mesh', 'edge'):
                for pts in shape.get('screen', {}).values():
                    _draw_polyline(draw, pts, color('body'))
                    drawn += 1
    if args.get('labels', False):
        for x, y, text, kind in labels[:120]:
            if 0 <= x < im.width and 0 <= y < im.height:
                draw.text((int(x) + 2, int(y) + 1), text[:32], fill=color(kind))
    combined = Image.alpha_composite(im.convert('RGBA'), layer).convert('RGB')
    return save(root, combined, dict(ok=True, size=list(im.size), source=source,
                                     drawn=drawn,
                                     overlay={k: bool(args.get(k, True)) for k in
                                              ('viewports', 'bounds', 'labels')}))


def main(args):
    with directory(args.pop('cwd')) as root:
        if 'baseline' in args:
            return compare(root, args)
        if 'frames' in args:
            return contact_sheet(root, args)
        if 'geometry' in args:
            return overlay(root, args)
        deadline = time.monotonic() + 2
        while True:
            try:
                im = load(root, args['source'], args['since'])
                break
            except OSError:
                if time.monotonic() >= deadline:
                    raise
                time.sleep(.05)
        args.pop('since')
        return save(root, im, dict(ok=True, size=list(im.size),
                                   viewport=dict(x=0, y=0, width=im.width, height=im.height,
                                                 scope='full framebuffer'), **args))


if __name__ == '__main__':
    try:
        print(json.dumps(main(json.loads(sys.argv[1]))))
    except (OSError, ValueError, TypeError, Image.DecompressionBombError) as exc:
        print(json.dumps(dict(ok=False, error=str(exc))))
