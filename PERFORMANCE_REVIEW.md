# 双端性能审查与验证记录

基于 `5bcde427` 工作区。按 Git 跟踪的生产源文件筛查了 536 个 Dart、89 个 Kotlin 和 18 个 Windows C++ 源文件及头文件。检索覆盖同步文件操作、排序、周期任务、模糊绘制和状态分发，再沿具体调用链检查线程、数据量、缓存失效和重复工作。文件计数表示静态筛查范围，运行时覆盖见下文。

## 第二轮重构与实测

首次审查发现连续搜索结果波动。第二轮把数据库读取、完整目录树构建、同步搜索、后台搜索拆开计时。下面是 5 万曲目每组 5 次的中位数，单位为毫秒。两组改后内存测试分别对应重构完成后的第一轮和最终复核。文件库只记录改后绝对值。

| 操作 | 改前内存库 | 改后内存库 | 内存库复核 | 改后文件 WAL |
|---|---:|---:|---:|---:|
| 读取启动曲目 | 667.2 | 517.9 | 548.2 | 785.4 |
| 读取并转换目录条目 | 619.3 | 501.5 | 617.6 | 707.1 |
| 恢复媒体库 | 2053.3 | 2069.8 | 2029.8 | 2348.1 |
| 完整目录树构建 | 628.3 | 498.4 | 539.3 | 602.8 |
| 全树首次同步检索 | 159.5 | 93.1 | 102.0 | 96.6 |
| 全树连续四次同步检索 | 234.2 | 127.3 | 164.5 | 173.3 |
| 后台首次检索 | 416.4 | 298.1 | 383.2 | 420.3 |
| 后台连续四次检索 | 252.7 | 152.8 | 170.8 | 182.6 |
| 完整作品索引冷搜索 | 485.7 | 383.4 | 514.3 | 455.4 |

两轮改后复测中，连续四次后台检索耗时下降 32%–40%，同步检索下降 30%–46%。两轮恢复时间均在基线的 ±2% 内。完整作品索引冷搜索一次下降 21%，另一次上升 6%，没有稳定改善。样本量不足以证明所有数据分布都获得同等收益。

完整树构建基线在加入专门计时后、修改目录复用前采集。其余基线均在第二轮重构前使用扩展后的基准采集。文件模式使用临时目录，通过项目的 AppDatabase 打开逻辑建库，并断言 WAL 读池已启用。读取测试在同一进程内进行，文件系统缓存可能已预热。启动使用并行读取，不能将独立计时直接相加。

后台测试新建搜索 isolate，复用同一份目录树，使用空分类快照，依次提交 5 个关键词。首个查询单独计时，随后 4 个不同查询合计计时，每次断言命中 5,000 首。这里测的是树搜索，不包含实际输入、网络和界面绘制。完整索引冷搜索还包含读取作品、构树和同步首查，不等于 FTS 预筛查询。

- `lib/features/library/presentation/library_view_models.dart:643` 在读取匹配分支时同时生成树和显示行。父目录先占位，子项完成后写回过滤后的父节点。保留原始曲目对象、行深度、不可变结果和后台取消检查。字幕过滤直接保留已选行，避免重复展开整棵树。
- `lib/core/media/search_query_utils.dart:111` 对普通单空格文本跳过正则替换，保留 Unicode 空白合并和字段边界。相邻曲目只有在作品根和实际目录均一致时才复用父节点，见 `library_organizer.dart:473`。
- `lib/core/persistence/app_database_row_codecs.dart:60` 直接使用 sqlite3 结果集的列索引，去掉逐行构造独立 Map 的步骤。`app_database_tracks.dart:79,100` 逐批解码，不再保留所有批次的原始行和标签。测试跨过 900 个路径的分批边界，验证启动延迟加载和完整详情标签。

## 第一轮测量

Windows 主机，Ryzen 7 7840H，Flutter test，内存 SQLite，每个作品 10 首曲目。计时包含对应操作的对象构建与线程传输。启动测量从调用 `LibraryFacade.loadPersistedState` 到完成，不含引擎启动和首帧。快照是独立构建测量，和启动有重叠，不能相加。每项取 5 次中位数，单位为毫秒。初始写入只有一次，未纳入对比。

| 操作 | 1 万曲目改前 | 改后 | 5 万曲目改前 | 改后 |
|---|---:|---:|---:|---:|
| 已有索引整批重写 | 532.7 | 290.5 | 8263.8 | 1524.1 |
| 恢复媒体库 | 607.9 | 421.8 | 2945.8 | 2343.3 |
| 构建派生快照 | 237.9 | 166.8 | 1145.5 | 722.7 |
| 全树首次文本检索 | 29.8 | 30.8 | 167.6 | 166.6 |
| 全树连续四个新查询 | 34.2 | 38.0 | 197.7 | 229.4 |
| 读取完整作品索引、构树及首次检索 | 124.5 | 121.3 | 627.4 | 527.5 |

重写测试是在启动和读取优化之后、FTS 写入优化之前新增并采集基线，其余基线在本轮代码修改前采集。每次重写都以已有完整索引为起点。5 万曲目重写的 5 次范围为 8105–8516 ms 和 1479–1555 ms。首次空表填充不会复现同样的开销。线上小批次增量更新不应套用整批重写的收益。

## 代码与因果关系

1. **已有作品更新**。`lib/core/persistence/app_database_schema.dart:407` 将 FTS 的目标类型和匹配键声明为 UNINDEXED。旧写入流程对每个作品按这两列删除，又在刷新时批量删除。5,000 个同类型作品在每批 900 个键时由 5,006 次删除降到 6 次。`lib/core/persistence/app_database_work_index.dart:97` 在原事务内按最终受影响键刷新，删除、覆盖、重复键和只删除不新增共用同一路径。保留分批写入、取消及回滚。
2. **启动与目录组织**。`lib/features/library/application/library_organizer.dart:223` 仅在本次遍历中复用相邻曲目的分组匹配和作品根目录，文件自身仍单独匹配，避免跨嵌套媒体库误归组。第 391 行在统计曲目与日期之后跳过同目录的重复分段。`lib/core/media/path_matcher.dart:674` 对空排除集合直接返回，避免无意义的路径规范化和祖先遍历。
3. **读库与搜索**。`lib/core/persistence/app_database_library_entries.dart:9` 和 `app_database_work_index.dart:208` 将行映射放进现有 SQLite 读取回调，启用文件 WAL 池时在读取线程完成。内存测试不具备真实 WAL 线程传输成本，另用文件库验证功能。`lib/features/library/application/library_facade_work_index.dart:272` 只查命中作品音视频条目的实时标签。候选很少时无需遍历整库，命中面很广时仍会有逐条路径查询成本。
4. **合集**。`lib/features/work_collection/application/collection_search_index.dart:86` 在纯文本重复搜索时先用已有规范化文本，时长筛选才按需查单曲。索引生命周期仍受分组、隐藏项、媒体库和详情版本控制。`lib/features/work_collection/presentation/collection_page.dart:745` 只在不可变分组列表替换时重建分组 ID 集合，撤销和隐藏继续由原监听器处理。

## 第一轮 Windows Profile 和图片预算

用 10,000 个合成条目、已准备索引、列表布局和拖动输入运行 `library-large`。显示器报告 185 Hz，每帧预算 5.406 ms。下表为完整动作窗口，三轮完整动作和可见动画窗口均满足仓库的 P95 与超预算比例检查。

| 轮次 | 帧数 | UI P95 (ms) | Raster P95 (ms) | 超预算帧 | Raster 峰值 (ms) |
|---|---:|---:|---:|---:|---:|
| 1 | 412 | 1.387 | 3.191 | 3 | 28.707 |
| 2 | 131 | 1.498 | 4.163 | 1 | 5.773 |
| 3 | 129 | 1.589 | 3.862 | 0 | 4.659 |

正式版运行中，Profile 默认与它共享单实例锁。采样时临时隔离测试进程的锁，使用内存测试库，结束后恢复 `windows/runner/main.cpp`。驱动输出了 integration_test 插件未检测到的警告，但成功连接 VM，记录了三轮 UI_PERFORMANCE 数据并执行帧预算断言。没有改前的同场景帧样本，不能从这组结果推出帧率提升。

这组滚动没有封面。独立的 `cover_decode_budget_benchmark_test.dart` 使用 100 张文件图片，600 px 累计解码 108 MB，回到首屏重载 10 张，256 px 累计解码 19.66 MB，重载 0 张。累计解码字节数不等于内存峰值。需要结合真实图片宽高比、DPI 和显示尺寸判断画质，单靠该实验无法确定统一的解码宽度。

## 保留的实现和剩余风险

- **搜索与恢复**。第一轮连续查询末次样本比初始基线慢约 16%，第二轮重构后重新测量，见文首。短词回退仍需完整目录树，宽泛条件仍需处理大量匹配结果。单项读库节省的时间没有全部转化为启动收益。分阶段测量不能替代真实设备冷启动、峰值内存与真实用户词库测试。
- **播放与原生**。`NativePlaybackProgressHeartbeatCoordinator.kt:155,191` 按屏幕和订阅状态调度，`windows_playback_bridge.dart:1381` 已区分跳转和常规进度，`windows/runner/desktop/subtitle_window.cpp:272` 对不变样式提前返回。保留现有频率，避免扩大字幕和拖动定位延迟。未测 Android 真机功耗。
- **图片、下载和备份**。`lib/core/widgets/async_cover_image.dart:308` 已按像素密度分档，`asmr_tab_cover.dart:98` 已调用该策略。未统一降低详情大图分辨率。`asmr_download_task_store.dart:11,510` 已对进度限频并按变化项更新。`data_backup_service.dart:339,747`、`app_cache_service.dart:185` 和 `app_update_service.dart:591` 已将归档、目录统计和更新校验移出主线程。未改动原生播放器、下载协议、持久化格式或媒体授权。

## 复现

第二轮执行 `flutter analyze --no-pub` 无问题，32 个定向测试文件合计 621 项通过。搜索列表最后一次调整后又单独分析该文件并复跑 51 项，不重复累计。验证覆盖文件 WAL 读取与目标顺序、仅删除时的全文索引、事务回滚、嵌套根目录交替、重命名后的实时标签、合集交互、播放进度隔离和字幕重建范围。Android 未连接设备。没有执行发布流水线、真实网络下载或双端长时间播放。Windows 滚动帧数来自第一轮，不作为第二轮前后对比。

独立 JSON 基准在含 1,000 个其他文件的目录中读取大小写不同的文件名，预热后 3 组中位数为每 100 次读取 250 ms，每 20 次读取并按版本替换 408 ms。这是 Windows 本地文件结果，不代表 Android SAF。`lib/core/persistence/json_document_store.dart:619` 已并发探测事务文件，大小写敏感文件系统才按条件枚举父目录。保留版本校验、备份和原子替换。

```powershell
flutter analyze --no-pub
flutter test --no-pub test/library_organizer_test.dart test/library_prepared_import_test.dart test/library_work_index_store_test.dart test/sqlite_database_test.dart test/app_database_test.dart test/work_collection_test.dart
flutter test --no-pub test/cover_decode_budget_benchmark_test.dart test/json_document_io_benchmark_test.dart --reporter expanded
flutter test --no-pub test/library_pipeline_benchmark_test.dart --dart-define=LIBRARY_OFFLINE_BENCHMARK=true --reporter expanded
flutter test --no-pub test/library_pipeline_benchmark_test.dart --dart-define=LIBRARY_OFFLINE_BENCHMARK=true --dart-define=LIBRARY_BENCHMARK_WAL=true --reporter expanded
flutter drive --profile --no-pub -d windows --driver=test_driver/ui_performance_test.dart --target=integration_test/ui_performance_test.dart --dart-define=PERF_SCENARIO=library-large --dart-define=PERF_LIBRARY_PREPARED=true
```

比较旧版本时需保留新增的 `prepared_index_rewrite` 基准。性能数据用于同机对比，不设跨设备的绝对耗时断言。
