#!/usr/bin/env python3
"""clean-kmod.py — strip upstream 6.12 kmod/kernel packages from the base rootfs.

设备实际运行的是厂商闭源 6.6.23 内核（onuwrt-firmware 注入 6.6.23 ko + vendorroot）。
25.12 上游编出来的 kmod-* 包（6.12.122 ABI）和 kernel 包在设备上既不会被加载，
还会让 kmodloader 按 /etc/modules.d 去加载不存在/不匹配的模块并反复报
"found duplicate builtin module ..."。这里把 kmod-* 与 kernel 包从 rootfs 的
文件、包管理元数据（25.12 apk：/lib/apk/db/installed + /etc/apk/world；
24.10 opkg：/usr/lib/opkg/status）与 /etc/modules.d 条目中彻底清掉，
并移除其余包依赖里对 kmod-* / kernel 的引用。

用法: clean-kmod.py <rootfs_dir>
"""
import glob
import io
import os
import re
import shutil
import sys
import tarfile

OPKG_DEP_RE = re.compile(r'^(Depends|Pre-Depends): (.*)$')
APK_DEP_RE = re.compile(r'^D:\s?(.*)$')


def is_drop_name(name):
    return name.startswith('kmod-') or name == 'kernel'


def dep_base(token):
    return re.split(r'[<>=~]', token, 1)[0]


def drop_tokens(tokens):
    return [t for t in tokens if not is_drop_name(dep_base(t))]


# ---------------- opkg ----------------

def strip_opkg_deps(text):
    out = []
    changed = False
    for line in text.split('\n'):
        m = OPKG_DEP_RE.match(line)
        if not m:
            out.append(line)
            continue
        tokens = [t.strip() for t in m.group(2).split(',') if t.strip()]
        kept = drop_tokens(tokens)
        if kept != tokens:
            changed = True
        if kept:
            out.append('%s: %s' % (m.group(1), ', '.join(kept)))
    return '\n'.join(out), changed


def clean_opkg(root):
    status = os.path.join(root, 'usr/lib/opkg/status')
    info = os.path.join(root, 'usr/lib/opkg/info')
    text = open(status, encoding='utf-8', errors='replace').read()
    blocks = text.split('\n\n')
    removed = []
    kept = []
    for b in blocks:
        if not b.strip():
            continue
        m = re.search(r'(?m)^Package: (\S+)$', b)
        name = m.group(1) if m else ''
        if is_drop_name(name):
            removed.append(name)
        else:
            kept.append(b)

    removed_set = set(removed)
    nfiles = 0
    for pkg in removed:
        listfile = os.path.join(info, pkg + '.list')
        if os.path.isfile(listfile):
            for line in open(listfile, encoding='utf-8', errors='replace'):
                rel = line.strip()
                if not rel or not rel.startswith('/'):
                    continue
                full = os.path.join(root, rel.lstrip('/'))
                if os.path.islink(full) or os.path.isfile(full):
                    try:
                        os.remove(full)
                        nfiles += 1
                    except OSError:
                        pass
        for path in glob.glob(os.path.join(info, pkg + '.*')):
            try:
                os.remove(path)
            except OSError:
                pass

    new_kept = []
    stripped = 0
    for b in kept:
        nb, ch = strip_opkg_deps(b)
        if ch:
            stripped += 1
        new_kept.append(nb)
    with open(status, 'w', encoding='utf-8') as f:
        f.write('\n\n'.join(new_kept) + '\n')

    cstripped = 0
    for cf in glob.glob(os.path.join(info, '*.control')):
        pkg = os.path.basename(cf)[:-8]
        if pkg in removed_set:
            continue
        ctext = open(cf, encoding='utf-8', errors='replace').read()
        ntext, ch = strip_opkg_deps(ctext)
        if ch:
            cstripped += 1
            with open(cf, 'w', encoding='utf-8') as f:
                f.write(ntext)

    print('clean-kmod[opkg]: removed %d packages (kmod-* + kernel), %d files, '
          'stripped deps from %d status / %d control stanzas'
          % (len(removed), nfiles, stripped, cstripped))


# ---------------- apk ----------------

def clean_apk(root):
    db = os.path.join(root, 'lib/apk/db/installed')
    world = os.path.join(root, 'etc/apk/world')
    text = open(db, encoding='utf-8', errors='replace').read()
    records = [b for b in text.split('\n\n') if b.strip()]
    removed = []
    kept = []
    for rec in records:
        m = re.search(r'(?m)^P:\s?(\S+)$', rec)
        name = m.group(1) if m else ''
        if is_drop_name(name):
            removed.append((name, rec))
        else:
            kept.append(rec)

    removed_set = {n for n, _ in removed}
    nfiles = 0
    dirs = set()
    for name, rec in removed:
        for line in rec.split('\n'):
            if line.startswith('R:'):
                rel = line[2:].strip()
                if not rel:
                    continue
                full = os.path.join(root, rel.lstrip('/'))
                if os.path.islink(full) or os.path.isfile(full):
                    try:
                        os.remove(full)
                        nfiles += 1
                    except OSError:
                        pass
            elif line.startswith('F:'):
                rel = line[2:].strip()
                if rel and rel != '/':
                    dirs.add(os.path.join(root, rel.lstrip('/')))
    for d in sorted(dirs, key=lambda p: p.count(os.sep), reverse=True):
        try:
            os.rmdir(d)
        except OSError:
            pass

    new_kept = []
    stripped = 0
    for rec in kept:
        out = []
        ch = False
        for line in rec.split('\n'):
            m = APK_DEP_RE.match(line)
            if m:
                tokens = [t for t in re.split(r'[,\s]+', m.group(1).strip()) if t]
                kept_tokens = drop_tokens(tokens)
                if kept_tokens != tokens:
                    ch = True
                if kept_tokens:
                    out.append('D: ' + ' '.join(kept_tokens))
            else:
                out.append(line)
        if ch:
            stripped += 1
        new_kept.append('\n'.join(out))
    with open(db, 'w', encoding='utf-8') as f:
        f.write('\n\n'.join(new_kept) + '\n')

    wstripped = 0
    if os.path.isfile(world):
        lines = open(world, encoding='utf-8', errors='replace').read().split('\n')
        nlines = []
        for ln in lines:
            s = ln.strip()
            if s and not s.startswith('#'):
                tokens = s.split()
                kept_tokens = drop_tokens(tokens)
                if kept_tokens != tokens:
                    wstripped += 1
                if kept_tokens:
                    nlines.append(' '.join(kept_tokens))
            else:
                nlines.append(ln)
        with open(world, 'w', encoding='utf-8') as f:
            f.write('\n'.join(nlines))

    scripts = os.path.join(root, 'lib/apk/db/scripts.tar')
    nscripts = 0
    if os.path.isfile(scripts):
        try:
            tf = tarfile.open(scripts, 'r:*')
            members = tf.getmembers()
            keep_members = []
            for mem in members:
                if any(mem.name.startswith(p + '-') for p in removed_set):
                    nscripts += 1
                else:
                    data = tf.extractfile(mem).read() if mem.isfile() else None
                    keep_members.append((mem, data))
            tf.close()
            tmp = scripts + '.new'
            out = tarfile.open(tmp, 'w')
            for mem, data in keep_members:
                mem2 = tarfile.TarInfo(mem.name)
                mem2.mode = mem.mode
                mem2.uid = mem.uid
                mem2.gid = mem.gid
                mem2.mtime = mem.mtime
                mem2.type = mem.type
                mem2.linkname = mem.linkname
                if data is not None:
                    mem2.size = len(data)
                    out.addfile(mem2, io.BytesIO(data))
                else:
                    out.addfile(mem2)
            out.close()
            os.replace(tmp, scripts)
        except Exception:
            pass

    triggers = os.path.join(root, 'lib/apk/db/triggers')
    if os.path.isfile(triggers):
        lines = open(triggers, encoding='utf-8', errors='replace').read().split('\n')
        nlines = [ln for ln in lines
                  if not any(ln.startswith(p + '-') or ln.startswith(p + ' ')
                             for p in removed_set)]
        if nlines != lines:
            with open(triggers, 'w', encoding='utf-8') as f:
                f.write('\n'.join(nlines))

    print('clean-kmod[apk]: removed %d packages (kmod-* + kernel), %d files, '
          'stripped deps from %d installed stanzas / %d world lines, %d script entries'
          % (len(removed), nfiles, stripped, wstripped, nscripts))


def main(root):
    root = os.path.abspath(root)
    moddir = os.path.join(root, 'lib/modules')
    if os.path.isdir(moddir):
        for d in os.listdir(moddir):
            p = os.path.join(moddir, d)
            if os.path.isdir(p) and not os.path.islink(p):
                shutil.rmtree(p)
            else:
                os.remove(p)
        try:
            os.rmdir(moddir)
        except OSError:
            pass

    apk_db = os.path.join(root, 'lib/apk/db/installed')
    opkg_status = os.path.join(root, 'usr/lib/opkg/status')
    if os.path.isfile(apk_db):
        clean_apk(root)
    elif os.path.isfile(opkg_status):
        clean_opkg(root)
    else:
        sys.exit('clean-kmod: neither %s nor %s found' % (apk_db, opkg_status))


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: clean-kmod.py <rootfs_dir>')
    main(sys.argv[1])
