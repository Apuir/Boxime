# Boxime 架构设计说明书

## 1. 核心目标

- **Rust 多线程核心引擎**：将键盘布局几何、手势与气泡状态机、拼音/九键词格解码、多信号排序、个人动态语言模型、官方 `librime` 适配与 NPU 异步推理全部收拢到 `rust/crates/`，做到零平台耦合、可离线单测与毫秒级响应。
- **双轨零阻塞输入管线**：按键快路径（Frame 0）在 < 5 ms 内给出候选；端侧 NPU 推理线程（Frame 1）在 5–15 ms 内异步完成上下文精排与下一词联想，过期请求按 `generation_id` 立即丢弃。
- **前端性能门控**：先通过极简 Flutter-in-IMS + `dart:ffi` 原型实测真机热弹出、冷启动、内存与跟手度；达标则全量采用纯 Flutter 键盘面，否则切换为极薄原生 Canvas 渲染、Flutter 负责设置与扩展面板，Rust 核心零改动。

## 2. Crate 依赖拓扑

```
boxime-core
 ├── boxime-layout
 ├── boxime-lexicon
 │    └── boxime-decoder
 ├── boxime-ranker
 ├── boxime-rime
 ├── boxime-ai
 └── boxime-engine
      ├── boxime-ffi   (cdylib / staticlib，供 dart:ffi 与 JNI 调用)
      └── boxime-bench (词库编译、REPL 与离线评测 CLI)
```

## 3. 骁龙 Hexagon NPU（QNN HTP v81）接入契约

- 目标平台：高通骁龙 8 Elite Gen 5（SM8850 / Hexagon v81），同时向下兼容主流 arm64 设备。
- 运行时：`onnxruntime-android-qnn`（`libQnnHtpV81Stub.so` / `libQnnHtpV81Skel.so`）。
- AndroidManifest 必需声明：`<uses-native-library android:name="libcdsprpc.so" android:required="false" />`，确保 FastRPC 通道在 Android 链接器命名空间下可用。
- 模型契约：固定静态输入形状分桶（`S=1` 增量步、`S=32` 批预填，固定 `P_max=128` 带 mask 的 KV-cache），W8A16 / W8A8 QAT 量化并离线编译为 QNN `EPContext` 二进制，消除冷启动构图开销。
- 自动兜底：非高通平台、NPU 不可用或连续超时熔断时，自动回退到 XNNPACK INT8 CPU。

## 4. Flutter-in-IMS 真机性能门控

| 指标 | 门控上限 | 测量口径 |
|---|---|---|
| 热弹出首帧耗时 | < 25 ms | `onStartInputView` → 首帧渲染完成 |
| 冷启动耗时 | < 250 ms | 进程冷启到键盘可交互 |
| IME 常驻内存（PSS） | < 85 MB | `adb shell dumpsys meminfo com.boxime.ime` |
| 按键到候选刷新（Frame 0） | < 12 ms | `ACTION_DOWN` → Rust FFI → UI 刷新 |
| 弹出/切换闪烁 | 0 次黑/白屏 | `FlutterTextureView` + 透明背景 + 预热引擎 |
