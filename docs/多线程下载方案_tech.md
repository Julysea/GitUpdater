# GitUpdater 分段并行下载 — 实现文档

## 目标

单文件下载改为 N 连接并行分段，提升速度。保留单连接作为回退。

## 约束

- AutoIt v3 单进程单线程，libcurl 8.23.0 x64（DllCall），已用 curl_multi。
- UTF-8 with BOM。不引入新依赖。
- 不改 ui.au3 / archive.au3 的现有逻辑（config.au3 只加读取）。

## 改动范围

| 文件 | 改动 |
|------|------|
| `include/net.au3` | 新增分段传输函数、Range 探测、预分配、辅助函数 |
| `include/download.au3` | `DownloadAsset()` 中按条件选择分段或单连接 |
| `include/accel.au3` | 加速代理集成：`_AccelHeadRequest()`（Range 探测经加速代理）、`_AccelTryDownload()`（下载尝试经加速代理，见下文"加速代理集成"） |
| `GitUpdater.au3` | 新增全局变量 `$g_downloadSegments`、`$g_segmentThreshold` |
| `include/config.au3` | `LoadSettings()` 读取新配置 |
| `gitupdater.ini.example` | 文档化新配置 |

## 新增配置

```ini
[Internet]
DownloadSegments = 4        ; 并行分段数，1 = 禁用
SegmentThreshold = 10485760 ; 小于此字节数不分段（默认 10MB）
```

## 核心设计

### 原理

文件总大小已知（来自 Release API 的 asset size，或 HEAD 响应的 Content-Length）。按分段数 N 均分：每段大小 = Floor(totalSize / N)，第 i 段范围为 [i*segSize, (i+1)*segSize - 1]，最后一段延伸到 totalSize - 1（处理除不尽）。

N 个 curl easy handle，各设 `CURLOPT_RANGE = "start-end"`，全部挂到同一个 curl_multi 并行传输。

### 关键决策

1. **单进程多 handle，不用多进程。** curl_multi 天然支持，无 IPC。
2. **每段独立文件句柄 + SetFilePointerEx 定位写入。** 共享句柄上 seek + write 非原子，并发分段会互相覆盖；独立句柄各有文件指针，互不干扰。
3. **预分配文件**（CreateFile CREATE_ALWAYS + SetFilePointerEx + SetEndOfFile 到 totalSize），各段写各自偏移。
4. **整体重试，不单独重试失败分段。** 复用现有 DownloadAsset 重试循环。
5. **Range 探测用 HEAD 请求**，避免不支持 Range 时下载整个文件；探测同时获取 Content-Length，供大小未知的场景使用。

## 技术要点

### 1. libcurl 常量

net.au3 新增 `CURLOPT_RANGE`、`CURLOPT_NOBODY`、`CURLOPT_HEADERFUNCTION`、`CURLOPT_HEADERDATA`。

### 2. 分段上下文

每个分段一个上下文结构（文件句柄、当前写入偏移、本段已接收字节、段索引），通过 `CURLOPT_WRITEDATA` 传给写入回调。上下文 DllStruct 存入全局数组保持 alive，防止回调访问已释放内存；传输结束后清空。

### 3. 写入回调

只注册一次，通过 WRITEDATA 区分分段。回调逻辑：从 userdata 重建上下文 → `SetFilePointerEx` 定位到本段当前偏移 → `WriteFile` 写入 → 更新偏移和已接收计数并同步到全局分段接收数组 → 返回写入字节数（失败返回 0，curl 中止该传输）。

**DllCall 类型注意：** `SetFilePointerEx` 的 `LARGE_INTEGER liDistanceToMove` 在 x64 下按值传递（通过寄存器），AutoIt DllCall 用 `'int64'` 类型直接传值。传指针会被当成移动距离，导致文件指针定位错误。

### 4. 文件预分配

CreateFile 用 CREATE_ALWAYS + GENERIC_WRITE，**共享模式设为读写共享**（否则后续分段句柄无法打开同一文件）。然后 `SetFilePointerEx` 把指针移到 totalSize，再 `SetEndOfFile` 扩展文件。

**SetEndOfFile 只接受句柄**，把文件大小设为当前指针位置，不接受大小参数——必须先用 SetFilePointerEx 定位。检查两步返回值（磁盘空间不足会失败），失败时关闭句柄、返回错误，调用方回退单连接。

### 5. Range 探测

**不能用 GET + Range 头探测**（服务器不支持时会返回 200 + 完整文件）。正确方案是 HEAD 请求，检查响应头 `Accept-Ranges: bytes`。

- **用 multi 接口驱动 + 循环内泵送 GUI 消息**，不能用阻塞的 curl_easy_perform——状态窗口在探测前已显示，阻塞调用会导致窗口"未响应"。
- **响应头捕获：** 头回调把字节写入缓冲区；读取时注意 byte 数组经 DllStructGetData 返回的是十六进制串，需按 char 数组重新解释同一块内存才能得到原始文本。
- **Content-Length 从响应头解析**（取最后一个匹配，即重定向后最终响应的值），存入全局变量。getinfo 方式对 HEAD 请求取不到值。
- **回退：** HEAD 失败或不支持 Range → 单连接下载。

### 6. 主传输函数

签名：`NetDownloadSegmented($url, $file, $totalSize, $segments, $callback)`

流程：
1. 计算 N 段范围。
2. 预分配文件。
3. `curl_multi_init`。
4. 每段：打开独立文件句柄 → `curl_easy_init` → 设置选项（同 `_NetTransfer`，外加 `CURLOPT_RANGE`、`CURLOPT_NOPROGRESS=1`）→ 写入回调指向全局回调、WRITEDATA 指向该段上下文 → `curl_multi_add_handle`。
5. 传输循环：`curl_multi_perform` → `curl_multi_poll(100ms)` → 汇总各段已接收字节调进度回调（返回 False 则取消）。
6. `curl_multi_info_read` 收集每段结果。
7. 清理：每段 remove_handle + easy_cleanup + CloseHandle，multi_cleanup，关闭预分配句柄。
8. 结果：任一段失败 → SetError(2)；取消 → SetError(9)；全部成功 → SetError(0)。

### 7. easy handle 选项

复用 `_NetTransfer` 的选项集（URL、UserAgent、FOLLOWLOCATION、MAXREDIRS、NOSIGNAL、CONNECTTIMEOUT、LOW_SPEED、SSL 验证、PROTOCOLS、ACCEPT_ENCODING=identity、代理）。

差异：加 `CURLOPT_RANGE`；`CURLOPT_NOPROGRESS=1`（进度由外层汇总）；写入回调和 WRITEDATA 用分段上下文。

### 8. CURLMsg 结构读取（x64）

`curl_multi_info_read` 返回 CURLMsg 指针。x64 布局：msg(int) @+0，easy(ptr) @+8，result(int) @+16。通过 easy 指针匹配各段 handle 找到段索引，读取 result 判断该段是否成功。

### 9. 进度回调集成

现有 `DownloadProgress($received, $total)` 不需要修改。传输循环中汇总所有分段的已接收字节后调用。回调内的 `GUIGetMsg()` 保证窗口响应。

### 10. 取消处理

进度回调返回 False → 退出传输循环 → 清理所有 handle → 返回 SetError(9)。curl_multi_remove_handle 会中止正在进行的传输。

### 11. download.au3 集成

探测在重试循环**之前**执行一次，结果（是否分段、文件大小）在循环外确定：

- 条件：`$g_downloadSegments > 1` 且 Range 探测通过 且 `$remoteSize > $g_segmentThreshold`。
- 满足 → 调 `NetDownloadSegmented`；否则 → 调现有 `NetDownload`。
- **`$remoteSize <= 0`（API 未返回 size，如 release notes 链接）时**，用 HEAD 探测得到的 Content-Length 补全后再判断；HEAD 也拿不到大小时才回退单连接。

### 11a. 加速代理集成（accel.au3）

启用加速下载后，分段下载的两个入口都改走 accel.au3 的包装函数，加速代理对分段/单连接透明：

- **Range 探测**：`DownloadAsset()` 调 `_AccelHeadRequest($url)` 而不是直接调 `_NetHeadRequest`。GitHub 链接且加速选项勾选时，先用加速列表第一个地址探测（Range 支持与 Content-Length 都来自加速代理的响应）；探测失败回退直连探测。这样"探测的 URL"和"实际下载的 URL"一致。
- **下载尝试**：`DownloadAsset()` 调 `_AccelTryDownload($url, $file, $size, $segments, $resume, $callback)`。该函数按 `_AccelBuildList()` 的顺序逐个加速代理尝试（自定义优先、其次下拉框选中的内置代理），全部失败回退直连；内部按 `$segments > 1` 且 `$size > 0` 选择 `NetDownloadSegmented` 或 `NetDownload`。
- **取消语义不变**：加速代理尝试中用户取消（error 9）立即停止并原样上报，不再尝试下一个加速代理；部分文件与进度文件保留，续传逻辑不受影响。
- 未启用加速（两个选项都没勾）或非 GitHub 链接时，`_AccelTryDownload` / `_AccelHeadRequest` 退化为直接调 `NetDownloadSegmented` / `NetDownload` / `_NetHeadRequest`，行为与集成前完全一致。

### 12. 下载后校验

分段下载完成后，对比文件大小与 `$remoteSize`（API 值或 HEAD 的 Content-Length）。不符视为失败，走重试。

## 测试清单

- [x] < 10MB 文件 → 单连接
- [x] > 10MB + 支持 Range → 分段，文件完整（大小 == API size）
- [x] > 10MB + 不支持 Range → 回退单连接
- [x] DownloadSegments=1 → 单连接
- [x] 下载中点取消 → 分段：保留部分文件与进度文件（可续传）；单连接：文件清理，正常退出
- [ ] 下载中断网 → 重试后成功或报错
- [x] totalSize 不能被 N 整除 → 最后一段含余数，文件完整
- [x] 代理模式下分段下载正常（socks5 / http 均验证）
- [x] 日志记录分段数、每段范围、耗时
- [x] 大小未知（release notes 链接）→ HEAD 补 Content-Length 后分段
- [x] 下载期间窗口保持响应（HEAD 探测 + 下载循环均泵送消息）

## 断点续传 — 实现文档

### 目标

分段下载中断后不从头重下：同一进程内的重试从断点继续；取消、失败、崩溃、重启后，下次运行直接恢复未完成的下载，不再重新检查仓库。

### 约束

- 分段下载与单连接下载都支持续传（单连接见下文"单连接断点续传"）。
- 不引入新依赖，进度文件用 INI 格式（AutoIt 原生 IniWrite/IniRead）。
- 进度文件与目标文件同目录（安装目录），后缀 `.gitupdater`。
- 恢复前必须校验，任何一项不符即回退全新下载，绝不拼出损坏文件。

### 改动范围

| 文件 | 改动 |
|------|------|
| `include/net.au3` | 新增进度文件读写/查找/删除、更新说明编解码；`NetDownloadSegmented()` 增加 `$resume` 参数；传输循环定期保存进度 |
| `include/download.au3` | 重试循环支持续传；取消/失败时保留部分文件；跨进程恢复检测；"恢复下载中..."提示 |
| `GitUpdater.au3` | `Main()` 启动时扫描安装目录，发现可恢复的下载则跳过检查直接续传 |
| `include/lang.au3` | 新增 `$g_tResumingLabel`（"恢复下载中..." / "Resuming download..."） |

### 新增配置

无新配置项。续传随分段下载自动启用（`DownloadSegments > 1` 且探测通过）。

### 核心设计

#### 原理

两级续传：

1. **进程内续传（重试）**：某次尝试失败后，各段已接收字节保留在 `$g_netSegProgress`，部分文件保留；下一次重试不删文件，每段 Range 从断点继续。
2. **跨进程续传（重启/崩溃）**：各段进度持久化到目标文件旁的进度文件 `<文件名>.gitupdater`；下次启动时 `Main()` 扫描安装目录，目标文件与进度文件都完好则直接恢复下载，跳过仓库检查。

#### 关键决策

1. **进度按段记录，不按文件整体记录。** 各段独立写入同一预分配文件的不同偏移，只有按段记录才能精确恢复每段的续传起点；整体计数无法区分哪段缺哪段。
2. **进度文件与目标文件同目录、后缀 `.gitupdater`。** 启动时按通配符扫描即可发现所有未完成任务；后缀不与任何正常文件名冲突。
3. **进度文件同时携带显示元数据（tag、更新说明、有效版本）。** 恢复时无需重新请求仓库 API，状态窗口能立即显示版本和更新说明。
4. **传输循环内每 5 秒定期保存。** 硬崩溃（断电、强杀进程）不会走到失败/取消路径，只有定期保存才能覆盖这种场景；5 秒一次的 INI 写入开销可忽略。
5. **恢复前多重校验，任何一项不符即回退全新下载。** 段数与当前配置不一致、进度值越界、目标文件缺失或大小不符，都视为进度文件过期/损坏，删除进度文件重新开始。宁可重下，不可拼出损坏文件。
6. **取消/失败保留部分文件，下载成功才删除进度文件。** 分段下载取消后不再清理部分文件（单连接仍清理），留给下次运行恢复。
7. **更新说明编码后存入 INI。** 更新说明是多行 markdown，INI 值只能单行：反斜杠加倍、换行转 `\n` / `\r` 转义，读取时解码还原。

### 技术要点

#### 1. 进度文件格式

`<目标文件>.gitupdater`，`[Progress]` 节：

```ini
[Progress]
Url=...              ; 下载地址
Size=...             ; 文件总大小（字节）
Segments=...         ; 分段数
Tag=...              ; 版本标签（显示用）
ReleaseBody=...      ; 更新说明（编码后单行）
EffectiveVersion=... ; 有效版本
Seg0=...             ; 各段已接收字节（Seg0..SegN-1）
```

保存时先删除旧文件再写入，避免残留键。

#### 2. 进度保存与读取

- `_NetSegProgressSave($file, $url, $totalSize, $segments, $quiet)`：把 `$g_segReceived` 和元数据写入进度文件；`$quiet` 抑制日志（定期保存用）。
- `_NetSegProgressRead($pf, $totalSize, $segments)`：读入 `$g_netSegProgress` 和 `$g_netSegResume*`；校验段数（须等于当前 `$g_downloadSegments`）和进度值范围（0..totalSize），不符返回 False 并清空。
- `_NetSegProgressFind($dir)`：扫描 `$dir\*.gitupdater`，目标文件存在且大小等于记录值、进度有效 → 返回目标文件路径；否则删除该过期进度文件继续扫描。
- `_NetSegProgressDelete($file)`：下载成功后删除进度文件。

#### 3. 更新说明编解码

`_NetSegEncodeNotes` / `_NetSegDecodeNotes`：反斜杠 → `\\`，CRLF/LF → `\n`，CR → `\r`；解码按转义序列还原，未知转义原样保留（`\x` → `\x`）。

#### 4. NetDownloadSegmented 的 $resume 参数

签名变为 `NetDownloadSegmented($url, $file, $totalSize, $segments, $callback, $resume = False)`。

`$resume = True` 时：

- 文件已存在且大小等于 `$totalSize`（此前尝试预分配），不再预分配；用 `CreateFileW`（GENERIC_WRITE、读写共享、OPEN_EXISTING）打开现有文件占用预分配句柄槽位，清理阶段统一关闭。
- 每段 Range 起点 = `segStart + 该段已接收字节`；已完成的段（起点 > 段尾）跳过，不创建 handle。
- 段上下文写入偏移从续传点开始；已接收计数从磁盘已有字节开始，进度汇总保持正确。
- 校验失败（文件缺失/大小不符/进度数组无效）→ 记日志，回退 `$resume = False` 全新下载。

#### 5. 传输循环定期保存

循环内 `TimerDiff >= 5000` 时调 `_NetSegProgressSave(..., True)`，覆盖硬崩溃场景。

#### 6. 失败/取消/成功后的进度处理

- **取消**：进度存入 `$g_netSegProgress` 并写进度文件，返回 SetError(9)。
- **失败**：同上，返回 SetError(2)。
- **成功**：清空 `$g_netSegProgress`，删除进度文件。

#### 7. download.au3 重试续传

- 尝试失败后判定 `$segResume`：分段模式 且 部分文件存在且大小等于 `$remoteSize` 且 `$g_netSegProgress` 有效 → 下次尝试续传。
- `$segResume` 时不删除部分文件、进度标签不清零（避免闪回 0 %）。
- 取消或最终失败且为分段模式 → 保留部分文件和进度文件（日志 "Keeping the partial file for a later resume"），不再调 `CleanUpDownload`。

#### 8. 跨进程恢复（Main 启动扫描）

`Main()` 在配置检查之后、显示检查窗口之前：

1. `_NetSegProgressFind($g_installPath)` 扫描安装目录。
2. 找到 → 置 `$g_netSegDirectResume = True`，从 `$g_netSegResume*` 还原 URL、大小、tag、更新说明、有效版本；资源名从目标文件路径截取（供压缩包识别）；直接调 `DownloadAsset`，**跳过仓库检查和确认窗口**。
3. `DownloadAsset` 内：目标文件存在且大小匹配、`$g_netSegProgress` 段数匹配 → `$segResume = True`，完成标签先显示"恢复下载中..."，直到首次进度回调报告真实百分比。
4. 未找到 → 走原有检查流程。

#### 9. 元数据传递

`DownloadAsset` 把 `$tag` / `$releaseBody` 存入 `$g_netSegMetaTag` / `$g_netSegMetaBody`；`Main()` 存入 `$g_netSegMetaVersion`。`_NetSegProgressSave` 写入进度文件，恢复时经 `$g_netSegResume*` 还原。

### 测试清单

- [x] 分段下载中途失败 → 重试从断点继续，不从头下载
- [x] 分段下载中途取消 → 保留部分文件和进度文件，退出
- [x] 取消后再次运行 → 直接恢复下载（跳过仓库检查），显示"恢复下载中..."
- [x] 崩溃（任务管理器结束进程）后再次运行 → 从最近一次定期保存点恢复
- [x] 恢复后文件完整（大小 == 远端大小），解压安装正常
- [x] 进度文件段数与当前 DownloadSegments 配置不符 → 忽略进度文件，全新下载
- [x] 目标文件被手动删除/截断 → 忽略进度文件，全新下载
- [x] 过期进度文件（目标文件不存在）→ 扫描时自动删除
- [x] 下载成功 → 进度文件删除
- [x] 单连接下载失败 → 保留部分文件，重试从断点继续
- [x] 恢复后更新说明、版本号显示正确（编码/解码往返）

## 单连接断点续传 — 实现文档

### 目标

小于 `SegmentThreshold` 的文件（或服务器不支持 Range 时的回退）走单连接下载。此前单连接下载没有任何续传：暂停、失败、取消后部分文件被截断或清理，下次从头下载。本节让单连接下载也支持断点续传。

### 核心设计

#### 原理

单连接续传不需要进度文件：**已下载字节数就是目标文件的当前大小**。重试或下次运行时，以文件当前大小为断点，curl 设置 `CURLOPT_RANGE = "N-"`（发 `Range: bytes=N-`，与分段下载相同的方式），服务器返回 206 时从断点追加写入。

与分段下载的两级续传对应：

1. **进程内续传（重试/换加速节点）**：某次尝试失败后部分文件保留，下一次尝试以文件当前大小续传。
2. **跨进程续传（重启）**：单连接没有进度文件，`_NetSegProgressFind` 扫不到，重启后仍走检查流程；检查完成进入下载窗口时，发现目标文件已有部分数据（且小于远端总大小）即从断点继续。

#### 关键决策

1. **不引入进度文件。** 单连接是顺序写，文件当前大小就是精确断点，进度文件是冗余的；也避免了"仅凭部分文件跳过检查"带来的文件与仓库不匹配风险。
2. **服务器不支持 Range 时自动回退。** 续传请求收到 200（而非 206）说明服务器忽略了 Range、把整个文件重发了一遍，此时文件已被写坏（旧部分 + 完整副本），截断文件后从头重下，日志记 WARN。
3. **进度计数加续传偏移。** curl 的 `dlnow` 只计本次尝试的字节，进度回调统一加 `$g_curlResumeOffset`，百分比跨续传连续（与分段下载"received 从磁盘已有字节起算"一致）。
4. **加速节点切换保留续传状态。** `_AccelCanResume` 对单连接改为"文件存在且 0 < 大小 < 总大小"即返回 True，换节点/回退直连时带着断点继续，不再每个节点都从头下。
5. **全部尝试失败后保留部分文件。** 与分段下载行为一致（此前单连接失败会 `CleanUpDownload(True)` 删除）。

### 技术要点

#### 1. net.au3

- `_NetCreateFile($path, $append = False)`：`$append = True` 用 `OPEN_EXISTING`（disposition=3）打开已有部分文件，不截断；默认 `CREATE_ALWAYS` 不变。
- `_NetTransfer($url, $headers, $file, $callback = '', $fallbackTotal = 0, $resumeFrom = 0)`：
  - `$resumeFrom > 0` 时先校验部分文件存在且大小恰好等于 `$resumeFrom`，不符则记 WARN 从头下载；
  - 以追加模式打开文件后，用 `SetFilePointerEx`（FILE_END）把文件指针移到末尾——写入回调 `_NetCurlWrite` 从指针当前位置顺序写，CreateFile 默认指针在 0，不移位会从文件头覆盖；
  - 设置 `CURLOPT_RANGE = "$resumeFrom-"`（显式开放 Range 头，与分段下载已验证的方式一致；不用 `CURLOPT_RESUME_FROM_LARGE`），`$g_curlResumeOffset = $resumeFrom`；
  - 进度回调 `_NetCurlProgress` 上报 `$g_curlResumeOffset + $dlnow`；续传时总大小用 `$fallbackTotal`（curl 的 `dltotal` 在 206 响应下只是剩余字节数）；
  - 传输结束：续传请求收到 200 → 截断文件、递归调用自身从头重下（`$resumeFrom = 0`）；
  - 清理阶段重置 `$g_curlResumeOffset = 0`。
- `NetDownload` 增加 `$resumeFrom` 参数透传。`NetGet` 等现有调用不受影响（默认 0）。

#### 2. accel.au3

- `_AccelCanResume($file, $size, $segments)`：分段（`$segments > 1`）逻辑不变（文件等于预分配全尺寸 + `$g_netSegProgress` 有效）；单连接（`$segments <= 1`）改为 `0 < FileGetSize($file) < $size` 即返回 True。
- `_AccelRunDownload`：单连接且 `$resume = True` 时，`$resumeFrom = FileGetSize($file)` 传给 `NetDownload`。

#### 3. download.au3

- `_DlRunDownload` 跨进程恢复检查：分段逻辑不变；新增单连接分支——目标文件存在且 `0 < 大小 < $remoteSize` 时置 `$segResume = True`（日志 "Resuming single-connection download: N of M bytes already downloaded"）。"之前的下载无法断点续传"提示框只在真的不能续时出现。
- 重试循环：失败后 `_AccelCanResume` 传入本次尝试实际使用的分段数（单连接为 1，而非配置的 `$g_downloadSegments`）。
- 全部尝试失败：单连接也保留部分文件（日志 "Keeping the partial file for a later resume"），不再 `CleanUpDownload(True)`。

### 测试清单

- [ ] 单连接下载中途暂停 → 点开始从断点继续，百分比连续
- [ ] 单连接下载中途关窗口 → 重走检查流程后从断点继续
- [ ] 加速节点失败 → 换节点/直连带着断点继续
- [ ] 服务器不支持 Range（返回 200）→ 截断重下，日志有 WARN
- [ ] 部分文件 ≥ 远端总大小（远端文件变小）→ 丢弃重下
- [ ] 单连接下载完成 → 文件完整（大小 == 远端大小）
- [ ] 分段下载续传不受影响（回归）
