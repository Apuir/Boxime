# 可选专业词包

四个词包共 206 个条目，按领域手工整理，随本仓库采用 Apache-2.0。品牌与产品名仅用于输入提示。词包不随 APK 默认启用。

| 文件 | 内容 |
| --- | --- |
| [software.boxime.tsv](software.boxime.tsv) | 软件开发、Android、Rust、Python |
| [electronics.boxime.tsv](electronics.boxime.tsv) | 电子设计、PCB、单片机、电力电子 |
| [research.boxime.tsv](research.boxime.tsv) | 科研、机械、仿真与机器学习 |
| [office.boxime.tsv](office.boxime.tsv) | 协作、办公与网络用语 |

## 在手机上使用

1. 将需要的文件保存到手机。在「Rime 方案管理」选择「导入文件 / 压缩包」，用系统文件选择器打开单个 `.boxime.tsv` 文件，或把多个文件直接放在 ZIP 的根目录。
2. 选择需要的拼音方案并部署。编译器读取方案根目录的所有词包，沿用现有词库格式。预编译的 `.bxlex` 不会被导入操作直接改写。
3. 输入 `stm32`、`altiumdesigner`、`yongrustxie` 等。中文词条支持全拼与九键。英语、型号及中英混合编码使用中文全键，显式大写优先按原样保留。
4. 卸载时从方案根目录删除对应文件，重新部署需要更新的方案。主词典和其他词包可能含有同名词。删除词包不会清理个人词频。

## 自定义

UTF-8，每行以制表符分隔词条、编码和可选整数权重（1 至 10000000，默认 1000）。以 `#` 开头的行按注释处理。单个文件上限 8 MiB，格式错误会中止本次编译并报告行号。

```text
边界条件	bian jie tiao jian	8000
MyTool	mytool	1200
MyTool插件	mytool cha jian	1200
```

纯中文词条使用空格或单引号分隔的 1 至 8 个拼音音节。含 ASCII 字母或数字的词条使用 2 至 48 字节的连续编码，允许空格或单引号分隔，支持字母、数字及 `-+._#`。纯英文的编码应与原词去掉空格后的拼写一致，忽略大小写。双字母使用大写缩写，避免挤掉中文简拼。权重参与排序，实际位置还受音节歧义与个人偏好影响。

桌面验证可运行 `cargo test --manifest-path rust/Cargo.toml -p boxime-lexicon --test packs` 和 `cargo test --manifest-path rust/Cargo.toml -p boxime-decoder --test mixed`。
