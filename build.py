"""Builds dist/su360_tour_builder.rbz and version.json from src/.
Usage: python build.py "What's new text"
"""
import json, os, re, sys, zipfile

ROOT = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(ROOT, 'src')
OUT = os.path.join(ROOT, 'dist', 'su360_tour_builder.rbz')

ver = re.search(r"PLUGIN_VERSION\s*=\s*'([^']+)'", open(os.path.join(SRC, 'su360_tour.rb')).read()).group(1)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
with zipfile.ZipFile(OUT, 'w', zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(SRC):
        for f in sorted(files):
            p = os.path.join(root, f)
            z.write(p, os.path.relpath(p, SRC).replace(os.sep, '/'))
notes = sys.argv[1] if len(sys.argv) > 1 else ''
info = {'version': ver, 'rbz': 'dist/su360_tour_builder.rbz', 'size': os.path.getsize(OUT), 'notes': notes}
json.dump(info, open(os.path.join(ROOT, 'version.json'), 'w'), indent=2)
print(info)
