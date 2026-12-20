# Replica0110/Lyrico

- 仓库：<https://github.com/Replica0110/Lyrico>
- 许可证：Apache-2.0（`SPDX-License-Identifier: Apache-2.0`）
- 本仓库改编位置：
  - `Sources/GoCoAudioTagC/audio_file.h`、`Sources/GoCoAudioTagC/audio_file.cpp`（改编自 `lyrico-audiotag/src/main/cpp/audio_file.{h,cpp}`：容器魔数探测、截断 WAV/ASF 防护、多 ID3v2 保护）
  - `Sources/GoCoAudioTagC/tag_writer.h`、`Sources/GoCoAudioTagC/tag_writer.cpp`（改编自 `lyrico-audiotag/src/main/cpp/tag_writer.{h,cpp}`：帧级局部修补、别名清理、MP4/ASF/APE/FLAC 图片与评分规则）
  - `Sources/GoCoAudioTagC/goco_audiotag_bridge.cpp`、`Sources/GoCoAudioTagC/include/goco_audiotag.h`（参考 `taglib.cpp` 与 `jni_metadata.cpp`，将 JNI 替换为纯 C ABI）
  - `Sources/GoCoAudioTag/AudioTagKeys.swift`（改编自 `AudioTagKeys.kt`）
  - `Sources/GoCoAudioTag/AudioTagModels.swift`（改编自 `AudioTagData.kt`、`NativeMetadata.kt`）
  - `Sources/GoCoAudioTag/AudioTagIO.swift`（Swift 原子写与文件描述符桥接封装）
- 主要改动：
  - 移除 `<android/log.h>` 与 JNI 依赖，改用纯 C ABI 并以 `try/catch (...)` 隔离 C++ 异常。
  - 保留 Apache-2.0 SPDX 文件头。
  - 写入路径采用同目录 `.tagtmp-<UUID>` 临时文件、写后回读校验与 `replaceItemAt` 原子替换。
