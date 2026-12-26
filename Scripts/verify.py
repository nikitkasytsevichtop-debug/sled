from pathlib import Path
import json, plistlib, re, urllib.parse, xml.etree.ElementTree as ET
root=Path(__file__).resolve().parents[1]
res=root/'Resources'
catalog=json.loads((res/'catalog.json').read_text())
assert catalog['schema']==1
assert [m['id'] for m in catalog['models']]==['speech','voices','notes']
for m in catalog['models']:
 paths=set()
 for f in m['files']:
  p=Path(f['path'])
  assert not p.is_absolute() and '..' not in p.parts and p not in paths
  paths.add(p)
  u=urllib.parse.urlparse(f['url'])
  assert u.scheme=='https' and u.netloc=='huggingface.co' and re.search(r'/resolve/[0-9a-f]{40}/',u.path)
  assert f['bytes']>0 and re.fullmatch('[0-9a-f]{64}',f['sha256'])
 print(m['id'],len(paths),sum(f['bytes'] for f in m['files']))
assert len(list((res/'Assets.xcassets').glob('*.imageset')))==72
for f in res.rglob('*.svg'):ET.parse(f)
for f in res.rglob('*.json'):json.loads(f.read_text())
assert not plistlib.loads((res/'PrivacyInfo.xcprivacy').read_bytes())['NSPrivacyTracking']
for sub in ['App','Resources','Core/Sources','Engines/Sources','Widget','Shared']:
 for f in (root/sub).rglob('*'):
  if f.is_file():
   assert f.suffix not in ('.gguf','.safetensors','.bin','.pem','.p8','.p12','.onnx','.mlmodel')
   assert f.stat().st_size<4_000_000
print('Asset, catalog and source inventory checks passed')
