# Dart 库工作区规范

本仓库是使用 Dart Pub Workspace 管理的多包 monorepo，使用 Melos 8 编排任务。当前包含纯 Dart 包，均计划发布到 pub.dev。除全局规范外，遵循以下约定。

## 目录结构

- `pubspec.yaml`：工作区根（`workspace: [packages/*]`），同时承载 Melos 配置（`melos:` 段）；**不要**创建 `melos.yaml`
- `analysis_options.yaml`：全仓共享 lint 基线
- `packages/<name>/`：各 Dart 库
- 根 `pubspec.lock` 必须提交；成员包不单独提交 `pubspec.lock` / `.dart_tool`

## 常用命令（在仓库根目录执行）

- 安装依赖：`dart pub get`
- 引导/同步工作区：`dart run melos bootstrap`（修改 workspace 成员后执行）
- 列出成员：`dart pub workspace list` 或 `dart run melos list`
- 格式化：`dart run melos format --output none --set-exit-if-changed`（修复用 `dart format .`）
- 静态分析：`dart run melos analyze --fatal-infos --fatal-warnings`
- 测试：`dart run melos test`
- 单包分析/测试：`dart analyze packages/<name>`、`dart test packages/<name>`（或进入包目录执行）
- 发布前检查：`dart pub -C packages/<name> publish --dry-run`
- 生成 API 文档：在包目录执行 `dart doc`

## 新增包

1. 在 `packages/<name>/` 下创建包（自动被 `packages/*` 纳入）
2. `pubspec.yaml` 必须包含 `resolution: workspace`
3. `environment.sdk` 至少 `^3.6.0`，按实际用到的语言特性尽量放宽
4. `dev_dependencies` 包含 `lints` 与 `test`
5. 不创建包级 `analysis_options.yaml`，继承根配置
6. 发布到 pub.dev 的包补齐 `description`、`version`、`homepage` / `repository`、`README.md`、`CHANGELOG.md`、`LICENSE`
7. 包间依赖写版本约束（如 `anio_core: ^0.1.0`），不要写 path 依赖；workspace 内自动解析到本地包，约束必须匹配本地版本

## 库设计约束

- 保持最小依赖，新增依赖需说明理由。
- 公共 API 保持稳定；破坏性变更需升级主版本并写入 `CHANGELOG.md`。
- 所有公开声明提供 `///` 文档注释（`public_member_api_docs` 已启用）；复杂用法在 `example/` 提供可运行示例。
- 遵循语义化版本；每次变更记录到包内 `CHANGELOG.md`。
- 不提交生成产物（`build/`、`.dart_tool/`、`coverage/`、`doc/api/`）；生成文件（build_runner / ffigen）不手改。
- 库代码避免依赖全局状态；不要直接 `print`，使用 `dart:developer` 或可注入的 logger。
- 异步代码正确处理取消、超时与错误传播。

## 目录约定（包内）

- `lib/`：库源码；`lib/src/`：内部实现（不对外导出）
- `test/`：单元测试
- `example/`：示例（独立于 workspace 的示例可用 `path: ../` 依赖父包）
- 仅通过 `lib/<package>.dart` 导出稳定公共 API

## 验证与发布

- 修改后至少运行：`dart format .`、`dart run melos analyze --fatal-infos --fatal-warnings`、`dart run melos test`
- 未经用户批准不执行 `dart pub publish`、`melos publish`、`melos version`、`git push` 等操作。
- 发布前确认 `dart pub -C packages/<name> publish --dry-run` 无错误且 `CHANGELOG.md` 已更新。
