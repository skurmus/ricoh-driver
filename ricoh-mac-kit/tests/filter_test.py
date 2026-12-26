"""Checks the print converter. Usage: python3 tests/filter_test.py PATH_TO_pdf-compat   (needs only macOS tools)"""
import os, re, subprocess, sys, tempfile, zlib

def pdf(images):
    """One A4 page per entry: None is a text page, otherwise (filter name, image data)."""
    objects = ['<</Type/Catalog/Pages 2 0 R>>', None, '<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>']; kids = []
    for image in images:
        n = len(objects) + 1; kids.append(f'{n} 0 R')
        text = 'BT /F 30 Tf 90 700 Td (Hello) Tj ET' + (' q 300 0 0 300 90 200 cm /I Do Q' if image else '')
        objects += [f'<</Type/Page/Parent 2 0 R/MediaBox[0 0 595 842]/Contents {n + 1} 0 R/Resources<</Font<</F 3 0 R>>'
                    + (f'/XObject<</I {n + 2} 0 R>>' if image else '') + '>>>>', ('<<', text.encode())]
        if image: objects.append((f'<</Type/XObject/Subtype/Image/Width 64/Height 64/BitsPerComponent 8/ColorSpace/DeviceRGB/Filter/{image[0]}', image[1]))
    objects[1] = f'<</Type/Pages/Count {len(kids)}/Kids[{" ".join(kids)}]>>'
    out, places = b'%PDF-1.5\n', []
    for i, o in enumerate(objects, 1):
        places.append(len(out))
        body = o.encode() if isinstance(o, str) else f'{o[0]}/Length {len(o[1])}>>stream\n'.encode() + o[1] + b'\nendstream'
        out += f'{i} 0 obj\n'.encode() + body + b'\nendobj\n'
    start = len(out)
    out += f'xref\n0 {len(objects) + 1}\n0000000000 65535 f \n'.encode() + b''.join(f'{p:010} 00000 n \n'.encode() for p in places)
    return out + f'trailer<</Size {len(objects) + 1}/Root 1 0 R>>\nstartxref\n{start}\n%%EOF\n'.encode()

def run(data, as_file=False):
    args = [sys.argv[1], '1', 'user', 'title', '1', '']
    if as_file:
        with tempfile.NamedTemporaryFile(delete=False) as f: f.write(data)
        args.append(f.name)
    p = subprocess.run(args, input=b'' if as_file else data, capture_output=True)
    if as_file: os.unlink(f.name)
    return p.returncode, p.stdout, p.stderr.decode()

results = []
def check(name, ok, info=''): print('ok  ' if ok else 'FAIL', name, '' if ok else info); results.append(ok)

with tempfile.TemporaryDirectory() as t:
    raw = bytes([200, 30, 30]) * 4096
    open(t + '/a.ppm', 'wb').write(b'P6 64 64 255\n' + raw)
    subprocess.run(['sips', '-s', 'format', 'jp2', t + '/a.ppm', '--out', t + '/a.jp2'], capture_output=True, check=True)
    jp2 = ('JPXDecode', open(t + '/a.jp2', 'rb').read())
flat = ('FlateDecode', zlib.compress(raw))

for as_file in (False, True):
    data = pdf([None, flat]); code, out, err = run(data, as_file)
    check('ordinary PDF is unchanged, ' + ('file' if as_file else 'stdin'), code == 0 and out == data, err)
code, out, err = run(pdf([None, jp2, flat]))
check('JPEG 2000 is gone', code == 0 and b'JPXDecode' not in out and out.startswith(b'%PDF'), err)
check('only that page became an image', out.count(b'/Width 4958') == 1 and b'/Font' in out and '1 page(s)' in err, err)
check('all pages kept, A4', b'/Count 3' in out and len(re.findall(rb'/Type /Page\s[^s][^>]*?/MediaBox\s*\[0 0 595 842\]', out)) == 3, re.findall(rb'/MediaBox[^\]]*\]|/Count \d+', out))
code, out, err = run(b'not a pdf'); check('unreadable data is passed on', code == 0 and out == b'not a pdf', err)
check('empty job is an error', run(b'')[0] == 1)
sys.exit(not all(results))
