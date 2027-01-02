# 第三方组件与许可声明

本文件适用于纸箱输入法（Boxime）v1.0.2 的 Android 安装包（`com.boxime.ime`）。Boxime 原创代码以 Apache License 2.0 授权（见根目录 `LICENSE`）。下列第三方组件与资源仍适用各自许可，不因随本应用分发而改变。

## 组件清单

| 组件 | 版本 / 来源 | 许可 | 是否随 APK 分发 |
|---|---|---|---|
| 万象拼音（rime-wanxiang） | v18.4.3，amzxyz | CC BY 4.0 | 是（`assets/rime/`） |
| OpenCC 及词典数据 | BYVoid/OpenCC | Apache-2.0 | 是（`assets/rime/opencc/`） |
| librime-lua 类型提示 | 2021，librime-lua Developers | BSD-3-Clause | 是（`lua/wanxiang/librime.lua`） |
| Material Icons 字体 | Google，经 Flutter 打包 | CC BY 4.0 | 是（`MaterialIcons-Regular.otf`） |
| Flutter / Dart / Flutter Engine | Flutter 3.47.6 | BSD-3-Clause | 是 |
| sherpa-onnx | 1.13.5，k2-fsa | Apache-2.0 | 是（`libsherpa-onnx-*.so`） |
| ONNX Runtime | 1.27.1，Microsoft | MIT | 是（`libonnxruntime.so`） |
| Qualcomm AI Engine Direct（QNN）运行时 | Qualcomm Technologies, Inc. | 专有（Qualcomm AI Stack License） | 是（`libQnn*.so`） |
| Google ML Kit Digital Ink Recognition | 19.0.0 | 专有（ML Kit Terms of Service） | 是（`libdigitalink.so`） |
| AndroidX / Kotlin / Firebase / OkHttp / Apache Commons 等 | 见构建依赖 | Apache-2.0（部分 Google 组件适用 Google API Terms） | 是 |
| Rust crates | 59 个直接或传递依赖 | MIT / Apache-2.0 / BSD-3-Clause / ISC / Zlib / Unicode-3.0 | 是（位于 `libboxime_ffi.so`） |
| librime | rime/librime | BSD-3-Clause | 否（运行期按需动态加载，不随 APK 分发） |
| 语音识别模型 | sherpa-onnx streaming zipformer bilingual zh-en | Apache-2.0 | 否（用户主动下载或本地导入，见下文） |

Rust 依赖的逐项版本、仓库地址与许可全文见 [`licenses/rust-dependencies.md`](licenses/rust-dependencies.md)。

## 署名与声明

### 万象拼音（CC BY 4.0）

- 名称：万象拼音（rime-wanxiang），版本 18.4.3
- 作者：amzxyz
- 来源：https://github.com/amzxyz/rime-wanxiang
- 许可：Creative Commons Attribution 4.0 International，全文见 [`licenses/CC-BY-4.0.txt`](licenses/CC-BY-4.0.txt)；许可链接：https://creativecommons.org/licenses/by/4.0/
- 修改说明：为适配 Boxime 内置的完整词库，对九键方案文件 `wanxiang_t9.schema.yaml`、`wanxiang_t9i.schema.yaml` 的挂载词库配置做了调整；随包方案与词库文件可能经裁剪或重排以适配移动端。修改后的文件同样按 CC BY 4.0 分发。
- 本应用对万象拼音的使用不代表原作者对 Boxime 的认可或背书。

万象拼音目录中包含的 `opencc/` 字典数据来自 OpenCC 项目（https://github.com/BYVoid/OpenCC ，Apache-2.0），以及 `lua/wanxiang/librime.lua`（Copyright (c) 2021, librime-lua Developers，BSD-3-Clause，来源 https://github.com/hchunhui/librime-lua ），分别适用其原始许可。

librime-lua 的 BSD-3-Clause 文本：

```text
Copyright (c) 2021, librime-lua Developers
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.
3. Neither the name of the copyright holder nor the names of its contributors
   may be used to endorse or promote products derived from this software
   without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### Material Icons（CC BY 4.0）

Material Icons 字体由 Google 提供，经 Flutter 打包，按 CC BY 4.0 授权（全文见 [`licenses/CC-BY-4.0.txt`](licenses/CC-BY-4.0.txt)）。应用打包时已按 Flutter 默认流程做图标裁剪。

### Flutter / Dart（BSD-3-Clause）

Flutter SDK、Dart SDK 及 Flutter Engine 使用 BSD-3-Clause 许可，全文见 [`licenses/Flutter-LICENSE.txt`](licenses/Flutter-LICENSE.txt)。APK 内 `assets/flutter_assets/NOTICES.Z` 为 Flutter 随包生成的开源许可清单，覆盖 Flutter Engine、Dart 及 `pubspec.lock` 中的 Dart 包（含 `ffi` 等）。

### sherpa-onnx（Apache-2.0）

Copyright (c) k2-fsa / sherpa-onnx contributors，来源 https://github.com/k2-fsa/sherpa-onnx 。许可全文见根目录 [`LICENSE`](LICENSE)（Apache License 2.0）。

### ONNX Runtime（MIT）

```text
MIT License

Copyright (c) Microsoft Corporation

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

ONNX Runtime 二进制内包含的第三方组件声明见 [`licenses/ONNX-Runtime-ThirdPartyNotices.txt`](licenses/ONNX-Runtime-ThirdPartyNotices.txt)。

### Qualcomm AI Engine Direct（QNN）运行时

APK 中的 `libQnnHtp.so`、`libQnnHtpV81Stub.so`、`libQnnSystem.so` 为 Qualcomm Technologies, Inc. 的专有软件，版权与专有声明归 Qualcomm 所有，不属于 Boxime 的开源许可范围。

这些文件依据 Qualcomm AI Stack License 仅以目标码形式、作为本应用组成部分随 APK 分发。不得将其从本应用中提取、单独再分发或作为独立 SDK / 运行时发布；重新分发时须保留 Qualcomm 原有版权、专有信息与权利声明。许可条款以 Qualcomm AI Engine Direct SDK 随附协议为准：https://www.qualcomm.com/developer/software/qualcomm-ai-engine-direct-sdk

### Google ML Kit Digital Ink Recognition

`com.google.mlkit:digital-ink-recognition:19.0.0` 及其随附的 `libdigitalink.so` 为 Google 的专有组件，非开源软件，适用 Google ML Kit Terms of Service（https://developers.google.com/ml-kit/terms ）及 Google APIs Terms of Service（https://developers.google.com/terms ），不适用 Boxime 的 Apache-2.0 许可。

依据 ML Kit 条款：手写识别在设备端完成，ML Kit 不会将输入数据及识别结果发送至 Google 服务器；但 ML Kit 可能不时联系 Google 服务器获取缺陷修复、更新模型与硬件加速兼容信息，并发送 API 性能与使用情况的指标数据。相关说明已写入 [`PRIVACY.md`](PRIVACY.md) 及应用内“隐私与许可说明”页面。

### Android 生态组件（Apache-2.0 等）

APK 通过 Gradle 依赖打包了 AndroidX（含 DocumentFile、Core、Lifecycle、Room、WorkManager 等）、Kotlin 标准库与协程、OkHttp/Okio、Firebase/Google DataTransport、Google Guava、Apache Commons Compress/Codec/IO/Lang、Relinker、JSpecify、javax.inject 等组件。上述绝大多数组件使用 Apache License 2.0，全文见根目录 [`LICENSE`](LICENSE)；Google Play Services 相关组件适用 Google APIs Terms of Service。各 AAR 内附带的许可与 NOTICE 文件（如存在）随打包保留。

### Rust 依赖

链接进 `libboxime_ffi.so` 的第三方 Rust crate 均使用 MIT、Apache-2.0、BSD-3-Clause、ISC、Zlib 或 Unicode-3.0 等宽松许可，无 GPL/AGPL/LGPL 强制条款。`rusqlite` / `libsqlite3-sys` 内嵌的 SQLite 源码属于公有领域。逐项许可与全文见 [`licenses/rust-dependencies.md`](licenses/rust-dependencies.md)。

## 不随 APK 分发的组件

- **librime（BSD-3-Clause）**：仅作为可选运行期适配目标动态加载，应用不内置 librime 二进制。
- **语音识别模型**：用户主动触发后从 https://github.com/k2fsa/sherpa-onnx/releases 下载 `sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20`（Apache-2.0，模型卡见 https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20 ）。也可通过系统文件选择器导入同一官方归档。模型文件不随 APK 分发，下载与使用受其原始许可约束。
- **手写识别模型**：由 Google ML Kit / Google Play 服务按需下载和管理，适用前述 ML Kit 条款。

## 获取完整许可文本

- Boxime 代码：根目录 [`LICENSE`](LICENSE)（Apache-2.0）
- 万象拼音 / Material Icons：`licenses/CC-BY-4.0.txt`
- Flutter：`licenses/Flutter-LICENSE.txt`
- ONNX Runtime 第三方声明：`licenses/ONNX-Runtime-ThirdPartyNotices.txt`
- Rust 依赖：`licenses/rust-dependencies.md`
- 应用内：设置 → 备份分享、日志与关于 → 隐私与许可说明
