from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from isolate import SPLITS, isolate, reserved_cases


class SplitFilter(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.source = Path(temp.name)
        self.output = self.source / "filtered"
        self.reserved = reserved_cases()
        for split in SPLITS:
            self.write(split, "")

    def write(self, split, content):
        (self.source / (split + ".txt")).write_text(content, encoding="utf-8")

    def test_normalized_split_priority_and_mixed_terms(self):
        self.write("test", "运行ＰＣＢ检查。\n")
        self.write("val", "运行 pcb 检查!\n设计电源电路\n")
        self.write("train", "运行PCB检查\n设计电源 电路\n用Rust构建命令行\n")
        stats = isolate(self.source, self.output, self.reserved)
        self.assertEqual(stats["train.kept"], 1)
        self.assertEqual(stats["train.mixed"], 1)
        self.assertEqual(stats["val.duplicate"], 1)
        self.assertEqual(stats["train.duplicate"], 2)
        with self.assertRaises(FileExistsError):
            isolate(self.source, self.output, self.reserved)

    def test_benchmark_contact_code_and_spam(self):
        self.write("train", "请注意到家了 跟我说一声。\n邮局\n合并分支\n"
                   "联系 sample@example.org\n验证码 1234\n啦啦啦啦啦啦\n")
        stats = isolate(self.source, self.output, self.reserved)
        self.assertEqual(stats["train.benchmark"], 2)
        self.assertEqual(stats["train.contact_or_code"], 2)
        self.assertEqual(stats["train.filtered"], 1)
        self.assertEqual((self.output / "train.txt").read_text(encoding="utf-8"), "合并分支\n")

    def test_error_never_publishes_partial_results(self):
        self.write("train", "你好\n")
        with self.assertRaises(ValueError):
            isolate(self.source, self.output, self.reserved)
        self.assertFalse(self.output.exists())
        self.assertEqual((self.source / "train.txt").read_text(encoding="utf-8"), "你好\n")


if __name__ == "__main__":
    unittest.main()
