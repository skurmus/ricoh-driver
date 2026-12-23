"""Runs the built command against a fake printer on this Mac. Usage: python3 tests/test.py PATH_TO_ricoh"""
import base64, os, signal, socket, struct, subprocess, sys, tempfile, threading, time

BINARY = sys.argv[1]
OK = b's' + bytes(7)
# Settings block recorded from Ricoh's own library (300 dpi, A4, color). Bytes 12 to 19 are its timestamp.
RICOH = bytes.fromhex('000000000000000000000000ea070c171213b40034210000aa2d000081ffffff7f0000000100000081ffffff7f000000010000000000000007000000ec1300004ffcffffe8030000040000001800000000000000000000002c0100002c0100000000000000000000c0090000b40d0000000000000000000000000000000000000000000000000000000000000100000000000000010000000000000000000000')


def read(c, n):
    b = b''
    while len(b) < n:
        d = c.recv(n - len(b))
        if not d: raise EOFError
        b += d
    return b


def fake(server, mode, log):
    refused = False
    while True:
        try: c, _ = server.accept()
        except OSError: return
        try:
            while True:
                h = read(c, 8); op = h[1:2].decode(); log.append(op)
                if op == 'l' and mode == 'busy' and not refused:
                    refused = True; c.sendall(b's\x02\x04' + bytes(5)); break
                if op == 'i':
                    p = read(c, 160); log.append(p); c.sendall(OK)
                    w, rows = struct.unpack('<2I', p[104:112])
                    line = bytes([255, 0, 0]) * (w // 2) + bytes([0, 0, 255]) * (w // 2)
                    page = line * rows
                    if mode == 'drop': c.sendall(b'd' + bytes(3) + struct.pack('<I', 32768) + page[:100]); break
                    aborted = False
                    for o in range(0, len(page), 32768):
                        k = page[o:o + 32768]; c.sendall(b'd' + bytes(3) + struct.pack('<I', len(k)) + k)
                        if mode == 'slow':
                            time.sleep(.02); c.setblocking(False)
                            try: aborted = c.recv(8, socket.MSG_PEEK)[:2] == b'Sa'
                            except BlockingIOError: pass
                            c.setblocking(True)
                            if aborted: break
                    if not aborted: c.sendall(OK)
                elif op != 'a': c.sendall(OK)
        except (EOFError, OSError): pass
        c.close()


def scan(mode, *args, interrupt=None):
    log = []
    def start():
        server.append(socket.create_server(('127.0.0.1', 53010)))
        threading.Thread(target=fake, args=(server[0], mode, log), daemon=True).start()
    server = []
    if mode == 'asleep': threading.Timer(1.5, start).start()  # connections are refused until then
    else: start()
    p = subprocess.Popen([BINARY, '--host', '127.0.0.1', 'scan', *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if interrupt: time.sleep(interrupt); p.send_signal(signal.SIGINT)
    out = p.communicate(timeout=40)[0]; time.sleep(.2)
    while not server: time.sleep(.1)
    server[0].close()
    return p.returncode, out, log


def size(path):
    out = subprocess.run(['sips', '-g', 'pixelWidth', '-g', 'pixelHeight', '-g', 'dpiWidth', path], capture_output=True, text=True).stdout
    return [float(l.split()[-1]) for l in out.splitlines()[1:]]


def check(name, ok, info=''):
    print('ok  ' if ok else 'FAIL', name, '' if ok else info); results.append(ok)


results = []
with tempfile.TemporaryDirectory() as t:
    f = lambda n: os.path.join(t, n)
    code, out, log = scan('ok', '--dpi', '300', f('a.png'))
    check('300 dpi scan', code == 0 and size(f('a.png')) == [2481, 3507, 300], out + str(size(f('a.png'))))
    sent = log[2]
    check('settings match Ricoh', [i for i in range(160) if sent[i] != RICOH[i] and not 12 <= i < 20] == [], sent.hex())
    check('lock, scan, unlock order', [x for x in log if isinstance(x, str)] == ['l', 'i', 'u'], log)
    code, out, log = scan('busy', '--dpi', '75', f('b.jpg'))
    check('busy retry, 75 dpi resized locally', code == 0 and size(f('b.jpg'))[:2] == [620, 876] and struct.unpack('<I', log[3][88:92])[0] == 300, out + str(size(f('b.jpg'))))
    code, out, log = scan('ok', f('c.pdf'))
    check('PDF page is A4', code == 0 and [round(x / 10) for x in size(f('c.pdf'))[:2]] == [60, 84], out + str(size(f('c.pdf'))))
    code, out, log = scan('ok', '--dpi', '600', f('d.jpg'))
    check('600 dpi scan', code == 0 and struct.unpack('<I', log[2][88:92])[0] == 600, out)
    code, out, log = scan('slow', f('e.jpg'), interrupt=2)
    check('Ctrl-C aborts and unlocks', code == 1 and log[-2:] == ['a', 'u'] and not os.path.exists(f('e.jpg')), out + str(log[-3:])[-200:])
    code, out, log = scan('drop', f('g.jpg'))
    check('dropped connection reports an error', code == 1 and not os.path.exists(f('g.jpg')), out)

    code, out, log = scan('asleep', f('h.jpg'))
    check('sleeping scanner is retried', code == 0 and os.path.exists(f('h.jpg')), out)

raw = bytearray(108); raw[0] = 0x80 | 63; raw[9] = 0x81
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.bind(('127.0.0.1', 0)); asked = []
def snmp():
    q, a = u.recvfrom(999); asked.append(q)
    u.sendto(b'\x30\x82\x00\xff\x02\x01\x00MFG:RICOH;MDL:SP 150SUw;STS:' + base64.b64encode(raw) + b';', a)
threading.Thread(target=snmp, daemon=True).start()
out = subprocess.run([BINARY, '--host', '127.0.0.1', 'status'], env={**os.environ, 'RICOH_SNMP_PORT': str(u.getsockname()[1])}, capture_output=True, text=True).stdout
check('status and toner decoding', out == 'State: Toner low\nToner: 63%\n', out)
check('SNMP request is exact', asked and asked[0].hex() == '302d020100' '04067075626c6963' 'a020' '020101020100020100' '30153013'
      '060f2b0601040181cd1a560a01010101000500', asked)
p = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); p.bind(('127.0.0.1', 0)); port = p.getsockname()[1]; p.close()
def wake():
    global u
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.bind(('127.0.0.1', port)); snmp()
waker = threading.Timer(1.5, wake); waker.daemon = True; waker.start()
out = subprocess.run([BINARY, '--host', '127.0.0.1', 'status'], env={**os.environ, 'RICOH_SNMP_PORT': str(port)}, capture_output=True, text=True)
check('sleeping printer status is retried', out.stdout == 'State: Toner low\nToner: 63%\n', out)
sys.exit(not all(results))
