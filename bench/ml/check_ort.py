"""Exercise real ORT allocation boundaries with temporary, untrained test graphs."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile

import onnx
from onnx import TensorProto as T, helper as h


def make_graph(root, width):
    root.mkdir()
    vocab = ["<pad>", "<unk>", "<bos>", "<eos>", "日", "月", "星", "云"]
    (root / "vocab.json").write_text(json.dumps(vocab))
    info = h.make_tensor_value_info
    inputs = [info(name, T.INT32, [1, "seq"]) for name in
              ("input_ids", "position_ids", "cache_positions")]
    inputs.append(info("attention_mask", T.FLOAT, [1, 1, "seq", 16]))
    outputs = [info("logits", T.FLOAT, [1, "seq", width])]
    weights = h.make_tensor("table", T.FLOAT, [8, width], list(range(width)) * 8)
    nodes = [h.make_node("Gather", ["table", "input_ids"], ["logits"], axis=0)]
    for suffix in ("key_0", "value_0"):
        shape = [1, 1, 16, 4]
        inputs.append(info("past_" + suffix, T.FLOAT, shape))
        outputs.append(info("present_" + suffix, T.FLOAT, shape))
        nodes.append(h.make_node("Identity", ["past_" + suffix], ["present_" + suffix]))
    graph = h.make_graph(nodes, "interface", inputs, outputs, [weights])
    model = h.make_model(graph, opset_imports=[h.make_opsetid("", 16)], ir_version=8)
    onnx.checker.check_model(model)
    data = model.SerializeToString()
    (root / "test.onnx").write_bytes(data)
    manifest = dict(format="boxime-ctx-v2", model_name="interface-test", model_version="1",
                    max_context_chars=8, tokenizer=dict(file="vocab.json"),
                    architecture=dict(vocab_size=8, embed_dim=4, dim=4, layers=1, heads=1,
                                      kv_heads=1, head_dim=4, kv_max_len=16,
                                      prefix_max_len=8, tree_max_nodes=8),
                    cpu=dict(file="test.onnx", sha256=hashlib.sha256(data).hexdigest(),
                             quantization="FP32", dynamic_seq=True))
    (root / "manifest.json").write_text(json.dumps(manifest))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        make_graph(Path(temp) / "good", 8)
        make_graph(Path(temp) / "short", 7)
        subprocess.run(["cargo", "test", "-p", "boxime-ai", "ort_tensor_bounds", "--", "--nocapture"],
                       cwd=Path(__file__).resolve().parents[2] / "rust", check=True,
                       env={**os.environ, "BOXIME_TEST_GRAPH": temp})
