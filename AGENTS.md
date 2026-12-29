# Boxime 开发规范

## 架构原则

- **核心下沉 Rust**：布局几何、手势与气泡状态机、拼音/九键词格解码、多信号排序、个人动态语言模型、官方 `librime` 适配、NPU 异步推理与 FFI 均位于 `rust/crates/`，前端保持极薄。
- **性能预算**：按键快路径（Frame 0）< 5 ms；NPU 异步精排与联想（Frame 1）5–15 ms，并按 `generation_id` 随时取消过期任务；禁止在按键热路径阻塞 I/O。
- **注释原则**：注释只解释「为什么」与关键不变量，不复述代码字面逻辑；界面与文档保持克制、简洁。

## Git 提交规范

- 严格使用 Conventional Commits：`type(scope): 简洁摘要`（如 `feat(decoder): 实现九键与全拼联合词格 Viterbi 解码`）。
- 常用 type：`feat`、`fix`、`perf`、`refactor`、`test`、`bench`、`docs`、`build`、`chore`。
- 禁止提交大体积二进制或本地环境文件（`.apk`、`.bin`、`.bxlex`、`.bxlm`、`.onnx`、`.gram`、`.so`、`local.properties`、`keystore.properties`）。
- 正文仅在架构决策或原因不明显时补充一两句，不写调试流水或尝试记录。
