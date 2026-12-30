#!/bin/bash
# repair-apk-db.sh <rootfs.tar.gz|rootfs_dir> <apk_dir> [output.tar.gz]
# 用 .apk 重新生成安装数据库条目，修复 apply-apks 旧版本写出的缺 C: 条目。
# 只重写 lib/apk/db/installed，不动 rootfs 里的文件内容。
set -e
TARGET="$1" APK_DIR="$2" OUT_TGZ="${3:-}"
REPO=$(cd "$(dirname "$0")/.." && pwd)
TOOL=/tmp/apk-static-tool
mkdir -p "$TOOL"
if [ ! -x "$TOOL/sbin/apk.static" ]; then
    curl -fsSL -o "$TOOL/apk-tools-static.apk" \
        https://dl-cdn.alpinelinux.org/alpine/v3.23/main/x86_64/apk-tools-static-3.0.15-r0.apk
    tar -xzf "$TOOL/apk-tools-static.apk" -C "$TOOL" sbin/apk.static
fi
APK_STATIC="$TOOL/sbin/apk.static" python3 - "$TARGET" "$APK_DIR" "$OUT_TGZ" "$REPO/scripts/apk_stanza.py" <<'PY'
import glob, io, os, subprocess, sys, tarfile, tempfile

sys.path.insert(0, os.path.dirname(sys.argv[4]))
import apk_stanza

target, apk_dir, out_tgz = sys.argv[1], sys.argv[2], sys.argv[3]
apk = os.environ['APK_STATIC']
apks = sorted(glob.glob(os.path.join(apk_dir, '*.apk')))

stanzas = {}
for path in apks:
    with tempfile.TemporaryDirectory(prefix='apk-stanza-') as tmp:
        subprocess.run([apk, 'extract', '--allow-untrusted', path], cwd=tmp,
                       check=True, stdout=subprocess.DEVNULL)
        name, version, text = apk_stanza.build_stanza(path, tmp)
    stanzas[name] = text
    print('  生成条目:', name, version)

if os.path.isdir(target):
    db = os.path.join(target, 'lib/apk/db/installed')
    text = open(db, encoding='utf-8').read()
    for name, stanza in stanzas.items():
        text = apk_stanza.replace_stanza(text, name, stanza)
    with open(db, 'w', encoding='utf-8') as f:
        f.write(text)
    print('已就地修复', db)
    sys.exit(0)

if not out_tgz:
    sys.exit('需要输出文件名: repair-apk-db.sh <tar.gz> <apk_dir> <out.tar.gz>')

src = tarfile.open(target, 'r|gz')
dst = tarfile.open(out_tgz, 'w|gz')
patched = 0
for member in src:
    if member.name.lstrip('./') == 'lib/apk/db/installed':
        raw = src.extractfile(member).read().decode()
        for name, stanza in stanzas.items():
            raw = apk_stanza.replace_stanza(raw, name, stanza)
        data = raw.encode()
        member.size = len(data)
        dst.addfile(member, io.BytesIO(data))
        patched += 1
        continue
    if member.isfile():
        dst.addfile(member, src.extractfile(member))
    else:
        dst.addfile(member)
src.close()
dst.close()
print('已重写', out_tgz, '（替换 lib/apk/db/installed %d 次）' % patched)
PY
