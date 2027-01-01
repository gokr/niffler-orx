"""Embedded by visual.nim. All image names are leaves of the approved cwd."""
import json
import os
import stat
import sys
import time
import uuid
from contextlib import contextmanager
from pathlib import Path

from PIL import Image, ImageChops

MAX_PIXELS = 12_000_000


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
                compared=pixels, maxDelta=error.getextrema()[1], size=list(a.size), **args))


def main(args):
    with directory(args.pop('cwd')) as root:
        if 'baseline' in args:
            return compare(root, args)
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
