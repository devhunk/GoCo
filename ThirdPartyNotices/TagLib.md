# taglib/taglib 与 nemtrif/utfcpp

## TagLib

- 仓库：<https://github.com/taglib/taglib>
- 固定提交：`a27dca557e85db1e23de33d2118cde87c8f32770`（TagLib 2.3.0）
- 许可证：LGPL-2.1 / MPL-1.1 双许可（上游 `COPYING.LGPL` 与 `COPYING.MPL`）
- 本仓库位置：`Sources/CTagLib/taglib/`、`Sources/CTagLib/config.h`、`Sources/CTagLib/taglib_config.h`
- 集成方式：以静态 C++17 目标（`TAGLIB_STATIC`、`HAVE_ZLIB=1`、`HAVE_GCC_BYTESWAP=1`）编入 SwiftPM 包，仅暴露给内部桥接层 `GoCoAudioTagC`（不进入 `GoCoMusicKit`）。已排除 `tests/`、`examples/`、`bindings/`、`doc/`。

## utfcpp (utf8cpp)

- 仓库：<https://github.com/nemtrif/utfcpp>
- 固定提交：`63d64de49fd6b829f7c8694df5ab2ee625cb7134`（作为 TagLib `3rdparty/utfcpp` 子模块引入）
- 许可证：BSL-1.0（Boost Software License 1.0）
- 本仓库位置：`Sources/CTagLib/utfcpp/`
