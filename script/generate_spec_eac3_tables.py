#!/usr/bin/env python3
"""Extract only normative numerical tables. The ETSI PDF stays in memory."""
import hashlib
import io
import pathlib
import re
import subprocess
from pypdf import PdfReader

URL = "https://www.etsi.org/deliver/etsi_ts/102300_102399/102366/01.04.01_60/ts_102366v010401p.pdf"
raw = subprocess.run(["curl", "-A", "Mozilla/5.0", "-fsS", "--max-time", "40", URL], capture_output=True, check=True).stdout
reader = PdfReader(io.BytesIO(raw))

def page(number):
    return re.sub(r"0\s*[×x]\s*([0-9a-f]+)", r"0x\1", reader.pages[number - 1].extract_text())

logadd = []
for line in page(63).splitlines():
    if re.match(r"A\s*=\s*\d+\s+0x", line):
        logadd.extend(int(x, 16) for x in re.findall(r"0x([0-9a-f]+)", line))
assert len(logadd) == 260
logadd = logadd[:256]
hearing = [[None] * 50 for _ in range(3)]
for line in page(64).splitlines():
    tokens = line.split()
    if len(tokens) == 8 and all(tokens[x].startswith("0x") for x in [1,2,3,5,6,7]):
        for offset in [0,4]:
            band = int(tokens[offset])
            for rate in range(3):
                hearing[rate][band] = int(tokens[offset + 1 + rate], 16)
assert all(all(x is not None for x in row) for row in hearing)
bap = [None] * 64
for line in (page(64).split("Table 6.16:")[1] + page(65).split("Table 6.17:")[0]).splitlines():
    tokens = line.split()
    if len(tokens) == 4 and all(x.isdigit() for x in tokens):
        for offset in [0,2]:
            bap[int(tokens[offset])] = int(tokens[offset + 1])
assert all(x is not None for x in bap)
exponent = []
for line in page(137).splitlines():
    tokens = line.split()
    if len(tokens) == 7 and tokens[0].isdigit() and all(x in ["R", "D15", "D25", "D45"] for x in tokens[1:]):
        assert int(tokens[0]) == len(exponent)
        exponent.append([{"R":0,"D15":1,"D25":2,"D45":3}[x] for x in tokens[1:]])
assert len(exponent) == 32
window = []
for line in page(86).splitlines():
    if re.match(r"A\s*=\s*\d+\s+\d,", line):
        window.extend(float(x.replace(",", ".")) for x in re.findall(r"\d,\d{5}", line))
assert len(window) == 256

text = f"// Numerical data only, ETSI TS 102 366 V1.4.1 Tables 6.14–16 / E.1.9.\n// {URL}\n// PDF SHA-256: {hashlib.sha256(raw).hexdigest()}\nenum EAC3Tables {{\n"
for name, values in [("logAdd", logadd), ("hearing", hearing), ("bap", bap), ("frameExponents", exponent), ("window", window)]:
    text += f"    static let {name} = {values}\n"
text += "}\n"
path = pathlib.Path(__file__).resolve().parents[1] / "EngineSources/Sources/SpecJOC/EAC3Tables.swift"
path.write_text(text)
print(f"Generated {path.name}: log-add 256, hearing 3×50, BAP 64, exponent strategies 32×6")
