<p align="center">
  <img src="assets/icons/app_mark_light.png" alt="Doujin Audio 应用图标" width="160">
</p>

# Doujin Audio

简体中文 | [English](README.en.md) | [日本語](README.ja.md) | [Türkçe](README.tr.md)

面向 ASMR、同人音声与本地媒体库的 Android / Windows 播放器。支持本地音视频、在线作品库播放与下载，可同时管理多个播放会话，独立设置进度、音量、字幕和音效。

[下载安装](https://github.com/NameIess-art/Doujin-Audio/releases/latest) · [更新记录](release_notes.md) · [GPL-3.0](LICENSE) · [隐私说明](PRIVACY.md) · [安全说明](SECURITY.md)

[下载与安装](#下载与安装) · [应用截图](#应用截图) · [主要功能](#主要功能) · [Windows 使用说明](#windows-使用说明) · [开发与发布](#开发与发布)

## 下载与安装

从 [GitHub Latest Release](https://github.com/NameIess-art/Doujin-Audio/releases/latest) 下载安装包。Android 不确定设备架构时可选择 universal；Windows 支持 Windows 10/11 x64，运行依赖随包提供。每个安装包均附带同名 `.sha256` 校验文件。

| 平台 | 安装包 | 适用设备 |
| --- | --- | --- |
| Android universal | `DoujinAudio-android-universal-<tag>.apk` | 包含 arm64-v8a、armeabi-v7a、x86_64，适合不确定架构的用户 |
| Android arm64-v8a | `DoujinAudio-android-arm64-<tag>.apk` | 大多数现代 64 位 Android 设备，体积更小 |
| Android armeabi-v7a | `DoujinAudio-android-armv7-<tag>.apk` | 旧款 32 位 ARM Android 设备 |
| Android x86_64 | `DoujinAudio-android-x64-<tag>.apk` | x86_64 平板、模拟器及兼容设备 |
| Windows x64 | `DoujinAudio-windows-x64-<tag>-setup.exe` | Windows 10/11，当前用户安装 |

手动覆盖更新 Android 时，请下载与已安装包相同的类型。分架构 APK 的版本号带有架构偏移，从分架构 APK 改装 universal 时，即使发布版本更新，系统也可能将其判为降级。

对应的 SHA256 校验文件：

```text
DoujinAudio-android-universal-<tag>.apk.sha256
DoujinAudio-android-arm64-<tag>.apk.sha256
DoujinAudio-android-armv7-<tag>.apk.sha256
DoujinAudio-android-x64-<tag>.apk.sha256
DoujinAudio-windows-x64-<tag>-setup.exe.sha256
```

官方仅通过 GitHub Release 分发，不提供应用商店 AAB 或 iOS 版本。当前版本以 [`pubspec.yaml`](pubspec.yaml) 为准。

> **旧版本升级：**当前 Android 应用 ID 为 `com.doujin.audio`，作为独立应用安装，不能覆盖更名前的版本，也不会继承其私有数据。`.dabackup` 完整恢复限同平台，Android 与 Windows 可增量合并。导入需要兼容的备份格式和数据库版本。更名前的数据和旧格式备份不自动迁移。

### 第一次使用

1. 安装对应平台的安装包。Android 如提示安装受限，请允许打开 APK 的浏览器或文件管理器安装未知应用；Windows 按安装向导完成当前用户安装。
2. 在“本地作品库”添加媒体目录、子文件夹或单个文件。Android 通过 SAF 系统选择器授权，Windows 选择本地文件夹。
3. 点击作品进入详情，点击音频或视频条目开始播放；也可在“在线作品库”浏览 ASMR.ONE 与 Japanese ASMR 资源，ASMR.ONE 账号同步功能需登录。
4. Android 可长按本地作品库或播放列表中的可选条目进入多选，也可左滑播放队列条目打开编辑操作。在线作品库可点开作品查看操作。Windows 使用右键菜单，在本地／在线作品库或播放列表中右键选择“多选”，即可选中当前条目并继续选择其他条目。Windows 关闭主窗口后仍在托盘运行，结束播放并退出时请选择托盘“退出”。

## 应用截图

### 手机端（Android）

<table>
  <tr>
    <td align="center" valign="top"><strong>本地作品库（列表）</strong><br><img src="docs/screenshots/android-local-library-list.png" alt="本地作品库（列表）" width="195"></td>
    <td align="center" valign="top"><strong>本地作品库（网格）</strong><br><img src="docs/screenshots/android-local-library-grid.png" alt="本地作品库（网格）" width="195"></td>
    <td align="center" valign="top"><strong>作品详情</strong><br><img src="docs/screenshots/android-work-details.png" alt="作品详情" width="195"></td>
    <td align="center" valign="top"><strong>播放列表</strong><br><img src="docs/screenshots/android-playlist.png" alt="播放列表" width="195"></td>
  </tr>
  <tr>
    <td colspan="4" align="center" valign="top"><strong>播放详情（横屏）</strong><br><img src="docs/screenshots/android-playback-landscape.png" alt="播放详情（横屏）" width="780"></td>
  </tr>
</table>

### 桌面端（Windows）

<table>
  <tr>
    <td align="center" valign="top"><strong>本地作品库（列表）与作品详情</strong><br><img src="docs/screenshots/windows-local-library-list.png" alt="本地作品库（列表）与作品详情" width="390"></td>
    <td align="center" valign="top"><strong>本地作品库（网格）与作品详情</strong><br><img src="docs/screenshots/windows-local-library-grid.png" alt="本地作品库（网格）与作品详情" width="390"></td>
  </tr>
  <tr>
    <td align="center" valign="top"><strong>播放列表与作品详情</strong><br><img src="docs/screenshots/windows-playlist.png" alt="播放列表与作品详情" width="390"></td>
    <td align="center" valign="top"><strong>播放详情</strong><br><img src="docs/screenshots/windows-playback-details.png" alt="播放详情" width="390"></td>
  </tr>
</table>

## 主要功能

### 播放与音效

- **多会话与自定义队列**：同时保留多个独立会话，分别记录音轨、进度、音量、循环模式、字幕与音效。队列可命名、排序、拖动重排和自定义配色，支持批量暂停、恢复与移除。已保存的会话可置顶，临时会话也可加入多选。
- **六种播放模式**：单曲循环、当前文件夹顺序或随机、跨文件夹顺序或随机、播完单曲后停止。移除队列中的当前曲目后，音频继续播放至结束或手动切歌。
- **播放控制**：播放 / 暂停、上一曲 / 下一曲、快进 / 快退、精细进度调节与失败重试，加载和缓冲时显示状态反馈。
- **音频调节**支持 EQ 预设与频段增益、跳过静音、轻度降噪、动态音量平衡、左右声道互换与平衡，以及保持音高的 0.25x–3.0x 变速。Android 使用原生 EQ，Windows 使用软件 EQ。播放立体声音轨时，可在声道平衡页调节耳机里的虚拟前后方位。 [前后方位所用的 MIT KEMAR 数据](assets/audio/KEMAR.md)
- **时间轴标记**：为时间点或片段添加名称和颜色，设置区间循环；标记可随本地元数据和备份保存。
- **视频播放**：在播放详情页查看视频，支持全屏、息屏音频播放及“仅播放音频”模式。
- **Android 屏幕方向**：主界面固定竖屏，播放详情和全屏视频可随设备旋转。播放详情、全屏视频和睡前模式隐藏系统栏，从屏幕边缘滑动可临时显示。

### 字幕与台本

- 自动匹配同名字幕或手动关联，支持 `.srt`、`.ass`、`.ssa`、`.vtt`、`.lrc`。播放详情、迷你播放条与系统悬浮窗同步显示，支持时间偏移调节、全文时间轴浏览与点击定位。
- 悬浮字幕可拖动，并自定义字体、大小、颜色、背景透明度及描边；Android 需悬浮窗权限，Windows 使用独立置顶窗口。
- 导入本地字幕时，将所选文件重命名并移动到音频同目录；已有字幕时确认是否覆盖，取消则保留原文件。可新增、修改和删除字幕，支持撤销删除及时间重叠校验，按原格式写回关联文件，兼容 Android SAF。
- 通过 Android SAF 编辑字幕需要对字幕所在目录有创建和重命名权限。仅授权单个文件或文档提供方无法安全替换时，保存会失败并保留原字幕。
- 支持对无台本的本地日语音频直接执行离线语音识别，生成 `.srt` 字幕（已有主字幕时确认是否替换，其余字幕保留。同名 SRT 已被其他字幕占用时改用独立文件名）；也可手动选择 `.txt` / `.md` 日语台本，匹配音频并生成 `.lrc` 时间轴，含有效时间轴的 `.txt` 可直接导入。日语字幕默认通过 Google 公共在线接口翻译为中文或英文，也可在「设置 → 翻译与模型」中切换为自定义 OpenAI 兼容接口或本地 Ollama 大模型并自定义提示词，保留时间轴并保存为“原文＋译文”的 SRT。
- 每次翻译单独保存为 `<完整音频文件名>.translated.<目标语言>.srt`（中文为 `zh-CN`，英文为 `en`），重名时添加 `.2`、`.3` 等序号，原字幕和其他译文不变。字幕菜单的“选择字幕”可切换原字幕与各版译文，并记住每个音频的选择；翻译成功后自动启用新译文。
- 字幕翻译明确指定日语源语言，保留多行原文；单条字幕在请求长度限制内作为完整文本翻译，使用自定义大模型时自动附带前序语境。新译文 SRT 带有不参与本应用字幕显示的原文边界标记，重新翻译时只处理原文，不重复翻译旧译文。编辑新生成的双语字幕时，原文和译文分开修改，保留原文边界。
- 识别与翻译结果保存在本地音频同目录；在线音频的结果保存在应用数据目录。语音识别与台本识别首次使用会按需下载并校验对应的本地模型，也可在「设置 → 翻译与模型」中切换语音识别模型、预下载或删除已下载模型释放空间，任务支持后台处理、查看进度和中断续接。**32 位 Android 暂不支持离线语音识别与台本识别，但支持在线字幕翻译。** 字幕翻译会将原文发送至当前所选翻译服务（Google 或自定义接口），失败或取消不会覆盖字幕。

### 本地媒体库

- **目录与分类**：保留文件夹层级，支持声优、标签、发售日期、添加时间和标题等分类与排序，以及时长筛选、多关键词搜索、置顶、拖动排序和批量添加队列。
- **目录授权**：Android 使用 SAF 持久授权，也支持直接路径扫描与单文件导入；Windows 使用本地文件夹。
- **导入与浏览**：导入时预先整理作品资料、时长、附件目录和缩略图。作品列表按页读取，详情按目录读取。升级后初次使用会重建作品索引，保留已有资料和播放记录。外部修改文件后，可刷新本地作品库更新索引。
- **封面管理**：从目录图片、音频内嵌图像或视频帧提取封面，可优先使用文件自身封面，也可手动选择；重复内嵌封面去重，支持 WAV APIC 封面。
- **作品附件**：在详情页浏览 `.txt`、`.md`、`.pdf` 台本与文档。文本查看页右上角的更多菜单可打开文件列表、调整编码和字号或复制全文。PDF 支持分页预览，远程文档预览上限为 32 MiB。
- **页面翻译**：本地与在线作品库作品详情页右上角可翻译标题、社团、标签及目录和文件名；文本查看页右上角可翻译已加载的 TXT 与 Markdown 正文，保留 Markdown 排版、链接和代码，PDF 不支持翻译。目标语言跟随应用语言，再次点击恢复原文，处理中可取消。仅改变显示，不改写作品信息、路径或源文件。默认使用无需配置的 Google 公共在线接口；开启自定义大模型翻译时，默认对长台本与双语字幕生效（也可切换为全局所有翻译）。
- **作品元数据**：通过 RJ 编号、文件名或标题检索作品信息，依次使用 ASMR.ONE、DLsite、Japanese ASMR；前序来源查询失败或字段仍缺失时继续获取，后序来源仅补充缺失字段，信息完整后停止查询。支持批量匹配、逐部审查、编辑后确认保存。带 RJ 编号的本地作品可直达在线作品库下载页，将文件补充到当前作品目录。
- **移出与恢复**：移出媒体库时提供撤销操作，已移出的目录会在后续扫描中忽略，也可从“已移除目录”恢复。
- **评价与状态**：在本地或在线作品详情标记想听、在听、听过、重温或搁置，保存个人评分和听后感。作品可按状态筛选及按个人评分排序。实际收听达到条件可自动更新状态，标为听过时可撤销。符合条件的作品可登录 ASMR.ONE 同步评价。
- **局域网共享与 WebDAV 远程源**：Windows 可在设置中开启可选的局域网流媒体服务（支持 6 位访问码保护、远程编辑权限开关与 UDP 同网段自动发现），供手机端免扫描直接浏览电脑端已整理的作品元数据、封面、外挂字幕、台本与音视频并流式播放；双端均可通过本地作品库标题栏右上角的媒体源菜单在本地库、Windows 局域网源与 WebDAV 目录源（如 NAS、alist）间无感切换、共用搜索与排序，支持长按／右键多选、远程编辑作品信息与目录名、修改收听状态及评价并实时同步，也可将远程作品下载到本地媒体库。

作品信息使用目录内的 `doujin-audio.json` 保存，包含选定封面、时间轴标记和片段循环。扫描导入与 RJ 编号补全不改写已有 JSON；自动补齐时长只更新空白时长，保留其他字段和条目，文件不可读或格式不兼容时保留原文件。目录作品的标记使用轨道相对路径，便于移动后恢复；重复导入保留较新的标记。

### 在线作品库与下载

- 在同一个页面浏览与搜索 ASMR.ONE、Japanese ASMR，无需选择来源；同编号作品合并，优先使用 ASMR.ONE。收录、最新与推荐聚合两站，销量、评分与评价榜使用 ASMR.ONE 的真实指标。收藏和历史统一在本地管理，其中 ASMR.ONE 内容可登录后同步。待同步操作只会提交到记录该操作的账号，未登录时的操作和旧版未标记归属的操作保留在本地。
- Japanese ASMR 搜索与目录通过 Eara 服务（`earaasmr.com`）获取，播放和下载直接访问媒体站点。第三方接口可能变更或暂时不可用；单站失败会提示并保留另一站结果。该接口目前只提供发行顺序，Japanese ASMR 在“收录时间”中按已加载批次的收录日期参与排序，不能保证其跨页全站收录顺序。
- 搜索页的热门声优、标签使用 Eara 的热门建议接口，进入时先显示缓存或随包快照，后台更新；每栏默认三行，展开最多显示前 30 项。
- Japanese ASMR 按章节在线播放、显示进度和切换曲目；下载时解析原文件页面与实际地址，网络失败先有限重试，仍无法获取原文件时尝试 HLS 并将该章节保存为 M4A。接口未提供大小时显示“大小未知”，完成后记录实际文件大小。HLS 章节暂停后重新下载该未完成章节，不复用未完成的转封装文件。
- 下载单曲、子文件夹或整个作品，保留原目录结构，封面另存至 `Cover/<RJ号>.<扩展名>`。Android 使用 SAF 下载目录，Windows 使用本地文件夹。
- 支持单任务或全局暂停、断点续传与失败重试。可设置同时下载 1–5 部作品，重试上限 3–10 次（默认 5 次）；退至后台或退出前挂起任务，恢复后继续传输。
- 任务页可全部暂停或继续，清理已完成只移除任务记录。重复添加已有下载时可跳转到任务页。
- 断点续传只复用可验证为同一远程版本的临时文件；无法验证的旧断点会重新下载。播放自动缓存完整下载并校验长度后才启用，旧版自动缓存会重新生成；已完成的用户下载文件不作批量重建。
- 启用保存作品信息时，下载任务按 RJ 编号复用 ASMR.ONE → DLsite → Japanese ASMR 的获取与补缺逻辑，语言沿用作品信息语言设置；全部获取失败或无 RJ 编号时保留在线目录数据，不中断媒体下载。新建 `doujin-audio.json` 在媒体文件写入前完成，已有 JSON 保持不变。
- 作品完整下载后自动刷新已添加的媒体库；**下载目录不会自动加入媒体库**，库外作品仍需手动导入。

### 定时与后台播放

- 设置倒计时后，可开启「会话播完后暂停」。到点时，各播放会话在当时的曲目播完后暂停。支持暂停前淡出、预设时间自动恢复及恢复时淡入。
- 倒计时运行中可增减 5 或 15 分钟。睡前模式可双击控制播放，长按屏幕两秒退出。
- Android 由原生前台媒体服务和 Media3 维持后台播放，息屏后可继续切曲、循环和随机播放。支持通过系统媒体通知控制播放，并在网络恢复后尝试从原进度续播。精确闹钟权限用于定时暂停和自动续播。
- Android 的 Doze 和厂商后台限制仍可能影响长时播放，可在“权限与后台”检查电池优化和后台权限。唤醒锁不能绕过系统限制。
- Windows 的定时任务只在指定时间触发，开机登录时不会自动启动播放器。睡眠唤醒取决于硬件与电源策略，**不支持关机唤醒或未登录时播放**。

### 我的：播放统计、历史与兴趣

底部菜单和横屏侧栏均在“播放列表”之后依次提供“我的”与“设置”。“设置 → 通用 → 页面显示”可隐藏“我的”。显示中的“我的”和“设置”均可设为启动页面。底部菜单的按钮平分可用宽度。

- **播放时长**：合并统计本地与在线作品库的实际收听时间，支持日、周、月、季、年间隔。多列表同时播放不重复累计，暂停与缓冲不计时，倍速不放大时长；旧播放历史不会反推为过去的收听时长。
- **柱状图与方格图**：在日期行右侧切换显示样式，并记住上次选择。方格图按可用区域放大、固定 7 行铺满，最新时间段位于右下角；跟随主题色以深浅表示时长，收听越久颜色越浓。
- **日期与时长查看**：点击日期可输入选择，图表支持横向滚动查看历史；点击柱子或方格显示对应日期范围和准确时长，Windows 还支持鼠标悬停提示、拖动、滚轮与触控板滚动。
- **播放历史**：本地与在线作品按最近播放顺序排列，每页 10 条。带播放时间的记录按本地日期分组，并在时间线上显示播放时间。可点击页码，在显示范围内直接跳转。Android 左滑、Windows 右键可删除并撤销，累计收听时长保持原值。点击进入作品详情，优先打开仍在媒体库中的本地版本，来源不可用时提示。本地作品名称遵循“本地名称显示”设置。
- **兴趣偏好（标签、声优、社团）**：在「我的」页面通过「标签」「声优」「社团」选项卡查看常听前 20 项，点击可复制名称。标签不足 20 项时，已确认的手动标签补入自动选中列表。被其他标签挤出后，仍会保留手动选中状态。手动选择不限数量，确认后参与推荐偏好。
- **不感兴趣排除**：支持在各分类管理页中选择或取消排除标签、声优与社团，隐藏在线作品库各列表中命中的作品；原收藏、历史、下载和正在播放的内容保留，“我的”播放历史也继续显示。完整元数据支持离线搜索与批量保存。

### 个性化与数据维护

- **网络服务**：测试 DLsite、ASMR 镜像和 Japanese ASMR 的连通性，选择镜像；支持系统/VPN、HTTP、SOCKS5（可选账户认证）与自定义 DNS。配置用于应用内网络请求，包括在线播放、下载、更新和翻译；新连接生效，当前任务继续。代理密码加密保存在本机，不随普通设置备份。
- 浅色、深色或跟随系统主题，支持纯黑主题与菜单栏毛玻璃效果，自选主题色、启动页面、转场速度、减少动画与封面解码质量；界面支持简体中文、英语和日语。
- Android 可调整耳机断开、短暂焦点丢失与通话结束后的行为，并选择独占焦点或与其他应用混音。
- `.dabackup` 统一备份媒体库、设置、播放历史与会话、时间轴标记及 ASMR.ONE 凭据。导入时先完成完整性与数据库版本校验：同平台可选下次冷启动整库完整恢复（失败自动回滚，保留较新的本地「我的」收听时长、历史与兴趣偏好）或免重启增量合并同步；跨平台（Windows ↔ Android）自动执行免重启增量合并同步，按 `RJ 编号 + 作品内相对路径` 合并播放进度、单曲收藏、作品收听状态与评价、按设备幂等累加的收听时长统计、时间轴标记与兴趣偏好，并可按需勾选同步 ASMR.ONE 账号与通用设置（跳过本地路径与目录授权）。导出的备份可能包含未加密的 ASMR.ONE 凭据。
- 封面持久缓存支持重启后或离线读取，不按时间或容量自动淘汰。列表、筛选、分页与浏览位置仅在当前运行期间保留，详情重新打开时加载文件树。
- Android 提供存储分析和分类缓存清理；Windows 隐藏“权限与后台”“缓存”“存储空间”等手机专属设置，内部缓存仍服务于播放和下载。清理保留用户源文件、手选封面、收藏、历史及播放状态。
- 导出移除敏感账号信息的诊断报告，便于提交故障反馈。
- **跨平台自动同步**：除 `.dabackup` 手动导入导出外，远程库列表下拉刷新会自动在局域网间执行双向进度与统计同步。在「数据与存储」中打开「WebDAV跨平台同步」后，应用会复用各 WebDAV 媒体源的连接，在启动、切后台及刷新时合并设备数据，并将同一份设备分片（`.dasync`）写入可用的 WebDAV 媒体源。

## 支持格式

| 类型 | 格式 |
| --- | --- |
| 音频 | `flac`、`wav`、`mp3`、`m4a`、`aac`、`ogg`、`opus`、`3gp` |
| 视频 | `mp4`、`mkv`、`webm`、`mov`、`m4v`、`avi`、`3gp` |
| 字幕 | `.srt`、`.ass`、`.ssa`、`.vtt`、`.lrc` |
| 文档 | `.txt`（编码探测）、`.md`、`.pdf` |
| 封面 | `jpg`、`jpeg`、`png`、`webp`、音频内嵌图像、视频帧 |
| 备份与同步 | `.dabackup`（同平台完整恢复 / 跨平台增量合并同步） |

## Windows 使用说明

主界面采用横向布局，默认客户区 1280×800、最小 960×600 逻辑像素，支持调整窗口大小与最大化。卡片通过右键菜单操作，元数据标签通过右键复制，纵向页面提供常显滚动条。悬浮字幕在主窗口前台与后台均显示，可拖动、调整宽度，并按文字换行和调整高度。位置和宽度在重启后保留。

关闭主窗口进入托盘；托盘“退出”会保存数据并结束进程。应用提供单实例、系统媒体控制、音频输出设备变更处理和任务栏缩略图播放按钮。悬停任务栏图标时，缩略图优先显示正在播放的音频封面。全部暂停后，保留刚显示的音频封面，或取本次运行中最近播放的可用封面。没有可用的播放封面时，按播放列表顺序显示临时会话封面。光标移到缩略图上时，全尺寸预览显示应用页面，窗口最小化时使用最小化前的画面。升级保留用户数据，卸载清理定时任务但保留用户数据目录。

按 `F1` 查看键盘帮助和全局快捷键注册状态：

| 范围 | 按键 | 操作 |
| --- | --- | --- |
| 系统全局（含后台与托盘） | `Ctrl+Alt+Space` | 播放 / 暂停 |
| 系统全局 | `Ctrl+Alt+←` / `→` | 上一曲 / 下一曲 |
| 系统全局 | `Ctrl+Alt+↑` | 恢复主窗口 |
| 应用前台 | `Ctrl+Space` | 播放 / 暂停 |
| 应用前台 | `Ctrl+←` / `→` | 上一曲 / 下一曲 |
| 应用前台 | `Alt+←` / `→` | 后退 / 前进 5 秒 |
| 应用前台 | `↑` / `↓` | 当前控制会话音量增加 / 减少 5% |
| 主界面 | `Ctrl+1` 至 `Ctrl+4` | 按显示顺序切换导航页面 |
| 主界面 | `Ctrl+Tab` / `Ctrl+Shift+Tab` | 下一页 / 上一页 |
| 控件与菜单 | `Tab` / `Shift+Tab`、`Enter` | 移动焦点并激活控件 |
| 卡片 | `Shift+F10` 或菜单键 | 打开操作菜单 |
| 菜单与页面 | `↑` / `↓`、`Esc` | 选择菜单项、关闭菜单或返回 |

输入文本时保留编辑按键；空格优先激活已聚焦按钮，未被控件使用时控制播放。全局快捷键被其他程序占用时，帮助中会显示不可用。播放控制与系统媒体控制使用同一个会话选择规则。

## 应用内更新与隐私

应用在启动时或设置页手动检查 GitHub Latest Release，按平台与 CPU 架构选择安装包，展示下载进度，并在 **SHA-256 校验通过后**启动 Android 系统安装器或 Windows 安装向导。Android 无法判断架构时选择 universal，Windows 选择 x64 安装包。Windows 安装向导在用户确认安装时请求退出播放器。

媒体库索引、设置和播放状态保存在设备本地。网络用于在线目录和元数据、GitHub 更新、按需下载本地语音识别和台本对齐模型、用户发起的翻译，以及用户配置的远程库和同步。语音识别及台本对齐在本机处理。Windows 局域网共享默认关闭，局域网服务使用 HTTP。文件及悬浮窗权限在使用相应功能时申请。 [隐私说明](PRIVACY.md)

### Android 权限

| 权限 | 用途 |
| --- | --- |
| `READ_MEDIA_AUDIO` / `READ_EXTERNAL_STORAGE` | 直接文件系统扫描与传统文件选择 |
| `MANAGE_EXTERNAL_STORAGE` | 可选的完整存储访问，使用 SAF 时无需此权限 |
| `FOREGROUND_SERVICE_MEDIA_PLAYBACK` / `WAKE_LOCK` | 后台与息屏播放 |
| `SYSTEM_ALERT_WINDOW` | 系统悬浮字幕 |
| `SCHEDULE_EXACT_ALARM` / `RECEIVE_BOOT_COMPLETED` | 精确定时与重启后任务恢复 |
| `REQUEST_INSTALL_PACKAGES` | 下载更新后调用系统安装器 |
| `INTERNET` | 在线资源、元数据查询与更新 |

## 开发与发布

共享界面和业务逻辑使用 Flutter，Android 播放核心为 Media3 / ExoPlayer，Windows 为 media_kit / libmpv。代码按职责组织：

| 路径 | 职责 |
| --- | --- |
| `lib/app/` | 启动、依赖组装、路由、全局状态、主题与语言 |
| `lib/core/` | 持久化、平台网关、共享媒体模型与通用组件 |
| `lib/features/` | Library、Player、ASMR、Settings 与 Data Support，按 `domain` / `application` / `presentation` 分层 |
| `android/` | 播放服务、Channel、扫描、存储、元数据、字幕与更新 |
| `windows/runner/desktop/` | 窗口、托盘、系统媒体控制、悬浮字幕与定时任务 |
| `test/`、`integration_test/` | 单元、Widget 与平台集成测试 |
| `tool/` | 校验、依赖准备、构建与安装包脚本 |

### 本地验证

```powershell
flutter pub get
flutter analyze
flutter test
$tag = dart tool/verify_release.dart --print-tag
dart run tool/verify_release.dart --tag $tag
```

### Android Release 构建

配置 `android/key.properties` 与对应 keystore 后构建。缺少正式签名信息时会终止，不回退至 debug 签名。

```powershell
flutter build apk --release --obfuscate --split-debug-info=build/app/outputs/symbols
flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64,android-x64 --obfuscate --split-debug-info=build/app/outputs/symbols
```

### Windows 构建

安装 Flutter 3.41.6、Visual Studio 的“使用 C++ 的桌面开发”组件和 Windows SDK，然后运行：

```bat
tool\build_windows.bat
```

统一脚本支持从任意工作目录调用，下载并校验固定版本的媒体工具和 Inno Setup，构建 Release 后在 `dist/windows/` 输出安装包与 `.sha256`。安装包包含所需 DLL、Flutter 资源和媒体工具，不能只复制主 EXE；默认未进行 Windows 代码签名。

直接运行 `flutter run -d windows` 前，先执行 `tool\build_windows.bat -PrepareOnly` 准备媒体工具。`-SkipBuild` 仅复用已构建的 Release，不替代构建验证。Debug 与安装版分别保持单实例，调试定时任务也相互隔离。

### GitHub Release

[GitHub Actions](.github/workflows/flutter.yml) 负责静态分析、全量 Flutter 测试、Android JVM 测试、双端验证构建和正式打包。正式 Release 包含 Android universal、arm64、armv7、x64 APK 与 Windows x64 安装包，每个资产附带同名 `.sha256`。

Flutter 检查、Android 验证与 Windows 打包并行执行；Android 基础验证完成后，模拟器测试与正式 APK 构建并行，共用本次流水线已编译并校验的字幕原生库。Gradle 依赖和 Windows 工具下载也会缓存。正式发布仍等待所有必需检查通过，再统一发布双端资产。

创建 tag 前，确认版本与 `pubspec.yaml` 一致，并等待对应提交的主分支 CI 全部成功：

```powershell
$tag = dart tool/verify_release.dart --print-tag
dart run tool/verify_release.dart --tag $tag
git push origin main
# 等待该提交的主分支 CI 全部成功后，再创建并推送 tag。
git tag $tag
git push origin $tag
```

Tag 流水线使用正式签名密钥构建 Android 资产，验证签名、ABI 和校验和，生成 Windows 安装包；全部构建成功后创建 Draft Release，确认资产完整后公开发布。当前版本说明见 [更新记录](release_notes.md)，历史版本见 [GitHub Releases](https://github.com/NameIess-art/Doujin-Audio/releases)。

## 支持项目

欢迎通过 [爱发电](https://ifdian.net/a/nameIess) 支持持续维护。赞助完全自愿，不解锁特权或额外付费功能，所有功能均免费开放。
