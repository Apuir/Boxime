# Boxime Android 性能采样

在项目根目录运行。自检只需 Python 3 标准库。它用合成日志和模拟子进程验证分位数、冷启动分类、进程重建、无样本处理、进程身份校验及断连行为，不调用 ADB。

```bash
python3 -B scripts/android_perf.py --self-test
```

## 已授权的测试设备

仅在准备好的测试设备上操作。使用安装了 Boxime 的当前 Android 用户，先选定测试版输入法。在单独测试笔记里记下构建类型、设备型号、Android 版本、模型状态、键盘布局、是否开启无痕。每次仅改变一个条件。

```bash
python3 -B scripts/android_perf.py --serial "$ANDROID_SERIAL" --seconds 60
```

1. 将 `ANDROID_SERIAL` 设为已授权测试机的序列号。时长可设为 1 至 300 秒，默认 45 秒。
2. 看到开始提示后，在离线空白测试编辑器内手动弹出键盘，输入虚构的音节和数字。反复收起、弹出并连续退格。要测冷启动，需等进程自然退出后另开一轮，采样期间不要打开 Boxime 设置应用。脚本不强停进程。
3. 测量结束后保持键盘可见且静止，等待常驻 PSS 读数。观察横竖屏切换、再次弹出是否有黑屏或白屏，外观问题需另记。
4. 标准输出是 JSON，提示和错误写入标准错误。脚本不会安装应用、改设置、注入按键、截屏、清日志或读取输入框。手动输入仍遵循测试设备的学习设置。勿使用真实联系人、密码或聊天内容。

脚本查询当前用户的 Boxime UID，再限定 [logcat](https://developer.android.com/tools/logcat) 的主缓冲、[UID 过滤](https://android.googlesource.com/platform/system/logging/+/refs/heads/main/logcat/logcat.cpp) 和 `BoximePerf` 标签。只接受与现有数字埋点完整匹配的记录，序列号、PID、UID、时间戳及日志原文不进入报告。无 UID 过滤支持时停止，禁止改为读取全量日志。设备时钟在采样过程中应保持稳定。

## 指标和判读

| 指标 | 样本口径 | 目标 |
| --- | --- | --- |
| `cold_start_ms` | 新进程的启动时间到输入法首次纹理更新。只计同进程中紧接首次弹出记录的进程年龄，且进程须在本次采样窗口启动 | < 250 ms |
| `first_service_popup_ms` | 每个输入法服务实例从首次 onStartInputView 到首次纹理更新，含进程已预热、服务重建 | 单独观察 |
| `warm_popup_ms` | 已知进程后续从 onStartInputView 到纹理更新，排除上行样本 | < 25 ms |
| `key_to_frame_ms` | 触摸 ACTION_DOWN 到 Flutter 帧后回调传回宿主，包含手指停留、通道与调度耗时 | < 12 ms |
| `release_to_frame_ms` | 同一触摸的 ACTION_UP 到上述回调。旧版日志或松手前已回调时缺失，取消的触摸不计 | 单独观察 |
| `frame0_us` | 同一回调携带的引擎快路径耗时 | < 5000 µs |
| `popup_pss_mib` | 弹出后后台线程读取的进程 PSS | 单独观察 |
| `resident_pss_mib` | 采样窗口结束后每隔一秒读取一次最后活动的 Boxime 进程，最多三次，按 1024 KiB 换算为 1 MiB | < 85 MiB |

常驻内存使用 [dumpsys meminfo](https://developer.android.com/tools/dumpsys) 的 PSS，包含同进程的设置和输入法资源。进程退出、包名不符或格式无法识别时缺失的值不按零处理。弹出首帧是纹理可见性的代理指标，不能证明键盘已可交互。触摸埋点使用最近一次按下时间，长按和多指可能影响归因，无法测量面板实际显示时间或 Frame 1 精排时延。应分别跑单指和压力测试。

各指标给出样本数 `n`、按最近秩计算的 P50、P90、P95、P99 和最大值。存在目标时，`at_or_above_target` 统计达到或超过上限的样本。`n=0` 表示没有有效样本，少量样本的 P99 也可能等于最大值。进程启动时机不确定时可查看 `ignored_process_age_samples`，弹出记录缺失或截断可查看 `unclassified_popups` 和 `incomplete_popups`。

退出码 0 仅表示取得性能记录或自检成功。没有有效埋点或自检失败返回 1，参数错误、连接中断或不支持所需查询返回 2。验收前逐项核对覆盖率和超限数。
