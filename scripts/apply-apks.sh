#!/bin/bash
# apply-apks.sh <rootfs_dir> <apk_dir>
# 离线把 aarch64 .apk 合入 rootfs：用静态 apk3 的 extract 解包，
# 不经过依赖求解器，因此不依赖在线仓库、也不受目标 rootfs 版本影响。
# 数据库条目按 apk 3.x (v2 db) 真实格式书写：
#   C/P/V/A/S/I/T/U/L/o/m/k/D/p/f/F/R/a/Z
# 元数据取自 `apk adbdump`，文件摘要为 sha256 前 20 字节（f:S / sha256_160），
# 符号链接的摘要取 target 字符串的 sha256 前 20 字节。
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

APK_STATIC="$APK" python3 - "$R" "${APKS[@]}" <<'PY'
import base64, hashlib, os, re, shutil, subprocess, sys, tempfile

root = sys.argv[1]
apks = sorted(sys.argv[2:])
apk = os.environ.get('APK_STATIC', '/tmp/apk-static-tool/sbin/apk.static')
SKIP = ('lib/apk/db', 'etc/apk/world', 'etc/apk/arch')


def q1(data):
    return 'Q1' + base64.b64encode(hashlib.sha256(data).digest()[:20]).decode()


def q1_hex(h):
    return 'Q1' + base64.b64encode(bytes.fromhex(h)[:20]).decode()


def load_ids():
    uid, gid = {'root': 0}, {'root': 0}
    for path, table in ((os.path.join(root, 'etc/passwd'), uid),
                        (os.path.join(root, 'etc/group'), gid)):
        try:
            with open(path, encoding='utf-8', errors='replace') as f:
                for line in f:
                    parts = line.strip().split(':')
                    if len(parts) >= 3 and parts[0] and parts[2].isdigit():
                        table.setdefault(parts[0], int(parts[2]))
        except OSError:
            pass
    uid.setdefault('nobody', 65534)
    gid.setdefault('nobody', 65534)
    return uid, gid


UID, GID = load_ids()


def parse_dump(path):
    proc = subprocess.run([apk, 'adbdump', path], capture_output=True, text=True)
    if proc.returncode != 0 or 'info:' not in proc.stdout:
        sys.exit('ERROR: apk adbdump 无法解析 %s（rc=%d）：%s'
                 % (path, proc.returncode, proc.stderr.strip()[:300]))
    out = proc.stdout
    lines = out.splitlines()
    info, paths = {}, []
    i, section = 0, None
    while i < len(lines):
        line = lines[i]
        stripped = line.rstrip()
        if stripped == 'info:':
            section, i = 'info', i + 1
            continue
        if stripped.startswith('paths:'):
            section, i = 'paths', i + 1
            continue
        if section == 'info':
            if line and not line.startswith('  '):
                section = None
                continue
            m = re.match(r'^  ([a-z-]+):\s*(.*)$', line)
            if m:
                key, val = m.group(1), m.group(2).strip()
                if val == '|':
                    block, i = [], i + 1
                    while i < len(lines) and (lines[i].startswith('    ') or lines[i] == ''):
                        block.append(lines[i][4:] if lines[i].startswith('    ') else '')
                        i += 1
                    info[key] = '\n'.join(block).strip()
                    continue
                if val.startswith('#'):
                    i += 1
                    items = []
                    while i < len(lines) and lines[i].startswith('    - '):
                        items.append(lines[i][6:].strip())
                        i += 1
                    info[key] = items
                    continue
                info[key] = val
            i += 1
            continue
        if section == 'paths':
            if line and not line.startswith(' '):
                break
            if re.match(r'^  - acl:$', line) or re.match(r'^  - name: ', line):
                entry = {'name': None, 'acl': None, 'files': []}
                if 'name:' in line:
                    entry['name'] = line.split('name:', 1)[1].strip()
                i += 1
                while i < len(lines) and (lines[i].startswith('    ') or lines[i] == ''):
                    sub = lines[i]
                    if re.match(r'^    acl:$', sub):
                        acl, i = {}, i + 1
                        while i < len(lines) and re.match(r'^      (mode|user|group): ', lines[i]):
                            k, v = lines[i].strip().split(':', 1)
                            acl[k] = v.strip()
                            i += 1
                        entry['acl'] = acl
                        continue
                    if re.match(r'^    files:', sub):
                        i += 1
                        while i < len(lines) and re.match(r'^      - name: ', lines[i]):
                            fe = {'name': lines[i].split('name:', 1)[1].strip()}
                            i += 1
                            while i < len(lines) and (lines[i].startswith('        ') or lines[i] == ''):
                                s2 = lines[i]
                                if re.match(r'^        acl:$', s2):
                                    acl, i = {}, i + 1
                                    while i < len(lines) and re.match(r'^          (mode|user|group): ', lines[i]):
                                        k, v = lines[i].strip().split(':', 1)
                                        acl[k] = v.strip()
                                        i += 1
                                    fe['acl'] = acl
                                    continue
                                m2 = re.match(r'^        (size|mtime|hash|target): (.*)$', s2)
                                if m2:
                                    fe[m2.group(1)] = m2.group(2).strip()
                                i += 1
                            entry['files'].append(fe)
                        continue
                    i += 1
                paths.append(entry)
                continue
            i += 1
            continue
        i += 1
    return info, paths


def fsize(path):
    return os.path.getsize(path) if os.path.exists(path) else 0


def one_line(value, limit=512):
    return ' '.join(str(value).split())[:limit] if value else None


def build_stanza(path, tmp):
    info, paths = parse_dump(path)
    name = info.get('name') or 'unknown'
    lines = []
    if not name or name == 'unknown':
        sys.exit('ERROR: 无法解析包名: ' + path)
    if not info.get('hashes'):
        sys.exit('ERROR: %s 的 pkginfo 没有 hashes（旧版 apk v2 包？），无法生成 C: 身份，拒绝写入' % path)
    lines.append('C:' + q1_hex(info['hashes']))
    lines.append('P:' + name)
    lines.append('V:' + info.get('version', '0'))
    lines.append('A:' + info.get('arch', 'aarch64_generic'))
    lines.append('S:%d' % os.path.getsize(path))
    if info.get('installed-size'):
        lines.append('I:' + str(info['installed-size']))
    for field, key in (('T', 'description'), ('U', 'url'), ('L', 'license'),
                       ('o', 'origin'), ('m', 'maintainer')):
        val = one_line(info.get(key))
        if val:
            lines.append(field + ':' + val)
    if info.get('provider-priority'):
        lines.append('k:' + str(info['provider-priority']))
    if info.get('depends'):
        lines.append('D:' + ' '.join(info['depends']))
    if info.get('provides'):
        lines.append('p:' + ' '.join(info['provides']))
    if info.get('tags'):
        lines.append('g:' + ' '.join(info['tags']))
    lines.append('f:S')
    for entry in paths:
        dname = entry['name']
        if not dname:
            continue
        lines.append('F:' + dname)
        acl = entry['acl'] or {}
        if (int(acl.get('mode', '0755'), 8) != 0o755 or
                UID.get(acl.get('user', 'root'), 0) != 0 or
                GID.get(acl.get('group', 'root'), 0) != 0):
            lines.append('M:%d:%d:%o' % (UID.get(acl.get('user', 'root'), 0),
                                          GID.get(acl.get('group', 'root'), 0),
                                          int(acl.get('mode', '0755'), 8)))
        for fe in entry['files']:
            full = os.path.join(tmp, dname, fe['name'])
            lines.append('R:' + fe['name'])
            facl = fe.get('acl') or {}
            mode = int(facl.get('mode', '0644'), 8)
            fu = UID.get(facl.get('user', 'root'), 0)
            fg = GID.get(facl.get('group', 'root'), 0)
            if (fu, fg, mode) != (0, 0, 0o644):
                lines.append('a:%d:%d:%o' % (fu, fg, mode))
            if os.path.islink(full):
                digest = q1(os.readlink(full).encode())
            elif fe.get('hash'):
                digest = q1_hex(fe['hash'])
            elif os.path.isfile(full):
                with open(full, 'rb') as f:
                    digest = q1(f.read())
            else:
                continue
            lines.append('Z:' + digest)
    return name, info.get('version', '0'), '\n'.join(lines)


def update_db(stanza, pkgname):
    db = os.path.join(root, 'lib/apk/db/installed')
    blocks = [b for b in open(db, encoding='utf-8').read().strip().split('\n\n') if b.strip()] \
        if os.path.exists(db) else []
    blocks = [b for b in blocks if not re.search(r'(?m)^P:%s$' % re.escape(pkgname), b)]
    blocks.append(stanza)
    os.makedirs(os.path.dirname(db), exist_ok=True)
    with open(db, 'w', encoding='utf-8') as f:
        f.write('\n\n'.join(blocks) + '\n')


def update_world(pkgname):
    wf = os.path.join(root, 'etc/apk/world')
    lines = [l.strip() for l in open(wf, encoding='utf-8') if l.strip()] if os.path.exists(wf) else []
    lines = [l for l in lines if not re.match(r'^%s([<>=~]|$)' % re.escape(pkgname), l)]
    lines.append(pkgname)
    os.makedirs(os.path.dirname(wf), exist_ok=True)
    with open(wf, 'w', encoding='utf-8') as f:
        f.write('\n'.join(sorted(set(lines))) + '\n')


for path in apks:
    print('=== 合入', os.path.basename(path))
    with tempfile.TemporaryDirectory(prefix='apk-merge-') as tmp:
        subprocess.run([apk, 'extract', '--allow-untrusted', path], cwd=tmp,
                       check=True, stdout=subprocess.DEVNULL)
        pkgname, version, stanza = build_stanza(path, tmp)
        count = 0
        for dirpath, dirnames, filenames in os.walk(tmp):
            rel = os.path.relpath(dirpath, tmp)
            rel = '' if rel == '.' else rel
            if rel in SKIP or any(rel == s or rel.startswith(s + '/') for s in SKIP):
                dirnames[:] = []
                continue
            for f in filenames:
                rel_f = os.path.join(rel, f) if rel else f
                if rel_f in SKIP:
                    continue
                src = os.path.join(dirpath, f)
                dst = os.path.join(root, rel_f)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                if os.path.lexists(dst):
                    os.remove(dst)
                if os.path.islink(src):
                    os.symlink(os.readlink(src), dst)
                else:
                    shutil.copy2(src, dst)
                count += 1
        update_db(stanza, pkgname)
        update_world(pkgname)
        print('  合入完成:', pkgname, version, count, 'files')

# 落库后自检：每个条目必须有 C: 身份，且 apk 能真正读出整库
db = os.path.join(root, 'lib/apk/db/installed')
blocks = [b for b in open(db, encoding='utf-8').read().split('\n\n') if b.strip()]
bad = [b.split('\n')[0] for b in blocks if not b.startswith('C:')]
if bad:
    sys.exit('ERROR: 以下条目缺 C: 身份: ' + ', '.join(bad[:5]))
chk = subprocess.run([apk, '-p', root, '--allow-untrusted', 'info'],
                     capture_output=True, text=True)
if chk.returncode != 0:
    sys.exit('ERROR: apk 读取生成的数据库失败: ' + chk.stderr.strip()[:400])
print('数据库自检通过：%d 个包，全部含 C: 身份' % len(blocks))
PY
