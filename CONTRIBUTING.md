# 贡献指南

欢迎通过 Issue 和 Pull Request 参与项目。开发环境、目录结构、模块边界和数据库迁移规范见 [开发文档](docs/DEVELOPMENT.md)，功能与使用说明见 [README](README.md)。

## 提交前检查

从最新 `main` 切出分支，使用 Conventional Commits 写提交信息，并在本地依次运行：

```powershell
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test --concurrency=1
```

修改 Drift 表定义后，还需要运行 `dart run build_runner build` 并提交生成的 `lib/core/db/app_database.g.dart`。数据库 schema 必须递增版本号，并补充可重放的升级迁移和测试。

## Pull Request

PR 请说明改动动机、验证方式和兼容性影响。涉及以下内容时尤其要写清楚：Drift schema、数据库快照格式、JSON Schema、路由、Android 权限、签名或构建脚本。新增功能应附带测试；修复 bug 应包含能复现原问题的回归测试。

不要提交 API Key、用户数据、数据库快照、keystore、`android/key.properties` 或 `android/local.properties`。诊断输出、日志和导出文件必须继续保持脱敏。

## 安全与品牌

安全漏洞不要通过公开 Issue 披露，参见 [SECURITY.md](SECURITY.md)。品牌名称、Logo 和字标的使用规范见 [品牌规范](docs/branding/logo-concepts/final-kit/brand-guidelines.md)。
