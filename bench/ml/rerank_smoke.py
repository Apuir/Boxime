"""Small CPU-only experiment using synthetic homophone pairs, no weights or network."""
import json

from isolate import canonical, reserved_cases

import torch
import torch.nn.functional as F
from ctx_lm.model import BoximeCtxLM, CtxConfig, sequential_inputs
from ctx_lm.tokenizer import BOS_ID, PAD_ID, RESERVED, HybridTokenizer

# Each pair shares Pinyin. Swap positive and negative roles with the context.
PAIRS = [
    ("连接", "蓝牙设备", "链接", "网页地址"),
    ("元件", "PCB电路", "原件", "合同文件"),
    ("调试", "Rust程序", "调适", "心理状态"),
    ("编译", "C语言程序", "变异", "文字字形"),
    ("图层", "插画文件", "涂层", "金属表面"),
    ("配置", "软件运行", "配制", "饮料原料"),
    ("设置", "通知权限", "摄制", "纪录片"),
    ("记录", "运行日志", "纪录", "比赛成绩"),
]
TRAIN = ("查看{}的", "确认{}的", "请检查{}的", "请再次修改{}的")
TEST = ("请再次确认{}的", "请查看{}的")
SEEDS = (11, 23, 47)


def examples(patterns):
    return [
        (template.format(hint), target, other)
        for a, left, b, right in PAIRS
        for hint, target, other in [(left, a, b), (right, b, a)]
        for template in patterns
    ]


def batch(tokenizer, rows):
    contexts = [[BOS_ID, *tokenizer.encode(prefix)] for prefix, _, _ in rows]
    pair = torch.tensor([[tokenizer.lookup_exact(a), tokenizer.lookup_exact(b)] for _, a, b in rows])
    ends = torch.tensor([len(seq) - 1 for seq in contexts])
    tokens = torch.nn.utils.rnn.pad_sequence(
        [torch.tensor(seq) for seq in contexts], batch_first=True, padding_value=PAD_ID
    )
    return sequential_inputs(tokens, p_max=24, cached=False), ends, pair


def forward(model, inputs):
    args, ends, pair = inputs
    logits = model(*args)[0][torch.arange(len(ends)), ends]
    scores = logits.gather(1, pair)
    return F.cross_entropy(logits, pair[:, 0]), scores[:, 0] - scores[:, 1]


def run():
    torch.set_num_threads(1)
    train, test = examples(TRAIN), examples(TEST)
    reserved = reserved_cases()
    keys = [canonical(x + y) for x, y, _ in train + test]
    if len(set(keys)) != len(keys) or any(map(reserved.contains, keys)):
        raise ValueError("Synthetic split overlap")
    chars = set("".join(x for x, _, _ in train))
    targets = {y for _, y, _ in train}
    tokenizer = HybridTokenizer([*RESERVED, *sorted(chars), *sorted(targets)])
    fit, check = batch(tokenizer, train), batch(tokenizer, test)
    cfg = CtxConfig(vocab_size=tokenizer.vocab_size, dim=32, embed_dim=16, layers=2,
                    heads=4, kv_heads=2, hidden=64, p_max=24, prefix_max=16, tree_max=8)
    for seed in SEEDS:
        for pair_weight in (0., 0.5):
            torch.manual_seed(seed)
            model = BoximeCtxLM(cfg)
            optim = torch.optim.AdamW(model.parameters(), lr=0.003)
            for _ in range(32):
                optim.zero_grad()
                ce, margin = forward(model, fit)
                loss = ce + pair_weight * F.softplus(-margin).mean()
                if not torch.isfinite(loss):
                    raise ValueError("Non-finite loss")
                loss.backward()
                optim.step()
            report = {"seed": seed, "pairs": len(test), "pair_weight": pair_weight,
                      "parameters": sum(p.numel() for p in model.parameters())}
            with torch.inference_mode():
                model.eval()
                _, reference = forward(model, check)
                for bits, label in [(0, "fp32"), (16, "w8a16_fake"), (8, "w8a8_fake")]:
                    model.qat_bits = bits
                    _, margin = forward(model, check)
                    if not torch.isfinite(margin).all():
                        raise ValueError("Non-finite logits")
                    report[label] = {"correct": int((margin > 0).sum()),
                                     "margin_mae": round(float((margin-reference).abs().mean()), 6)}
            print(json.dumps(report))


if __name__ == "__main__":
    run()
