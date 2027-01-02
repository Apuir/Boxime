"""Run from a Linux Boxime checkout with the v1.0.1 arm64 APK and offline Cargo cache."""
import argparse
import ctypes as c
import hashlib
import json
import os
import subprocess
import tempfile
import zipfile
from pathlib import Path

APK_DIGEST = "a69f787762bfc51fb5e662a91e0a2ae6df81f794290b7e74f91fa3b3dde5e529"
HERE = Path(__file__).resolve().parent
parser = argparse.ArgumentParser()
parser.add_argument("--apk", type=Path, default=Path("app/build/app/outputs/flutter-apk/Boxime-1.0.1-arm64-v8a.apk"))
parser.add_argument("--check-build", type=Path, action="append", default=[],
                    help="Verify this build contains only the public starter files and compiles the same lexicon")
parser.add_argument("--full", action="store_true",
                    help="Also compare correction, stress the engine and replay seeded sessions on this lexicon")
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


def compile_starter(path, root, expected=None):
    with zipfile.ZipFile(path) as apk:
        files = [f for f in apk.infolist() if f.filename.startswith("assets/rime/")]
        if expected is not None:
            # Only extract files matching the pinned release, minus its private-state artifacts.
            if len(files) != len(expected) or {f.filename for f in files} != expected.keys():
                raise ValueError("构建包的方案目录有缺失或多余文件，请核查学习库及本地配置")
        for file in files:
            if expected is not None:
                reference = expected[file.filename]
                if file.file_size != reference.stat().st_size or apk.read(file) != reference.read_bytes():
                    raise ValueError("内置方案内容变化，请单独评估词库变化")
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
    return lex


with tempfile.TemporaryDirectory(prefix="boxime-eval-") as work:
    root = Path(work)
    lex = compile_starter(args.apk, root)
    excluded = {"agents.md", "sync", "user.yaml", "installation.yaml"}
    expected = {
        file.relative_to(root).as_posix(): file
        for file in (root / "assets/rime").rglob("*")
        if file.is_file() and not any(
            part.lower() in excluded or part.lower().endswith((".userdb", ".userdb.txt"))
            for part in file.relative_to(root).parts
        )
    }
    for i, path in enumerate(args.check_build):
        built = compile_starter(path, root / f"build-{i}", expected)
        with lex.open("rb") as original, built.open("rb") as candidate:
            while True:
                chunk = original.read(1048576)
                if chunk != candidate.read(1048576):
                    raise ValueError("编译后的词库与固定基线不一致")
                if not chunk:
                    break
        print(f"{path.name} verified {len(expected)} assets and identical .bxlex", flush=True)
    for cases in [HERE / "cases/core_cases.json", HERE / "cases/extended.json", HERE / "cases/holdout.json"]:
        print(cases.name, flush=True)
        subprocess.run([bin_dir / "boxime-bench", "eval", "--lexicon", lex, "--cases", cases], check=True)
    if args.full:
        subprocess.run([bin_dir / "boxime-bench", "compare-typos", "--lexicon", lex,
                        "--cases", HERE / "cases"], check=True)
        subprocess.run([bin_dir / "boxime-bench", "stress", "--lexicon", lex, "--rounds", "10"], check=True)
        subprocess.run(["cargo", "test", "--locked", "--offline", "--release", "--manifest-path",
                        "rust/Cargo.toml", "-p", "boxime-engine", "--test", "random_sessions"],
                       env={**os.environ, "BOXIME_TEST_LEXICON": str(lex)}, check=True)
