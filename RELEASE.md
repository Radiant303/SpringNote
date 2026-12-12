# 一键发版

发布版本由 `spring_note/pubspec.yaml` 的 `version` 决定，发布标题和说明来自 `CHANGELOG.md` 中对应版本的章节。两者的版本号必须一致，标题格式为：

```markdown
## vX.Y.Z (YYYY-MM-DD)：发布标题
```

准备工作提交并推送到 `main` 后，只需执行：

```bash
python .github/scripts/publish_release.py
```

命令会自动：

1. 检查版本号、更新日志、干净工作区以及本地与远端 `main` 是否同步。
2. 确认版本高于已有标签，且目标标签不存在。
3. 运行发布脚本测试、Flutter 静态分析、Flutter 完整测试和 Rust 测试。
4. 创建并推送版本标签，触发 GitHub Actions。
5. 由 Actions 完成 Windows/macOS 构建、签名、GitHub Release、校验和及应用更新元数据发布。

预检失败或本地与远端不同步时不会创建标签。标签推送成功后，可在 [Release workflow](https://github.com/Radiant303/SpringNote/actions/workflows/release.yml) 查看进度。

只验证流程、不创建标签：

```bash
python .github/scripts/publish_release.py --dry-run
```
