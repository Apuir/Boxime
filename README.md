# 纸箱输入法 · Boxime

> 一款基于 Rust 多线程核心引擎与 Flutter 前端的独立中文输入法，原生支持万象拼音及任意标准 Rime 方案，并针对端侧 NPU（高通骁龙 Hexagon）设计低延迟异步推理管线。

## 架构概览

| 模块 | 职责 |
|---|---|
| `rust/crates/boxime-core` | 领域模型、按键事件、候选与组合状态、全局配置 |
| `rust/crates/boxime-layout` | 九键 / 26 键 / 数字 / 符号四套键盘几何、底行排布、气泡与上滑手势、全面屏快捷键条及 Boxime Craft 主题体系 |
| `rust/crates/boxime-lexicon` | Rime/万象 `.dict.yaml` 词库编译器与零拷贝 mmap 二进制词典（`.bxlex`） |
| `rust/crates/boxime-decoder` | 26 键与九键联合 Syllable/Word Lattice DAG + Beam Viterbi / N-Best 解码器（模糊音、简拼、邻键纠错、音节锁定、O(1) 单字流） |
| `rust/crates/boxime-ranker` | 长度归一 Kneser-Ney 静态语言模型、带时间衰减与 8 秒误选回滚的个人动态用户模型、多信号融合排序 |
| `rust/crates/boxime-rime` | 官方 `rime/librime` C API 动态适配器（支持切换任意标准 Rime 方案） |
| `rust/crates/boxime-ai` | 端侧异步推理层：支持 `boxime-ctx-v2` 单文件动态 INT8（Prefix KV-Cache + 只读 Tree-Mask 多词候选重排）及高通 Hexagon HTP 静态分桶 + XNNPACK 兜底 |
| `rust/crates/boxime-engine` | 多线程引擎编排（快路径 Frame 0 + 静默 KV 预热 + 停顿联想 / NPU 异步精排 Frame 1 + 代次号取消） |
| `rust/crates/boxime-ffi` | 面向 `dart:ffi` 与轻量 JNI 的零拷贝 C ABI |
| `rust/crates/boxime-bench` | 词库编译、交互式调试与离线回归评测 CLI |
| `app/` | Flutter 前端与极薄 Android `InputMethodService` 壳 |
| `bench/` | 离线评测用例集（全拼、九键、短码、简拼、音节锁定、邻键纠错、英文原样） |
| `ml/` | 日常中文语料构建、KenLM 4-gram 与轻量化 QAT 神经模型训练/导出管线（独立子模块 [Boxime-ml](https://github.com/Apuir/Boxime-ml)） |
| `ml-ctx/` | 均衡 14M 上下文停顿联想与候选重排模型管线（确定性 16k 混合词表、Tree-Mask KV-Cache 导出、支持自动复用 `ml/` 云盘语料与 Colab 训练，独立子模块 [Boxime-ml-ctx](https://github.com/Apuir/Boxime-ml-ctx)） |
| `docs/` | 架构设计、FII 契约与性能门控文档 |

## 本地快速验证

首次克隆或拉取后需初始化子模块：`git clone --recurse-submodules <仓库>`，已有仓库执行 `git submodule update --init --recursive`；模型训练流程见 `ml/README.md` 与 `ml-ctx/README.md`。

```bash
# 运行全部 Rust 单元测试
cargo test --manifest-path rust/Cargo.toml --workspace

# 从万象词库编译 .bxlex 并跑离线评测
cargo run --manifest-path rust/Cargo.toml --release -p boxime-bench -- \
  compile --rime-dir ~/.local/share/fcitx5/rime --out bench/work/wanxiang.bxlex

cargo run --manifest-path rust/Cargo.toml --release -p boxime-bench -- \
  eval --lexicon bench/work/wanxiang.bxlex --cases bench/cases/core_cases.json
```

## 许可与隐私

Boxime 原创代码以 Apache License 2.0 授权，全文见 [`LICENSE`](LICENSE)。内置万象拼音词库（CC BY 4.0）及第三方组件的署名、许可文本与修改说明见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) 与 [`licenses/`](licenses/)。数据处理与权限说明见 [`PRIVACY.md`](PRIVACY.md)。`ml/` 和 `ml-ctx/` 是独立子模块，训练代码均采用 Apache License 2.0，不随 APK 分发。
