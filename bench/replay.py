"""Run from a Linux Boxime checkout with the v1.0.1 arm64 APK and offline Cargo cache."""
import argparse
import ctypes as c
import hashlib
import json
import subprocess
import tempfile
import zipfile
from pathlib import Path

APK_DIGEST = "a69f787762bfc51fb5e662a91e0a2ae6df81f794290b7e74f91fa3b3dde5e529"
HERE = Path(__file__).resolve().parent
parser = argparse.ArgumentParser()
parser.add_argument("--apk", type=Path, default=Path("app/build/app/outputs/flutter-apk/Boxime-1.0.1-arm64-v8a.apk"))
args = parser.parse_args()
with args.apk.open("rb") as f:
    digest = hashlib.sha256()
    for block in iter(lambda: f.read(1048576), b""):
        digest.update(block)
if digest.hexdigest() != APK_DIGEST:
    raise SystemExit("本次比较固定使用 v1.0.1 发版词库，所选 APK 校验不符。")
subprocess.run(["cargo", "build", "--locked", "--offline", "--release",
                "--manifest-path", "rust/Cargo.toml", "-p", "boxime-ffi", "-p", "boxime-bench"], check=True)
metadata = subprocess.check_output(["cargo", "metadata", "--no-deps", "--offline",
                                    "--format-version=1", "--manifest-path", "rust/Cargo.toml"])
bin_dir = Path(json.loads(metadata)["target_directory"]) / "release"
lib = c.CDLL(str(bin_dir / "libboxime_ffi.so"))
compile_dict = lib.boxime_lexicon_compile_schema
compile_dict.restype = c.c_void_p
compile_dict.argtypes = [c.c_char_p] * 3
lib.boxime_string_free.argtypes = [c.c_void_p]
lib.boxime_string_free.restype = None
with tempfile.TemporaryDirectory(prefix="boxime-eval-") as work:
    root = Path(work)
    with zipfile.ZipFile(args.apk) as apk:
        for file in apk.namelist():
            if file.startswith("assets/rime/"):
                apk.extract(file, root)
    lex = root / "wanxiang.bxlex"
    ptr = compile_dict(bytes(root / "assets/rime"), b"wanxiang", bytes(lex))
    if not ptr:
        raise RuntimeError("无法编译词库")
    try:
        status = json.loads(c.string_at(ptr))
    finally:
        lib.boxime_string_free(ptr)
    if not status.get("ok"):
        raise RuntimeError(status)
    print(status, flush=True)
    for cases in [HERE / "cases/core_cases.json", HERE / "cases/extended.json", HERE / "cases/holdout.json"]:
        print(cases.name, flush=True)
        subprocess.run([bin_dir / "boxime-bench", "eval", "--lexicon", lex, "--cases", cases], check=True)
