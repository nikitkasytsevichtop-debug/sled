"""Audit an unsigned archive without installing it. Use --signed on a re-signed copy on macOS."""
import zipfile,sys,tempfile,pathlib,subprocess,plistlib,hashlib
ipa=pathlib.Path(sys.argv[1])
print('bytes',ipa.stat().st_size)
with ipa.open('rb') as f:print('sha256',hashlib.sha256(f.read()).hexdigest())
with zipfile.ZipFile(ipa) as z,tempfile.TemporaryDirectory() as work:
 assert z.testzip() is None
 for entry in z.infolist():
  path=pathlib.PurePosixPath(entry.filename)
  assert path.parts[0]=='Payload' and '..' not in path.parts
  name=entry.filename.lower()
  assert not any(key in name for key in ['.gguf','.safetensors','.mlmodel','.mlpackage','.onnx','.tflite','.bin','.ckpt','tokenizer.json','.p12','.p8','.pem','simulator','/weights/','.dylib.dsym']),name
  assert entry.file_size<150_000_000, name
  print(entry.file_size,entry.filename)
 z.extractall(work)
 app=pathlib.Path(work)/'Payload/Sled.app'
 ext=app/'PlugIns/SledLive.appex'
 assert list((app/'PlugIns').glob('*.appex'))==[ext]
 for directory,suffix in [(app,''),(ext,'.live')]:
  info=plistlib.loads((directory/'Info.plist').read_bytes())
  assert info['CFBundleIdentifier']=='app.sled.recorder'+suffix
  print(info['CFBundleIdentifier'])
  if '--signed' in sys.argv:
   subprocess.run(['codesign','--verify','--strict','--verbose=2',directory],check=True)
   subprocess.run(['codesign','-d','--entitlements',':-',directory],check=True)
 for file in app.rglob('*'):
  if not file.is_file():continue
  desc=subprocess.check_output(['file','-b',file],text=True)
  if 'Mach-O' not in desc:continue
  assert subprocess.check_output(['lipo','-archs',file],text=True).strip()=='arm64'
  assert 'SIMULATOR' not in subprocess.check_output(['xcrun','vtool','-show-build',file],text=True)
  if ext in file.parents:
   assert 'llama' not in subprocess.check_output(['otool','-L',file],text=True)
