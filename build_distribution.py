#!/usr/bin/env python3
"""Build patch-only distribution from locally owned resource pairs.

No extracted game resources are copied into the publication directory.
The XOR stream requires each matching original SHA-256 to reconstruct output.
"""
from pathlib import Path
import argparse, gzip, hashlib, json, shutil, zipfile

def sha(data):
    return hashlib.sha256(data).hexdigest()

def make_patch(original, modified):
    common = min(len(original), len(modified))
    delta = bytes(a ^ b for a,b in zip(original[:common], modified[:common])) + modified[common:]
    return gzip.compress(delta, compresslevel=9, mtime=0)

def apply_patch(original, compressed, length):
    delta = gzip.decompress(compressed)
    if len(delta) != length:
        raise ValueError('delta length mismatch')
    common = min(len(original), len(delta))
    return bytes(a ^ b for a,b in zip(original[:common],delta[:common])) + delta[common:]

def build(pairs, destination):
    destination.mkdir(parents=True, exist_ok=True)
    patches = destination/'patches'; patches.mkdir(exist_ok=True)
    rows = []
    lines = (pairs/'ar_pc/manifest.tsv').read_text().splitlines()
    for line in lines:
        if not line or line.startswith('#'): continue
        relative, size, newsha, oldsha = line.split('\t')
        old = (pairs/'originals'/relative).read_bytes()
        new = (pairs/'ar_pc'/relative).read_bytes()
        assert sha(old) == oldsha and sha(new) == newsha and len(new) == int(size)
        data = make_patch(old,new)
        assert apply_patch(old,data,len(new)) == new
        name = f'patches/{len(rows):02}.xor.gz'
        (destination/name).write_bytes(data)
        rows.append(dict(path=relative,patch=name,patch_sha256=sha(data),original_size=len(old),
                         original_sha256=oldsha,modified_size=len(new),modified_sha256=newsha))
    assert len(rows) == 24
    index = dict(format='MKW-XOR-GZIP-1',version='1.0-preview',game_data='1.8.0',title_id='PPSA99180',
                 credit='تعريب مرتضى الشمري',github='https://github.com/Murtada-IQ',files=rows)
    (patches/'index.json').write_text(json.dumps(index,ensure_ascii=False,indent=2)+'\n',encoding='utf8')
    return rows

if __name__ == '__main__':
    ap = argparse.ArgumentParser(); ap.add_argument('resource_pairs',type=Path)
    ap.add_argument('destination',type=Path); args=ap.parse_args()
    rows=build(args.resource_pairs,args.destination)
    print(json.dumps(dict(files=len(rows),patch_bytes=sum((args.destination/r['patch']).stat().st_size for r in rows),
                          modified_bytes=sum(r['modified_size'] for r in rows))))
