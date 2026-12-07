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

### 12. 下载后校验

分段下载完成后，对比文件大小与 `$remoteSize`（API 值或 HEAD 的 Content-Length）。不符视为失败，走重试。

## 测试清单

- [x] < 10MB 文件 → 单连接
- [x] > 10MB + 支持 Range → 分段，文件完整（大小 == API size）
- [x] > 10MB + 不支持 Range → 回退单连接
- [x] DownloadSegments=1 → 单连接
- [x] 下载中点取消 → 文件清理，正常退出
- [ ] 下载中断网 → 重试后成功或报错
- [x] totalSize 不能被 N 整除 → 最后一段含余数，文件完整
- [x] 代理模式下分段下载正常（socks5 / http 均验证）
- [x] 日志记录分段数、每段范围、耗时
- [x] 大小未知（release notes 链接）→ HEAD 补 Content-Length 后分段
- [x] 下载期间窗口保持响应（HEAD 探测 + 下载循环均泵送消息）
