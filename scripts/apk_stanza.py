#!/usr/bin/env python3
"""apk_stanza.py — 从 .apk 生成 apk 3.x (v2 db) 安装数据库条目。

条目格式与 apk 自己写出的完全一致（C/P/V/A/S/I/T/U/L/o/m/k/D/p/f/F/R/a/Z）：
  * C: 取包内 pkginfo 的 hashes（20 字节，Q1+base64）
  * Z: 文件内容 sha256 前 20 字节；符号链接取 target 字符串
  * f:S 表示文件摘要为 sha256_160
元数据来源：`apk adbdump`。
"""
import base64
import hashlib
import os
import re
import subprocess

APK = os.environ.get('APK_STATIC', '/tmp/apk-static-tool/sbin/apk.static')


def q1(data):
    return 'Q1' + base64.b64encode(hashlib.sha256(data).digest()[:20]).decode()


def q1_hex(h):
    return 'Q1' + base64.b64encode(bytes.fromhex(h)[:20]).decode()


def load_ids(root):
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


def parse_dump(path):
    out = subprocess.run([APK, 'adbdump', path], capture_output=True, text=True).stdout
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


def one_line(value, limit=512):
    return ' '.join(str(value).split())[:limit] if value else None


def build_stanza(apk_path, payload_dir, ids=(None, None)):
    """返回 (包名, 版本, stanza 文本)。payload_dir 是 `apk extract` 的产物目录。"""
    uid, gid = ids
    if uid is None:
        uid, gid = {'root': 0}, {'root': 0}
    info, paths = parse_dump(apk_path)
    lines = []
    if info.get('hashes'):
        lines.append('C:' + q1_hex(info['hashes']))
    lines.append('P:' + (info.get('name') or 'unknown'))
    lines.append('V:' + info.get('version', '0'))
    lines.append('A:' + info.get('arch', 'aarch64_generic'))
    lines.append('S:%d' % os.path.getsize(apk_path))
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
        du = uid.get(acl.get('user', 'root'), 0)
        dg = gid.get(acl.get('group', 'root'), 0)
        dm = int(acl.get('mode', '0755'), 8)
        if (du, dg, dm) != (0, 0, 0o755):
            lines.append('M:%d:%d:%o' % (du, dg, dm))
        for fe in entry['files']:
            full = os.path.join(payload_dir, dname, fe['name'])
            lines.append('R:' + fe['name'])
            facl = fe.get('acl') or {}
            mode = int(facl.get('mode', '0644'), 8)
            fu = uid.get(facl.get('user', 'root'), 0)
            fg = gid.get(facl.get('group', 'root'), 0)
            if (fu, fg, mode) != (0, 0, 0o644):
                lines.append('a:%d:%d:%o' % (fu, fg, mode))
            if os.path.islink(full):
                lines.append('Z:' + q1(os.readlink(full).encode()))
            elif fe.get('hash'):
                lines.append('Z:' + q1_hex(fe['hash']))
            elif os.path.isfile(full):
                with open(full, 'rb') as f:
                    lines.append('Z:' + q1(f.read()))
    return info.get('name') or 'unknown', info.get('version', '0'), '\n'.join(lines)


def replace_stanza(db_text, pkgname, stanza):
    blocks = [b for b in db_text.strip().split('\n\n') if b.strip()]
    blocks = [b for b in blocks if not re.search(r'(?m)^P:%s$' % re.escape(pkgname), b)]
    blocks.append(stanza)
    return '\n\n'.join(blocks) + '\n'


if __name__ == '__main__':
    import sys
    name, version, text = build_stanza(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else '.')
    print(text)
