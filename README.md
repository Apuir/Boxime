# 纸箱输入法 · Boxime

Boxime 是一款本地优先的 Android 中文输入法。Rust 处理全拼、九键、双拼、词典和学习，Flutter 绘制键盘和设置，Android 输入法服务负责与编辑器交互。基础输入不依赖联网或神经模型。

[下载 v1.0.2](https://github.com/Apuir/Boxime/releases/tag/v1.0.2) · [更新说明与校验值](docs/releases/v1.0.2.md) · [隐私说明](PRIVACY.md)

适用于 Android 8.0 及以上的 arm64-v8a 设备。已安装官方 v1.0.1 的用户可以直接覆盖更新。请勿为安装签名不同的 Debug 包卸载有数据的原版。

开发资料包括[开发记录](docs/DEVELOPMENT_PROGRESS.md)、[离线与真机基准](docs/BENCHMARKS.md)、[架构](docs/ARCHITECTURE.md)和[验收计划](docs/ROADMAP.md)。

## 开始输入

在 Android 中启用纸箱输入法并选择为当前输入法。在设置首页选择「布局与尺寸」，设置九键、全键或手写。可在「输入测试」试用键盘，搜索设置可直接定位功能。

| 功能 | 操作 |
|---|---|
| 双拼 | 「输入与引擎」→「26 键拼音方案」。默认全拼。小鹤、自然码、微软、搜狗对应“北京”的编码分别为 `bwjk`、`bzjy`、`bzj;`、`bzj;`。自定义映射每行一项，如 `xx=han`，用 `v` 表示 ü。清空自定义项恢复预设，切回全拼前请保存需要的映射 |
| 局部改词 | 全拼或九键整句首选能逐字对齐音节时，点预编辑音节，选替换词，可继续修改和撤销，再确认上屏。九键侧栏区分推断音节和手动锁定 |
| 已上屏重选 | 打开「文本编辑」→「重选原词」。仅用于当前普通会话最近一次完整中文上屏，最长 30 秒。移动光标、切换输入框、编辑器无法核实原词或选区时取消 |
| 双击空格 | 「反馈与手势」中手动开启。在文字后 360 毫秒内连续按两次空格，中文输入句号，英文输入句点和空格。密码、无痕、已带标点或编辑器未确认光标时不替换 |
| 无痕 | 工具箱开关，或在「隐私与无痕输入」添加应用包名。自动停止个人学习和剪贴板记录。密码框只直接输入 |
| 个人词库 | 长按候选进行固定、取消固定、减少推荐、忘记或复制。在「个人词库」搜索、增改、指定拼音、批量管理。普通分段选词可形成自动词条 |
| 剪贴板和常用语 | 键盘按置顶、链接、邮箱、多行或文本筛选，设置页可按分组和正文搜索。键盘清空会保留置顶。常用语粘贴时按本地时间展开 `{{boxime.date}}`、`{{boxime.time}}`、`{{boxime.weekday}}`，在变量前加反斜杠保留字面值 |
| 本地转换 | 在工具箱主动开启。试输入 `123*456`、`100mm`、`1234.56`、`date`、`xq`、`time`、`md`、`url`。候选保留原文，点选后才使用转换结果 |

### 方案与专业词包

当前 Android 包使用 Rust 读取方案声明的拼音词典、依赖与导入表，编译为 `.bxlex`。在「Rime 方案管理」导入文件或目录，选择方案并部署。支持经校验的预编译词库。可选[软件、电子、科研、办公词包](word-packs/README.md)共 206 条，按需导入，移除后重新部署。

仓库有 `librime` 动态适配器。当前 APK 未内置 `librime.so`，安卓词典编译路径不执行 Rime 的 Lua、插件和完整拼写规则。导入文件成功不保证方案行为一致。尚未实现完整五笔字型或全套 OpenCC 转换。离线五笔画按笔顺查字，可点按或书写横、竖、撇、捺、折，点与捺共键。自由手写依赖可用的 ML Kit 模型。

### 语音与离线模型

- 双语语音可在语音设置中下载，或复制官方下载地址，在其他设备获取 `sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20.tar.bz2` 后直接导入原包。安装需至少 700 MiB 可用空间。在面板点按录音或按住说话、松开上屏、上滑取消。可关闭静音自动停止，预览并修订识别结果。
- 在「离线模型」选择含 `manifest.json`、词表和匹配 ONNX 权重的可信目录，或提供 `daily.bxlm`。查看加载状态、运行后端、最近推理耗时和占用空间。更新保留上一版，可回退。卸载只移除该页托管的版本。安装后请核对运行状态，基础输入可独立工作。
- APK 带推理运行库，未预装神经或统计语言模型。暂未提供正式权重下载。训练和导出说明见 [ml](ml/README.md)、[ml-ctx](ml-ctx/README.md)，[语料隔离与推理测试](bench/ml/README.md)可离线运行。

## 更新与迁移

旧设置缺少新字段时使用默认值，保留已有工具栏和导航栏配置。个人词库按需扩展 SQLite 表，无需清空旧库。换设备或测试升级前可分别导出三类数据。**备份没有加密**，请留意云盘的自动同步。

1. 在「备份与恢复」选择设置、主题、键位、常用语，导出 JSON。恢复时预览选项。所选设置和键位会覆盖对应项，自定义主题和常用语按标识合并。支持旧版备份迁移。剪贴板历史、无痕名单及相关敏感偏好留在本机。
2. 在「个人词库」菜单分别选择手动和固定词条、自动造词和学习记录。后者可能包含前文。导入时检查同名冲突并决定是否覆盖。重置用户词频会清除学习记录和自动造词，保留手动词条。
3. 在「Rime 方案管理」导出方案 ZIP，恢复时预览冲突，默认保留本机同名文件。恢复后重新部署。模型、编译词典、同步目录和个人学习库不通过此途径迁移。请单独保管自定义词典和原始模型。

## 本地构建与验证

在仓库根目录执行。训练子模块可用 `git submodule update --init --recursive` 初始化。当前 Android 配置使用 SDK 36、NDK 28.2.13676358、最低 API 26、arm64-v8a。准备 Flutter、Rust 的 `aarch64-linux-android` 目标和相应依赖。此轮使用 JDK 21。

本地构建资源未纳入 Git。需准备 `app/android/app/src/main/assets/rime/` 下的万象方案及词典，以及 `app/android/app/libs/sherpa-onnx-1.13.5-qnn.aar`。来源与许可见[第三方声明](THIRD_PARTY_NOTICES.md)。不要直接打包个人使用中的 Rime 目录。首次使用 Flutter 请先在 `app/` 执行 `flutter pub get`。

```bash
(cd rust && cargo fmt --all -- --check && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace)
cargo build --manifest-path rust/Cargo.toml --release -p boxime-ffi -p boxime-bench
bash scripts/build_android_rust.sh
(cd app && flutter analyze --no-pub && flutter test --no-pub)
(cd app/android && ./gradlew :app:testDebugUnitTest)
(cd app && flutter build apk --debug --no-pub --target-platform android-arm64)
(cd app && flutter build apk --release --no-pub --target-platform android-arm64)
```

设置 `BOXIME_SPEECH_ARCHIVE` 为官方语音归档绝对路径可运行大文件解包测试。未配置发布签名时 Gradle 会提示并回退到调试签名。开发测试包位于 `app/build/app/outputs/flutter-apk/`。用 `python3 bench/replay.py --full --apk "$BASE_APK"` 在 Linux 对照原版固定词库，成包校验参数见[基准](docs/BENCHMARKS.md)。设备采样见 [Android 性能工具](scripts/android_perf.md)。

## 许可

Boxime 原创代码采用 [Apache License 2.0](LICENSE)。内置万象拼音词库采用 CC BY 4.0，第三方署名、许可和修改说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 [licenses](licenses/)。两个独立训练子模块不随 APK 分发。
