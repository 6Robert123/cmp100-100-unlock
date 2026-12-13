#!/usr/bin/env python3
"""Bounded identifier-pattern audit; not a proof that all private data is absent."""
import argparse
import hashlib
import re
from pathlib import Path

# Known private identifiers are stored only as SHA-256 of their lowercase text.
KNOWN_ID_SHA256 = {'3524317c5c5fdda262577ef7041c42186431415205e363bb4374dfaa103920ca', '79a3706c64812308cc580503d07a4c0bad7b2eca7d4db3d75da410da2a3c5600', 'e0a9482e919d72a5784cf75c6985923089fe3b9ad39f230833b674df3c93879e', '53fa3c046697d581fff0820b04a4f8de2e3e29fc8808098a9877b61f1d132072', 'ce904f01ef134d2c6c3e6d4a58cd64294dd4e747428cac796d0d96bf5ccebd04', '75fe55a16cc4625626fbf1bd2baeadfa2355969aa80e3fbd4fca5e093b5571b8', '0f665b97ee3b01942eb2ee9a964ac57e2bbff2bf8c432f156739a22b4ceb9bbb', '4989c2b71bc3cb214a42280b706a4c276bc61e72d5441ee380cf3f24d73bf297'}
OLD_HOST_SHA256 = {'7e82267bcdf2ddd8b69e9a236174feaf9bda4c8f64d98de8a09917afa37f8974'}
def _sha(t):
 return hashlib.sha256(t.lower().encode()).hexdigest()
def _known_ids(line):
 return any(_sha(t) in KNOWN_ID_SHA256 for t in re.findall(r'(?<![0-9a-f])[0-9a-f]{8}(?![0-9a-f])',line,re.I))
def _old_host(text):
 return any(_sha(t) in OLD_HOST_SHA256 for t in re.findall(r'[A-Za-z0-9]+',text))
RULES = {
 'source_host_label': re.compile(re.escape(chr(96)+'lab'+chr(96))),
 'gpu_identifier': re.compile(r'GPU-[0-9a-f]{8}(?:-[0-9a-f-]*)?',re.I),
 'uuid': re.compile(r'(?<![\w])[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}(?![\w])',re.I),
 'private_network': re.compile(r'(?<![\w.])(?:192\.168\.\d+\.\d+|10\.\d+\.\d+\.\d+|172\.(?:1[6-9]|2\d|3[01])\.\d+\.\d+)(?![\w.])'),
 'private_user_path': re.compile(r'/(?:Users|home)/(?!LOCAL-USER\b|REMOTE-USER\b)[A-Za-z0-9_.-]+'),
 'board_serial_shape': re.compile(r'\b(?:032\d{10}|PH\d{3}-[A-Za-z0-9-]+)\b',re.I),
 'access_policy': re.compile(r'passwordless\s+sudo|\buser\s+lab\b|\bssh\s+`?lab(?:`|\s|$)',re.I),
 'private_key': re.compile(r'-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----'),
 'credential_shape': re.compile(r'\b(?:gh[pousr]_[A-Za-z0-9]{20,}|sk-[A-Za-z0-9]{20,})\b'),
}
IDENTITY_FIELD = re.compile(r'^\s*(?:Board Ser\. No\.|Prod Ser\. No\.|Raw ECID(?: \(GHS\))?|ECID|PDI|Project|ROM Hash)\s*:\s*(.*)$',re.I)

def scan_text(text):
 findings=[]
 for n,line in enumerate(text.splitlines(),1):
  for category,rule in RULES.items():
   if rule.search(line):findings.append((n,category))
  if _known_ids(line):findings.append((n,'known_truncated_identifier'))
  if _old_host(line):findings.append((n,'old_host_alias'))
  m=IDENTITY_FIELD.match(line)
  if m and m.group(1).strip() and not re.fullmatch(r'[A-Z-]*REDACTED',m.group(1).strip()):
   findings.append((n,'unredacted_identity_field'))
 return findings

def scan_tree(root):
 findings=[]
 for p in sorted(root.rglob('*')):
  if '.git' in p.relative_to(root).parts:continue
  rel=str(p.relative_to(root))
  if _old_host(rel):findings.append((rel,0,'old_host_path'))
  if p.is_symlink():findings.append((rel,0,'symlink_not_reviewed'));continue
  if not p.is_file():continue
  if rel.startswith('vbios/') and rel.endswith(('.bin','.rom')):continue  # stock VBIOS references, reviewed; serials kept on purpose
  if rel.startswith('docs/photos/') and rel.endswith('.jpg'):
   b=p.read_bytes()
   if b'Exif' in b[:4096] or b'GPS' in b[:4096] or b'\xff\xe1' in b[:4096]:findings.append((rel,0,'photo_metadata_present'))
   continue
  try:s=p.read_text()
  except UnicodeDecodeError:
   if rel!='unlock/historical/gp100_cfg1_race.x86_64.elf':findings.append((rel,0,'unreviewed_binary'))
   continue
  findings.extend((rel,n,c) for n,c in scan_text(s))
 return findings

def main():
 parser=argparse.ArgumentParser(description=__doc__)
 parser.add_argument('root',nargs='?',type=Path,default=Path(__file__).resolve().parent.parent)
 args=parser.parse_args();findings=scan_tree(args.root)
 for path,line,category in findings:print(f'{path}:{line}: {category}')
 if findings:return 1
 print('PASS: supported identifier/credential patterns; binary exemption is the pinned project helper; docs/photos JPEGs must carry no EXIF/APP1 metadata.')
 print('Coverage is pattern-based; this is not a complete privacy/security guarantee.')
 return 0

if __name__=='__main__':raise SystemExit(main())
