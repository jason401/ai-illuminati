from pathlib import Path
import subprocess,tempfile,shutil,plistlib,re,sys,os
app=Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parents[2]/'AI Illuminati.update.app'
keychain=Path.home()/'Library/Keychains/login.keychain-db'
identities=subprocess.check_output(['security','find-identity','-v','-p','codesigning',str(keychain)],text=True)
identity=re.search(r'([0-9A-F]{40}) "AI Illuminati Local Signing"',identities).group(1)
def details(path):
 r=subprocess.run(['codesign','-d','-r-','--verbose=4',str(path)],capture_output=True,text=True,check=True)
 text=r.stdout+r.stderr
 req=next(x.split('designated => ',1)[1] for x in text.splitlines() if 'designated => ' in x)
 codehash=re.search(r'^CDHash=(.+)$',text,re.M).group(1)
 assert 'flags=0x2(adhoc)' not in text
 return req,codehash
oldreq,oldhash=details(app)
root=Path(tempfile.mkdtemp(prefix='ai-signing-check-'))
try:
 variant=root/'Variant.app';shutil.copytree(app,variant)
 project=Path(__file__).resolve().parents[2]
 service=Path('Contents/XPCServices/local.aiilluminati.Keychain.xpc')
 # Recompile the service independently. Copying it would make a CDHash check meaningless.
 shutil.rmtree(variant/service)
 subprocess.run(['/bin/zsh','tools/keychain_service/build.sh',str(variant),identity,str(keychain)],cwd=project,check=True)
 assert details(app/service)==details(variant/service), 'XPC identity or CDHash changed across rebuilds'
 subprocess.run(['codesign','--verify','--strict','-R',f'=identifier "local.aiilluminati.Keychain" and certificate leaf = H"{identity}"',str(variant/service)],check=True)
 print('PASS: independently rebuilt Keychain XPC has the same CDHash and signer')
 info=variant/'Contents/Info.plist'
 data=plistlib.loads(info.read_bytes());data['CFBundleVersion']='0.1-signing-verification'
 info.write_bytes(plistlib.dumps(data))
 subprocess.run(['codesign','--force','--sign',identity,'--keychain',str(keychain),'--requirements','=designated => '+oldreq,str(variant)],check=True,capture_output=True)
 newreq,newhash=details(variant)
 assert oldhash != newhash, 'test must use different code hashes'
 assert oldreq == newreq, 'designated requirement changed'
 subprocess.run(['codesign','--verify','--strict','-R','='+oldreq,str(variant)],check=True,capture_output=True)
 print('PASS: different build hashes, identical certificate-based app identity, new build satisfies previous identity requirement')
 print('Identity:',oldreq)
 # A temporary signed client sends only an invalid account. The production service rejects
 # it before any SecItem call. A different client identifier must not even get that reply.
 probe=root/'Probe.app'
 binary=probe/'Contents/MacOS/Probe'
 binary.parent.mkdir(parents=True)
 shutil.copytree(variant/service,probe/service)
 source=root/'main.swift'
 source.write_text("""
import Foundation
import Security
enum AccountStore { static let usesRealHome = false }
let result = KeychainClient.send("read", "invalid-probe-account")
guard result.1 == nil else { exit(2) }
if result.0 == errSecParam { exit(0) }
exit(result.0 == errSecNotAvailable ? 3 : 4)
""")
 subprocess.run(['xcrun','swiftc','-swift-version','5','app/modules/AIAccounts/KeychainWire.swift',
                 'app/modules/AIAccounts/AppKeychain.swift',str(source),'-o',str(binary)],cwd=project,check=True)
 for client,expected in [('local.aiilluminati',0),('local.aiilluminati.untrusted',3)]:
  (probe/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier=client,CFBundleExecutable='Probe',
                                                               CFBundleVersion='1',CFBundlePackageType='APPL')))
  subprocess.run(['codesign','--force','--sign',identity,'--keychain',str(keychain),str(probe)],check=True)
  result=subprocess.run([str(binary)],timeout=12,env=dict(os.environ,AI_ILLUMINATI_TEST_HOME=str(root)))
  assert result.returncode==expected, (client,result.returncode)
 print('PASS: signed XPC round trip and wrong-client rejection without reading Keychain items')
finally:shutil.rmtree(root)
