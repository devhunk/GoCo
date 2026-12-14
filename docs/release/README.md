# GoCo 发布

在 [CHANGELOG.md](../../CHANGELOG.md) 写好对应版本的段落，标题格式为 `## <版本号> - <日期>`。

推送 `v*` 标签会打包并发布包含 Apple Watch 应用的未签名 IPA 及 AltStore 源。手动运行 GitHub Actions 时，可选择仅生成产物或发布 GitHub Release。本地打包使用 `make ipa`。

上传前检查安装包内的 iPhone 应用、Apple Watch 应用和两端扩展。签名设置见 [iOS 开发说明](../../ios/README.md)。
