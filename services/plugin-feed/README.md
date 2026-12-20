# GoCo 插件源 Worker

`/index.json` 自动读取上游 `coda-plugins-bot.2849846457.workers.dev/index.json`，保留插件的 `id`、版本、作者、下载地址和 `sha256`，只把源名称改成 `GoCo插件源`。

`/custom/index.json` 是独立的自有源，后续把自己发布的 `.codaplugin` 条目加入 `PERSONAL_INDEX.plugins` 后重新部署即可。

插件包仍指向原作者提供的 HTTPS 地址，避免在没有明确授权时重新分发第三方包。

已部署地址

- 自动同步并改名的源：`https://plugins.iodevo.com/index.json`
- 同一份镜像的兼容路径：`https://plugins.iodevo.com/mirror/index.json`
- 独立维护的自有源：`https://plugins.iodevo.com/custom/index.json`
