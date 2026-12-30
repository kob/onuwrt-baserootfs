#!/bin/bash
# apply-apks.sh <rootfs_dir> <apk_dir>
# 离线把 aarch64 .apk 合入 rootfs：用静态 apk3 的 extract 解包，
# 不经过依赖求解器，因此不依赖在线仓库、也不受目标 rootfs 版本影响。
set -e
R="$1" APK_DIR="$2"
TOOL=/tmp/apk-static-tool
mkdir -p "$TOOL"
if [ ! -x "$TOOL/sbin/apk.static" ]; then
    curl -fsSL -o "$TOOL/apk-tools-static.apk" \
        https://dl-cdn.alpinelinux.org/alpine/v3.23/main/x86_64/apk-tools-static-3.0.15-r0.apk
    tar -xzf "$TOOL/apk-tools-static.apk" -C "$TOOL" sbin/apk.static
fi
APK="$TOOL/sbin/apk.static"
shopt -s nullglob
APKS=("$APK_DIR"/*.apk)
[ ${#APKS[@]} -gt 0 ] || { echo "ERROR: $APK_DIR 中没有 .apk 包"; exit 1; }

python3 - "$R" "${APKS[@]}" <<'PY'
import os, re, shutil, subprocess, sys, tempfile
root = sys.argv[1]
apks = sys.argv[2:]
apk = "/tmp/apk-static-tool/sbin/apk.static"

def install_stanza(pkgname, version, arch, files):
    size = sum(os.path.getsize(os.path.join(root, f)) for f in files if os.path.isfile(os.path.join(root, f)))
    dirs = sorted({os.path.dirname(f) for f in files if os.path.dirname(f)})
    lines = [f'P:{pkgname}', f'V:{version}', f'A:{arch}', f'I:{size}']
    for d in dirs:
        lines.append(f'F:{d}')
        for f in sorted(files):
            if os.path.dirname(f) == d:
                lines.append('R:' + os.path.basename(f))
    return '\n'.join(lines)

for path in apks:
    name = os.path.basename(path)
    print('=== 合入', name)
    with tempfile.TemporaryDirectory(prefix='apk-merge-') as tmp:
        subprocess.run([apk, 'extract', '--allow-untrusted', path], cwd=tmp, check=True,
                       stdout=subprocess.DEVNULL)
        pdir = os.path.join(tmp, 'lib/apk/packages')
        lists = [f for f in os.listdir(pdir) if f.endswith('.list')] if os.path.isdir(pdir) else []
        if len(lists) != 1:
            raise SystemExit('无法从 %s 解析包名 (lists=%s)' % (name, lists))
        pkgname = lists[0][:-5]
        # 从文件名提取版本与架构: <name>-<version>_<arch>.apk
        stem = name[:-4]
        m = re.match(r'^(.+?)-([0-9].*)_(aarch64_[\w-]+|noarch|all)$', stem)
        if m:
            version, arch = m.group(2), m.group(3)
        else:
            m2 = re.match(r'^(.+?)-([0-9].*)$', stem)
            version, arch = (m2.group(2), 'aarch64_generic') if m2 else ('0', 'aarch64_generic')
        payload = []
        for dirpath, dirs, files in os.walk(tmp):
            rel_dir = os.path.relpath(dirpath, tmp)
            if rel_dir == 'lib/apk/packages' or rel_dir.startswith('lib/apk/packages/'):
                continue
            for fn in files:
                rel = os.path.normpath(os.path.join(rel_dir, fn))
                if rel.startswith('lib/apk/db/') or rel in ('etc/apk/world', 'etc/apk/arch'):
                    continue
                dst = os.path.join(root, rel)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                if os.path.lexists(dst):
                    os.remove(dst)
                shutil.copy2(os.path.join(dirpath, fn), dst)
                payload.append(rel)
        db = os.path.join(root, 'lib/apk/db/installed')
        blocks = [b for b in open(db, encoding='utf-8').read().strip().split('\n\n') if b.strip()]
        blocks = [b for b in blocks if not re.search(r'(?m)^P:%s$' % re.escape(pkgname), b)]
        blocks.append(install_stanza(pkgname, version, arch, payload))
        with open(db, 'w', encoding='utf-8') as f:
            f.write('\n\n'.join(blocks) + '\n')
        wf = os.path.join(root, 'etc/apk/world')
        lines = [l.strip() for l in open(wf, encoding='utf-8') if l.strip()]
        lines = [l for l in lines if not re.match(r'^%s([<>=~]|$)' % re.escape(pkgname), l)]
        lines.append(pkgname)
        with open(wf, 'w', encoding='utf-8') as f:
            f.write('\n'.join(sorted(set(lines))) + '\n')
        print('  合入完成:', pkgname, version, len(payload), 'files')
PY
