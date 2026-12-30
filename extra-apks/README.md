# 增量 APK 叠加目录

将需要追加到底座的 `*.apk` 文件放在本目录（仅 `.apk` 会被处理），然后在 Actions 选择
`3. Add APK packages to base`，`apk_source=repo_dir` 运行。

- 基础底座默认取同仓最新 `base-*` Release，可用 `from_tag` 指定。
- 也可以把 `.apk` 作为某个 Release 的 assets 上传，运行时选 `apk_source=release` 并填 `apk_release_tag`，避免大二进制进 git。
- 新底座版本号通过 `base_version` 指定，或先递增 `upstream.lock` 的 `BASE_VERSION`；已存在的 Release tag 会被拒绝覆盖。
