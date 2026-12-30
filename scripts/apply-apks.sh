#!/bin/bash
# apply-apks.sh <rootfs_dir> <apk_dir>
# 用静态 apk3 在隔离空 root 中解包每个 aarch64 .apk，再合并文件与 apk 元数据到目标 rootfs。
# 不依赖目标 rootfs 的在线仓库或依赖求解，因此适合在 CI 中离线增量叠加自编译包。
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
import os, shutil, subprocess, sys, tempfile, re
root = sys.argv[1]
apks = sys.argv[2:]
apk = "/tmp/apk-static-tool/sbin/apk.static"
for path in apks:
    name = os.path.basename(path)
    print('=== 合入', name)
    with tempfile.TemporaryDirectory(prefix='apk-merge-') as tmp:
        t = os.path.join(tmp, 'root')
        os.makedirs(os.path.join(t, 'lib/apk/db'))
        os.makedirs(os.path.join(t, 'etc/apk'))
        open(os.path.join(t, 'lib/apk/db/installed'), 'w').close()
        open(os.path.join(t, 'etc/apk/world'), 'w').close()
        ok = False
        for arch in ('aarch64_generic', 'aarch64'):
            p = subprocess.run([apk, 'add', '--root', t, '--arch', arch,
                                '--allow-untrusted', '--no-scripts', '--no-cache',
                                '--no-network', path], capture_output=True, text=True)
            if p.returncode == 0:
                ok = True
                break
        if not ok:
            raise SystemExit('解包失败: %s\n%s%s' % (name, p.stdout, p.stderr))
        stanza = open(os.path.join(t, 'lib/apk/db/installed'), encoding='utf-8').read().strip()
        m = re.search(r'(?m)^P:(\S+)$', stanza)
        if not m:
            raise SystemExit('缺少 P: 字段: ' + name)
        pkgname = m.group(1)
        # 1) 合并文件（跳过 apk 自身的数据库、arch/world 与签名 sidecar）
        skip_top = {'lib', 'etc', 'var'}
        for dirpath, dirs, files in os.walk(t):
            rel_dir = os.path.relpath(dirpath, t)
            for fn in files:
                full = os.path.join(dirpath, fn)
                rel = os.path.normpath(os.path.join(rel_dir, fn))
                if rel.startswith('lib/apk/db/') or rel in ('etc/apk/world', 'etc/apk/arch') \
                   or rel.startswith('var/log/') or '.SIGN.RSA' in fn:
                    continue
                dst = os.path.join(root, rel)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                if os.path.lexists(dst):
                    os.remove(dst)
                shutil.copy2(full, dst)
        # 2) 更新 /lib/apk/db/installed：同名包替换，否则追加
        db = os.path.join(root, 'lib/apk/db/installed')
        blocks = [b for b in open(db, encoding='utf-8').read().strip().split('\n\n') if b.strip()]
        blocks = [b for b in blocks if not re.search(r'(?m)^P:%s$' % re.escape(pkgname), b)]
        blocks.append(stanza)
        with open(db, 'w', encoding='utf-8') as f:
            f.write('\n\n'.join(blocks) + '\n')
        # 3) 更新 /etc/apk/world
        wf = os.path.join(root, 'etc/apk/world')
        lines = [l.strip() for l in open(wf, encoding='utf-8') if l.strip()]
        lines = [l for l in lines if not re.match(r'^%s([<>=~]|$)' % re.escape(pkgname), l)]
        lines.append(pkgname)
        with open(wf, 'w', encoding='utf-8') as f:
            f.write('\n'.join(sorted(set(lines))) + '\n')
        print('  合入完成:', pkgname)
PY
