#!/usr/bin/env python3
"""
make_repo.py — 把 debs/ 目录生成成 Sileo / Zebra / Cydia 可用的 APT 源

用法：
    python3 ci/make_repo.py debs --origin https://user.github.io/repo --out public

产出（全部可直接丢进 gh-pages）：
    public/debs/*.deb
    public/Packages
    public/Packages.gz
    public/Release
    public/index.html      ← 带 sileo:// 一键添加按钮
"""

import argparse
import gzip
import hashlib
import os
import shutil
import subprocess
import sys
from datetime import datetime, timezone

FIELDS = [
    "Package", "Name", "Version", "Architecture", "Depends",
    "Pre-Depends", "Conflicts", "Replaces", "Provides", "Section",
    "Maintainer", "Author", "Description", "Homepage", "Icon", "Tag",
]


def dpkg_deb_field(deb_path: str, field: str) -> str:
    """用 dpkg-deb 读控制字段；优先系统里的，其次 Theos 自带的。"""
    for exe in (shutil.which("dpkg-deb"), os.path.join(os.environ.get("THEOS", ""), "bin", "dpkg-deb")):
        if exe and os.path.exists(exe):
            try:
                out = subprocess.run([exe, "-f", deb_path, field],
                                     capture_output=True, text=True, check=True)
                return out.stdout.strip()
            except subprocess.CalledProcessError:
                return ""
    sys.exit("找不到 dpkg-deb，请先安装 dpkg-dev")


def sha(path: str, algo: str) -> str:
    h = hashlib.new(algo)
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("debdir")
    ap.add_argument("--origin", required=True, help="https://<user>.github.io/<repo>")
    ap.add_argument("--out", default="public")
    ap.add_argument("--label", default="IOS27 StatusBar Repo")
    args = ap.parse_args()

    origin = args.origin.rstrip("/")
    out_debs = os.path.join(args.out, "debs")
    os.makedirs(out_debs, exist_ok=True)

    debs = sorted(f for f in os.listdir(args.debdir) if f.endswith(".deb"))
    if not debs:
        sys.exit("debs 目录里没有 .deb")

    stanzas = []
    for name in debs:
        src = os.path.join(args.debdir, name)
        dst = os.path.join(out_debs, name)
        shutil.copy2(src, dst)

        stanza = []
        for field in FIELDS:
            value = dpkg_deb_field(src, field)
            if value:
                stanza.append(f"{field}: {value}")

        size = os.path.getsize(dst)
        stanza.append(f"Filename: debs/{name}")
        stanza.append(f"Size: {size}")
        stanza.append(f"MD5sum: {sha(dst, 'md5')}")
        stanza.append(f"SHA1: {sha(dst, 'sha1')}")
        stanza.append(f"SHA256: {sha(dst, 'sha256')}")

        stanzas.append("\n".join(stanza))
        print(f"[repo] {name}  ({size} bytes)")

    packages_path = os.path.join(args.out, "Packages")
    body = "\n\n".join(stanzas) + "\n"
    with open(packages_path, "w", encoding="utf-8") as f:
        f.write(body)
    with open(packages_path, "rb") as f, gzip.open(packages_path + ".gz", "wb") as gz:
        gz.write(f.read())

    release = "\n".join([
        f"Origin: {args.label}",
        f"Label: {args.label}",
        "Suite: stable",
        "Version: 1.0",
        "Codename: ios",
        "Architectures: iphoneos-arm64 iphoneos-arm",
        "Components: main",
        "Description: 自建 Sileo 源（rootless / Dopamine）",
        f"Date: {datetime.now(timezone.utc).strftime('%a, %d %b %Y %H:%M:%S UTC')}",
    ]) + "\n"
    with open(os.path.join(args.out, "Release"), "w", encoding="utf-8") as f:
        f.write(release)

    html = f"""<!doctype html>
<html lang="zh-CN"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{args.label}</title>
<style>
body{{font:16px/1.6 -apple-system,system-ui,sans-serif;max-width:640px;margin:40px auto;padding:0 20px;color:#1c1c1e}}
a.btn{{display:block;padding:14px;border-radius:12px;background:#0a84ff;color:#fff;text-align:center;
text-decoration:none;font-weight:600;margin:12px 0}}
code{{background:#f2f2f7;padding:2px 6px;border-radius:6px}}
</style></head>
<body>
<h2>{args.label}</h2>
<p>共 {len(debs)} 个包，架构 <code>iphoneos-arm64</code>，Dopamine / ElleKit / Sileo 适用。</p>
<a class="btn" href="sileo://source/{origin}">用 Sileo 添加此源</a>
<a class="btn" href="cydia://url/https://cydia.saurik.com/api/share#?source={origin}">用 Cydia/Zebra 添加</a>
<p>手动添加：<code>{origin}</code></p>
<ul>
{''.join(f'<li>{n}</li>' for n in debs)}
</ul>
</body></html>
"""
    with open(os.path.join(args.out, "index.html"), "w", encoding="utf-8") as f:
        f.write(html)

    # GitHub Pages 不做 Jekyll 处理，避免 Packages 等文件被忽略
    open(os.path.join(args.out, ".nojekyll"), "w").close()

    print(f"[repo] 完成：{args.out}  (Packages / Packages.gz / Release / index.html)")


if __name__ == "__main__":
    main()
