# 开发记录

起点为 v1.0.1 对应的 2d32775，分支 feat/boxime-next-generation。ml 与 ml-ctx 起始指针分别为 0c6a8df 和 c62ad59。保留原有设置和词库，开发测试使用独立临时库。未通过真机验收前保留开发分支。

- 基线已验证。Rust 101 项、Flutter 43 项通过，Flutter analyze 无问题。复现发布包词典评测，结果见 BENCHMARKS.md。
- 已确认密码仅在宿主阻断前文，Rust 英文确认仍可写入个人库。设置默认预览桥接不能操作 IME 数据。先修复两条调用链，再验收其他功能。
- Rust 已实现 normal / private / password 三态输入会话，模式切换与配置更新不能解除限制。引擎和 FFI 测试通过，覆盖密码直出、普通学习阳性对照、隐私读写隔离、连续 100 次异步写入后清库及重开。
