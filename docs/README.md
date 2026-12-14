# 第一句项目文档

这里是仓库文档的统一入口。使用说明优先从根目录 [README](../README.md) 开始，开发与维护规则见 [开发文档](DEVELOPMENT.md)。

## 用户与产品

- [README：功能、使用、隐私与打包](../README.md)
- [应用内“功能说明”源码](../lib/features/home/presentation/feature_guide_screen.dart)
- [贡献指南](../CONTRIBUTING.md)
- [安全策略](../SECURITY.md)

## 开发与维护

- [开发文档](DEVELOPMENT.md)
- [Pull Request 模板](../.github/PULL_REQUEST_TEMPLATE.md)
- [CI 工作流](../.github/workflows/ci.yml)

## AI 学习资料生成

- [调用链与提示词全集](ai-learning-material-prompts.md)
- [后续待办与回归基线](learning-generation-followups.md)

## Local AI 对话

- [上下文压缩设计](local-ai-context-compression-design.md)

## 数据格式

- [学习资料 JSON Schema](schemas/learning-content.schema.json)
- [学习备份 JSON Schema](schemas/learning-backup.schema.json)

## 文档同步约定

- 用户可见流程、默认行为和限制以根目录 README 与应用内“功能说明”为准；实现细节、兼容性和维护方式以开发文档为准。
- 修改用户可见流程、默认行为、数据库 schema、备份格式、验证命令或安全边界时，在同一 PR 中更新受影响的文档。
- `ai-learning-material-prompts.md` 是生成文档；修改提示词源码后运行生成器，不要手工编辑展开正文。
- 移动文档时同步更新本导航、README、开发文档和其他入站链接。
