# Persistence / library / media 性能审查

## 实测基线
执行 `flutter test test/library_pipeline_benchmark_test.dart --dart-define=LIBRARY_OFFLINE_BENCHMARK=true --reporter expanded`，Windows host，测试全部通过。

| 操作 | 10k | 50k |
|---|---:|---:|
| persisted_library_ready 中位数 | 499 ms | 2.44 s |
| derived_snapshot_worker 中位数 | 153 ms | 836 ms |
| first_search 中位数 | 25.9 ms | 142 ms |
| four_new_searches 中位数 | 28.5 ms | 231 ms |
| prepared_index_write | 238 ms | 1.26 s |
| prepared_startup_headers | 23.8 ms | 149 ms |
| prepared_search_cold | 103 ms | 543 ms |
| scan compute per chunk | 29 ms | 153 ms |
| reused merge worker | 23 ms | 110 ms |

结论：当前 50k 规模冷启动主要瓶颈是 `persisted_library_ready` 和 prepared search cold，均随规模近似线性。扫描 isolate 已有复用，重用比重复 spawn 快约 20%–30%。分页与单目录读取均为 1–7 ms，不是热点。

## 已确认的架构优点
- `AppDatabase._open` 使用 Windows 3 / Android 2 个 WAL read workers，见 `lib/core/persistence/app_database.dart:110-116`。
- 读取通过 `runReadSync` 在 worker isolate 中完成，避免把原始 SQLite rows 跨 isolate 复制。
- `loadStartupTracks` 仅查询非 deferred 字段，见 `lib/core/persistence/app_database_tracks.dart:60-64`。
- `loadLibraryWorkCards` / `loadLibraryWorkIndexes(forSearch: true)` 使用批量查询并统一 hydrate，见 `lib/core/persistence/app_database_work_index.dart:147-285`。
- `_loadAudioDetailRecords` 按 target type 分组并批量查询，见 `lib/core/persistence/app_database_audio_details.dart:592-618`。
- `LibraryFacade._loadPersistedState` 已并行加载 catalog 与 prepared work restore，且初始 UI 先展示 shallow cards，再异步 `scheduleInitial`，见 `lib/features/library/application/library_facade.dart:298-310`。

## 优先级建议
1. **P0，prepared search cold 需要剖析/优化**。50k 为 543 ms，明显高于热分页。`loadLibraryWorkIndexes(forSearch: true)` 在 `app_database_work_index.dart:249-285` 一次加载全部 work rows 与 entries，再 `_groupWorkEntryRows` 和 `_workIndexFromRow` 全量构造对象，随后 `prepareIndexedLibraryTree` 再构建搜索树。建议给搜索路径增加专用轻量 projection，只传 target/title/entry name 等搜索字段，避免构造完整 `LibraryWorkRecord`、detail、cover、duration 等字段。保持现有 FTS 查询作为候选集，只有命中后再 hydrate 详情。
2. **P0，startup 2.44 s 需要 trace 拆分**。`persisted_library_ready` 同时包含 `LibraryFacade.loadPersistedState` 的 persistence load 与 prepared restore，无法从单一 benchmark 判断哪段占比。建议在 `LibraryPersistenceCoordinator.load`、`_preparedWorks.restore`、`_catalogWrites.applyDerivedSnapshot` 加 Stopwatch/trace event，并以 10k/50k 对比。不要直接改 read pool 或 SQLite PRAGMA，当前分页/目录已经很快，且 read pool 配置合理。
3. **P1，prepared index write 1.26 s**。`replaceWorkIndex` 已批量写入，但 50k 仍线性。应确认 entries/index/FTS 的 batch chunk 和索引命中。使用 `EXPLAIN QUERY PLAN` 检查 `library_work_entries` 的 target_type/target_match_key 查询和 FTS rebuild。若写入只发生在后台准备阶段，优先降低首次可交互前阻塞，不要以牺牲事务一致性换速度。
4. **P1，derived snapshot 836 ms**。该路径已 worker 化。应查 `buildDerivedSnapshot` 是否每次遍历所有 tracks 并重复构建 map/tree。优先复用持久化的 prepared index 或按 structureRevision 增量失效，避免每次 catalog change 全量重建。
5. **P2，search repeated 231 ms**。`LibrarySearchIndex.resolve` 目前重复查询 4 个新词，50k 线性增长。若用户搜索输入是逐字变化，加入 query-prefix incremental filtering 或词法 token cache，且以 structureRevision 作为 cache key。不要引入无界缓存。

## 未发现的高风险问题
- 未发现 UI 线程同步文件读取出现在 library/playback 主链路。cover store 的同步读取只在 isolate/预处理路径。
- 未发现 N+1 的 work card hydrate。详情、entry、track first-path 均按批次读取，fallback query 按 type/chunk 执行。
- 未修改生产代码。
