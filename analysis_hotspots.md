# Flutter/Dart 性能静态审查证据

## 已执行检查

- `flutter analyze --no-fatal-infos`：通过，`No issues found!`。
- `flutter test test/library_pipeline_benchmark_test.dart test/json_document_io_benchmark_test.dart test/cover_decode_budget_benchmark_test.dart test/large_class_line_budget_test.dart --reporter expanded`：4 个测试通过。
- `cover_decode_budget` 结果：600px 的 100 张封面解码累计 108,000,000 bytes，保留缓存 51,840,000 bytes、48 项、首屏重载 10 次。256px 为 19,660,800 bytes、19,660,800 bytes、100 项、首屏重载 0 次。该结果说明 balanced 的 600px 默认值在密集卡片列表上有明显内存和淘汰压力。

## 高优先级审查点

1. `lib/features/work_collection/presentation/collection_page.dart:737` 的页面 `build` 直接 `ref.watch(collectionControllerProvider)`，因此 controller 的任意状态变化都会重建页面、头部和列表容器。建议拆分为 `select` 订阅和独立列表子树，先以 rebuild 计数器和 profile 验证。
2. `lib/features/work_collection/presentation/collection_search_page.dart:814,833` 在 `build` 中调用 `_prepareSearch`。搜索工作本身已异步并带取消 token，但 scope 变化会重新创建索引，`CollectionSearchIndex.search` 对每个 work 做线性扫描。`_matchesWork` 对本地 target 逐项调用 `resolvedPreparedWork`、`resolvedAudioDetail` 和 `trackByPath`。大集合搜索应通过 profile 量化，并考虑复用已准备的 metadata projection。
3. `lib/app/presentation/app_presentation_providers.dart:158-280` 的 `LibrarySortedSnapshotProvider` 依赖多个 revision 和设置 selector。它已经把排序提交安排到 `UiInteractionCoordinator`，但结构、详情和内容 revision 可能在一次扫描中连续变化，需用 revision 合并或提交队列计数验证是否产生重复排序。

## 同步 I/O 结论

扫描到的 `readAsBytesSync`、`readAsStringSync` 和 `deleteSync` 主要位于 `Isolate.run`/后台任务（例如 `AudioDetailCoverStore.buildDocumentFieldsSync`、`_decodeBackupArchive`），未发现可以直接判定为 UI isolate 热路径的同步大文件 I/O。不要仅凭静态命中改写这些路径。

## 低风险建议

- 卡片列表默认解析宽度应结合 viewport 和平台内存预算动态设置，至少为密集列表提供 300px/256px 档位。保留现有 `CoverImageResolution` 用户设置和 50MB retention budget，避免直接把所有场景改成 original。
- 在 `collection_page`、`collection_search_page` 和排序 provider 增加 debug-only `TimelineTask`/耗时计数，记录数据量、重建次数、排序耗时和搜索耗时，再决定是否进行大范围重构。
