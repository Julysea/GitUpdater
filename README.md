# GitUpdater

GitUpdater 是一个受 [DCUpdater](../dcupdater) 启发的 Windows Releases 更新器，支持 GitHub、Gitea/Forgejo（含 Codeberg、自建实例）和 GitLab。

它从发布站点的 **Releases** 读取最新一条发布，下载用户指定的发布资源，按需解压到 `GitUpdater.exe` 所在目录，显示下载进度、更新说明和完成状态。发布站点按填写的网址自动识别，也可以直接粘贴 Releases 页面地址。

**GitUpdater 只负责更新，不负责启动软件。** 更新完成后不会自动启动目标程序。

## 特点

* 不内置任何仓库规则
* 设置窗口的仓库和资源文件默认都为空，只在输入框上方显示示例提示
* 用户自己填写仓库地址（GitHub / Gitea / GitLab）和资源文件名
* 支持 `[$ver]` / `[$tag]` 版本占位符，适合资源名带版本号的仓库
* 读取 Releases 列表第一条，和发布页面上的 Releases 顺序一致
* Release 没有附带资源、只在更新说明里给出下载链接时，自动使用说明中的链接
* 只比较最新 tag 字符串：相同就跳过，不同就更新；不做 rc/beta 语义版本比较
* 先显示窗口再检查：窗口立即出现，配置检查和更新检查在窗口内进行，状态文字（正在检查配置 / 安装目录 / 最新版本…）和最终结果都显示在这个窗口里
* 显示的网络地址可点击（检查窗口的仓库地址和错误详情中的链接），点击后在默认浏览器中打开；`仓库：` 等前缀文字不参与点击；更新说明中的链接为纯文本，不可点击
* 需要更新和已是最新版本时使用的是同一个检查窗口：需要更新时显示仓库、当前版本、可用版本和更新内容；不需要更新时在同一窗口显示"当前已是最新版本"、最新版本，并把"是/否"换成"关闭"，同时提供"重置更新"按钮：删除最近一次的更新记录（`LastUpdatedVersion` 等）并重新检查，可重新下载最新版本
* 检查失败时在同一窗口显示原因，可点"重试"重新检查，或点"修改配置"调整设置
* 检查最多持续 10 秒：超时会在窗口中显示超时原因，可重试；检查过程中点"关闭"或窗口右上角的叉可立即中断并退出
* 设置窗口只有"确定"和"取消"两个按钮：点"确定"保存并返回上一层，点"取消"或关闭窗口不保存并返回上一层；首次运行和 `--settings` 下，两者都直接退出程序
* 下载进度、失败自动重试、更新说明
* 分段并行下载：大文件（默认超过 10 MB）自动分成多段（默认 4 段）并行下载，速度更快；服务器不支持 Range 或文件较小时自动用单连接
* 断点续传：下载中断（取消、失败、崩溃、重启）后自动从断点继续；重试不从头下载。分段下载用进度文件记录进度，下次启动直接恢复未完成的下载，无需重新检查仓库；单连接下载（小文件）在检查流程完成后自动从断点继续
* 确认窗口显示更新内容，只有点"是"才开始更新
* 点"否"或关闭窗口不会更新
* 更新完成后显示"更新完成"，等待用户点击"关闭"才退出；也可点击"打开文件夹"在资源管理器中查看软件目录
* 设置窗口可勾选"下载完成后自动更新"（默认勾选）：取消勾选后，下载完成时窗口显示提示和"更新"按钮，点"更新"才安装；直接关闭窗口则保留下载的文件
* 不自动启动被更新的软件
* 安装目录固定为 `GitUpdater.exe` 所在目录
* 进程检查使用仓库名 + `.exe`（例如 `dcupdater.exe`）
* 匿名访问 GitHub，不需要 Token
* 代理支持：默认跟随 Windows/IE 系统代理，也可在设置窗口勾选“使用自定义代理”填写地址；按地址头自动识别协议（`http://`、`https://`、`socks5://`、`socks5h://`），例如 `http://127.0.0.1:7890`、`socks5://127.0.0.1:1080`
* 加速下载：可勾选“使用内置加速代理处理下载链接”，并在下拉框中选择 1 个内置的 GitHub 下载加速代理（gh-proxy.com 提供的 4 个节点）改写 GitHub 下载链接，加快下载速度，失败时回退直连；也可勾选“自定义加速代理”填写自己的地址。两个选项相互独立：只勾内置用下拉框选中的那个，只勾自定义只用自定义的，都勾则自定义的优先。与上面的代理互不冲突，可同时生效；仅加速 GitHub 下载
* 网络层使用内嵌的 libcurl（随 exe 打包，运行时释放到临时目录），无需安装 curl 或任何第三方组件；下载进度按实际字节精确显示，并显示实时下载速度（如 `45 %  ·  3.2 MB/s`）
* 自动解压常用压缩包（zip / 7z / rar / tar / tar.gz / tar.bz2 / tar.xz）；其他格式只下载，不处理
* 可选解压 exe 安装包（NSIS、Inno Setup、MSI、SFX 等）：用 7-Zip 探测并解压，内嵌压缩包自动释放；7-Zip 已内置在 exe 中，无需安装
* 中文/英文内置，不需要外部翻译文件
* 设置窗口带“帮助”按钮，用默认浏览器打开帮助页；中英文帮助页编译时内嵌在 exe 内，按系统界面语言自动选择，首次使用时释放到临时目录，不额外产生文件（exe 旁放 `help_zh.html` / `help_en.html` 可覆盖内置版本）
* 日志文件
* 自定义图标

## 目录结构

```
GitUpdater/
  README.md
  README_EN.md
  build.ps1                 ; 构建脚本（清理 build/、编译、输出 GitUpdater.exe）
  gitupdater.ico            ; Application icon
  docs/                     ; 设计与实现文档（含 tech 文档）
  trunk/win32/
    GitUpdater.au3          ; 入口脚本（全局变量、Main）
    include/                ; 按功能拆分的模块
      lang.au3              ; 语言检测与翻译
      log.au3               ; 日志、错误提示、退出
      helpers.au3           ; 路径/目录/进程辅助函数
      config.au3            ; 配置读写（gitupdater.ini）
      net.au3               ; 网络层（libcurl：Release API 请求与资源下载、代理、分段下载与断点续传）
      accel.au3             ; 加速下载链接（内置 GitHub 下载加速代理、自定义加速代理）
      http.au3              ; HTTP 客户端封装（请求头、日志）
      json.au3              ; JSON 读取
      gitsource.au3         ; 仓库地址解析、平台识别与 Release 信息
      assets.au3            ; 资源文件名匹配
      download.au3          ; 下载与进度窗口
      archive.au3           ; 解压与文件安装（含 exe 安装包探测解压、内置 7-Zip）
      ui.au3                ; 设置/确认/状态窗口
    lib/                    ; 内嵌的第三方组件（编译时打包进 exe，运行时释放到 %TEMP%）
      libcurl-x64.dll       ; 网络层（libcurl）
      LICENSE-curl.txt
      7zip/                 ; 内置 7-Zip（exe 安装包探测解压用，首次使用时释放）
        7z.exe
        7z.dll
        LICENSE-7zip.txt
    help_zh.html            ; 中文帮助页源码，编译时内嵌进 exe（显示时释放到 %TEMP%）
    help_en.html            ; 英文帮助页源码，编译时内嵌进 exe（按系统界面语言选择）
    gitupdater.ini.example  ; Configuration example
```

## 快速开始

1. 编译 `trunk/win32/GitUpdater.au3`，得到 `GitUpdater.exe`。
2. 把 `GitUpdater.exe` 放到要更新的程序目录，例如：
   * DCUpdater：`D:\Apps\dcupdater\`
   * 其他程序：该程序的安装目录
3. 运行 `GitUpdater.exe`。第一次运行会显示设置窗口。
4. 填写 **仓库地址** 和 **资源文件**。输入框上方有示例提示。
5. 点"确定"保存后，会立即显示检查窗口（先出窗口，再检查配置和更新）。检查过程中窗口显示当前步骤，检查完成后在同一窗口显示结果：发现新版本时显示当前版本、可用版本和更新内容；已是最新时显示提示和"关闭"按钮。（从提示窗口点"修改配置"进入设置时，点"取消"会回到原来的窗口，不会退出程序。）
6. 点"是"开始下载，点"否"或关闭窗口则直接退出，不会更新。检查失败时窗口显示原因，可点"重试"重新检查，或点"修改配置"调整设置。
7. 更新完成后窗口显示"更新完成"，点"关闭"退出。
8. GitUpdater 不会启动目标程序，需要你自己启动。

> 更新前请关闭目标目录里的目标程序。GitUpdater 会根据仓库名推导进程名并检查。

## 示例配置

### DCUpdater

```text
仓库地址:
https://github.com/doublecmd/dcupdater

资源文件:
dcupdater.zip
```

### 资源名带版本号

如果发布的文件名带版本号（例如 `dcupdater-1.5-win64.zip`），用 `[$ver]` 占位符：

```text
仓库地址:
https://github.com/doublecmd/dcupdater

资源文件:
dcupdater-[$ver]-win64.zip
```

程序会读取最新 tag，例如 `v1.5`，把 `[$ver]` 替换成不带开头 `v` 的版本号：

```text
dcupdater-1.5-win64.zip
```

`[$tag]` 则保留完整标签（`v1.5`），适合文件名里带 `v` 的发布包。

## 编译

需要安装 [AutoIt v3](https://www.autoitscript.com/site/autoit/)（建议同时安装 SciTE / AutoIt3Wrapper）：

* 右键 `trunk/win32/GitUpdater.au3` → **Compile (x64)**
* 或者使用命令行：

```bat
"C:\Program Files (x86)\AutoIt3\SciTE\AutoIt3Wrapper\AutoIt3Wrapper.exe" /in "trunk\win32\GitUpdater.au3" /out "GitUpdater.exe"
```

生成的 `GitUpdater.exe` 默认输出到源码目录。

> 源码包含中文，必须保存为 **UTF-8 with BOM**。

## 配置

配置文件为 `GitUpdater.exe` 同目录下的 `gitupdater.ini`，第一次运行设置窗口后自动生成。
也可以在启动时加 `--settings` 重新打开设置窗口；点"确定"保存后退出，点"取消"不保存并退出。

### `[General]`

| 键 | 默认值 | 说明 |
| --- | --- | --- |
| `AutoUpdate` | `yes` | `yes`：下载完成后立即解压安装；`no`：下载完成后窗口显示提示和"更新"按钮，点"更新"才安装，直接关闭窗口则保留下载的文件 |

### `[Internet]`

| 键 | 默认值 | 说明 |
| --- | --- | --- |
| `SoftwareUrl` | 空 | **必填**，软件仓库地址（GitHub / Gitea / GitLab，可含 `/releases` 后缀） |
| `AssetFile` | 空 | **必填**，发布资源文件名；支持 `[$ver]` / `[$tag]` 占位符 |
| `UserAgent` | `GitUpdater/1.0` | 发布站点 API 请求的 User-Agent |
| `DownloadRetries` | `2` | 下载失败后的重试次数（总尝试次数 = 重试次数 + 1） |
| `DownloadSegments` | `4` | 分段并行下载的分段数；`1` = 禁用分段（单连接下载） |
| `SegmentThreshold` | `10485760` | 小于此字节数（默认 10 MB）的文件不分段，始终单连接下载 |
| `ProxyMode` | `system` | `system` 跟随 Windows/IE 代理设置；`manual` 使用 `ProxyServer`；`none` 直连。设置窗口的复选框对应 `manual` / `system` |
| `ProxyServer` | 空 | 手动代理地址，按协议头自动识别：`http://127.0.0.1:7890`、`socks5://127.0.0.1:1080`、`socks5h://127.0.0.1:1080`；省略协议时按 HTTP 处理 |
| `ProxyBypass` | 空 | 不走代理的地址，用 `;` 或 `,` 分隔（如 `localhost,127.0.0.1,*.local`）；一般留空 |
| `AccelEnabled` | `no` | `yes`：用内置加速代理改写 GitHub 下载链接（加快下载速度）；`no`：直接下载。设置窗口的“使用内置加速代理”复选框 |
| `AccelSelected` | `https://gh-proxy.org/` | 勾选 `AccelEnabled` 时使用的内置加速代理，必须是 4 个内置地址之一（设置窗口下拉框选择）；其他值回退到默认地址 |
| `AccelCustom` | 空 | 自定义加速代理地址（格式同内置的，如 `https://gh.example.com/`）；勾选“自定义加速代理”（`AccelCustomEnabled=yes`）时使用 |
| `AccelCustomEnabled` | `no` | `yes`：使用自定义加速代理（与 `AccelEnabled` 相互独立；两者都勾选时自定义的优先尝试）；`no`：不使用自定义的 |

#### 代理原理

所有网络请求（Release API 请求和资源下载）都由内嵌的 libcurl 完成，只有一个代理入口，不存在两套逻辑：

* 不勾选「使用自定义代理」→ `ProxyMode=system`：读取注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings` 的 `ProxyEnable` / `ProxyServer` / `ProxyOverride`（即 Windows/IE 里设置的代理，Clash、v2rayN 等开启系统代理后写的就是这里）。`ProxyServer` 形如 `http=..;https=..;socks=..` 时优先取 HTTP 段，只有 `socks=` 时按 `socks5h` 使用；`ProxyEnable=0` 时直连。
* 勾选 → `ProxyMode=manual`：使用 `ProxyServer`，按地址开头的协议头识别：`http://`、`https://`、`socks5://`、`socks5h://`；不写协议时按 HTTP 处理。
* `socks5://` 由本机解析域名后把 IP 交给代理；`socks5h://` 把域名直接交给代理解析，可避开本机 DNS 污染。
* 不支持 PAC 自动配置脚本（`AutoConfigURL`）：日志记一行提示后直连；不支持需要用户名密码的 SOCKS5 代理。
* 请求失败会自动重试：Release API 最多 3 次（仅传输层错误），资源下载按 `DownloadRetries`。

#### 加速下载原理

加速下载与上面的代理是两回事，互不冲突，可以同时生效：代理决定“怎么连”，加速代理决定“下载哪个地址”。

* 勾选加速选项后，GitHub 的下载链接会被改写为 `加速代理地址 + 原始链接`，例如 `https://gh-proxy.org/https://github.com/owner/repo/releases/download/v1/file.zip`。
* “使用内置加速代理”和“自定义加速代理”是两个相互独立的选项，没有隶属关系：只勾选内置的，用下拉框中选中的那个内置加速代理；只勾选自定义的，只用自定义的；都勾选，两者都起作用，且自定义的优先尝试。
* 内置的 4 个加速代理（`gh-proxy.org`、`v4.gh-proxy.org`、`v6.gh-proxy.org`、`cdn.gh-proxy.org`）来自 [gh-proxy.com](https://gh-proxy.com/)，固定不可修改，在设置窗口的下拉框中选择其中一个使用；失败时回退到原始链接直连。
* 只加速 GitHub 的下载链接；Gitea/Forgejo/GitLab 的下载不受影响，仍直接下载。
* Release API 请求（检查更新）不走加速代理，仍按上面的代理设置访问。
* 加速代理只改写下载链接，连接本身仍走上面配置的代理（系统代理或自定义代理），所以两者可以同时生效。

### `[Extract]`

| 键 | 默认值 | 说明 |
| --- | --- | --- |
| `StripRootFolder` | `yes` | 如果压缩包只有一个顶层文件夹，自动把里面的内容移到安装目录 |
| `DeleteDownloadedFiles` | `yes` | 压缩包解压成功后删除下载文件；只下载模式会保留文件 |
| `ExtractMode` | `none` | 提取方式：`none` = 直接全部解压（exe 只下载）；`archive` = 按 `BinPath` 提取压缩包内指定路径；`exe` = 探测并解压 exe 安装包，按 `ExeInnerName` 提取内嵌包。对应设置窗口的勾选框 + 下拉框 + 输入框 |
| `BinPath` | 空 | `ExtractMode=archive` 时生效：压缩包内要提取的路径（相对于压缩包根目录）。留空表示提取全部内容；填 `BIN` 表示只提取 `BIN` 目录下的内容；填 `foo/bar` 表示提取 `foo/bar` 路径下的内容。分隔符可用 `/` 或 `\`，首尾的斜杠会被忽略（`foo\bar\` 等同于 `foo/bar`） |
| `ExeInnerName` | `app-64.7z` | `ExtractMode=exe` 时生效：exe 内嵌包文件名或通配符（如 `app-64.7z`、`*.nupkg`）。留空 = 自动扫描所有已知压缩包类型（`.7z`、`.zip`、`.nupkg`、`.msi`、`.cab` 等） |
| `ExtractExe` | `no` | 旧版键，保留兼容。`ExtractMode` 存在时以 `ExtractMode` 为准 |

### `[Meta]`

| 键 | 默认值 | 说明 |
| --- | --- | --- |
| `ConfigVersion` | `1` | 配置版本 |

### 运行时写入的状态

* `LastUpdatedVersion`：最后一次更新的 tag，例如 `v0.24.0-rc.1`
* `LastUpdatedRepo`：`LastUpdatedVersion` 所属的仓库名
* `LastReleaseUrl`：最后一次更新的 Release 页面

### 已移除的旧配置

以下配置现在会被忽略：

* `InstallDir`：安装目录固定为 `@ScriptDir`
* `PostExecution`：GitUpdater 不再启动软件
* `ProcessName`：改为根据仓库名推导
* `ExtractCommand`：改为按压缩包格式自动解压
* `ReleaseTag`：固定读取 Releases 第一条
* `AssetPattern`：改为 `AssetFile`，支持 `[$ver]` / `[$tag]`
* `ApiToken`：匿名访问 GitHub
* `TranslationFile`：中英文已内置
* `LogFile`：日志固定写到 exe 同目录的 `gitupdater.log`
* `SupressInetRead`：错误提示不再支持静默（致命错误始终弹窗）

### 新增配置

* `DownloadRetries`：下载失败后的重试次数，默认 `2`
* `DownloadSegments` / `SegmentThreshold`：分段并行下载的分段数与分段大小阈值，默认 `4` / `10485760`
* `AccelEnabled` / `AccelSelected` / `AccelCustom` / `AccelCustomEnabled`：加速下载（内置加速代理下拉框选择 + 自定义加速代理）
* `ExtractMode` / `ExeInnerName`：提取方式（全部解压 / 按 `BinPath` 提取 / 探测解压 exe 安装包）与 exe 内嵌包名

## 资源文件占位符

`AssetFile` 是资源文件名，不是正则表达式，也不是通配符。

支持两个占位符：

| 占位符 | 含义 | 示例 |
| --- | --- | --- |
| `[$ver]` | 最新 tag 去掉开头的 `v` | `v0.24.0-rc.1` → `0.24.0-rc.1` |
| `[$tag]` | 完整最新 tag | `v0.24.0-rc.1` → `v0.24.0-rc.1` |

示例：

```ini
; 固定文件名
AssetFile=dcupdater.zip

; 文件名带版本号
AssetFile=dcupdater-[$ver]-win64.zip

; 资源名包含完整 tag
AssetFile=myapp-[$tag].zip
```

* 文件名不区分大小写。
* 必须和 Release 里的资源文件名完全一致（占位符替换后）。
* 不填写或填写后没有匹配项时，会显示可用资源列表，可在列表中选中一个文件直接下载；如果找到最接近的文件名，会弹窗显示最接近的文件和相似度，默认下载最接近的文件，勾选"下载我在列表中选择的内容"可改为下载列表中选中的文件。
* 资源确认窗口可以点"修改配置"回去修改文件名：点"确定"保存后重新检查，点"取消"返回该窗口。
* 不做自动选择，不内置任何仓库规则。
* **注意**：`[$ver]` 替换后**不包含**开头的 `v`。如果实际资源文件名中包含 `v`（例如 `TriliumNotes-v0.107.0-windows-x64.zip`），需要写成 `TriliumNotes-v[$ver]-windows-x64.zip`，否则会解析为 `TriliumNotes-0.107.0-windows-x64.zip` 导致匹配失败。

## 解压与下载策略

GitUpdater 根据资源文件扩展名自动处理，不需要配置解压命令：

| 格式 | 处理方式 |
| --- | --- |
| `.zip` | PowerShell 自动解压 |
| `.7z` / `.rar` | 使用 7-Zip 解压（需要安装 7-Zip） |
| `.tar` / `.tar.gz` / `.tgz` | 使用 Windows 自带 tar 解压 |
| `.tar.bz2` / `.tbz2` / `.tbz` | 使用 Windows 自带 tar 解压 |
| `.tar.xz` / `.txz` | 使用 Windows 自带 tar 解压 |
| `.exe`（需启用 `ExtractMode=exe`） | 探测并解压安装包（NSIS、Inno Setup、MSI、SFX 等），内嵌压缩包自动释放 |
| 其他格式 | **只下载**，不解压、不运行 |

* 7z/rar 会优先查找系统安装的 7-Zip；找不到时尝试用 Windows tar，仍失败则提示错误。
* exe 探测解压使用内置的 7-Zip（无需安装），首次使用时释放到 `%TEMP%\GitUpdater_7zip\`。
* 只下载模式会保留下载的文件，即使 `DeleteDownloadedFiles=yes`。
* 只有压缩包解压成功后，才会根据 `DeleteDownloadedFiles` 决定是否删除。
* `setup.exe`、`.msi` 等安装程序不会被自动运行。

## 版本判断

GitUpdater **不解析版本号**，只比较最新 tag 字符串：

* 上次记录是 `v0.24.0-rc.1`，最新也是 `v0.24.0-rc.1` → 跳过，同一个窗口显示"当前已是最新版本"，可点击"修改配置"或"关闭"
* 上次记录是 `v0.24.0-rc.1`，最新是 `v0.24.0-rc.2` → 更新
* 上次记录是 `v0.24.0-rc.1`，最新是 `v0.24.0` → 更新

"最新版本"记录同时绑定仓库名：如果之后把 `SoftwareUrl` 改成别的仓库，即使 tag 相同也会重新检查，不会误判为已是最新。

使用 `--force` 可以忽略相同 tag，强制重新下载。

## 命令行参数

| 参数 | 说明 |
| --- | --- |
| `--settings` | 打开设置窗口；点"确定"保存后退出，点"取消"不保存并退出 |
| `--force` | 跳过确认等待和相同 tag 判断，直接更新（检查窗口仍会显示检查进度） |

例如：

```bat
GitUpdater.exe --settings
GitUpdater.exe --force
```

## 工作流程

1. 读取 `gitupdater.ini`。
2. 如果仓库或资源文件为空（首次运行），显示设置窗口：点"确定"保存后继续，点"取消"或关闭则退出。`--settings` 下点"确定"保存后直接退出，不做检查。
3. 扫描安装目录中是否有上次中断的下载（进度文件 `*.gitupdater`）：有且目标文件完好 → 跳过检查，直接显示下载窗口从断点恢复（窗口显示"恢复下载中..."）；没有 → 继续下面的检查流程。
4. 先显示检查窗口，再在窗口内依次检查（状态栏显示当前步骤）：
   * 校验配置：仓库地址有效、资源文件名非空
   * 安装目录固定为 `GitUpdater.exe` 所在目录，检查写权限
   * 根据仓库名推导进程名（例如 `dcupdater` → `dcupdater.exe`），检查目标程序是否在运行、目标文件是否只读
   * 任何一步失败都在同一窗口显示原因，可点"重试"重新检查，或点"修改配置"调整设置
   * 检查最多持续 10 秒，超时会显示超时原因；检查过程中点"关闭"或窗口右上角的叉可立即中断并退出
5. 按网址识别发布平台，调用对应 API：
   * GitHub：`GET https://api.github.com/repos/{owner}/{repo}/releases?per_page=2`
   * Gitea/Forgejo：`GET {站点}/api/v1/repos/{owner}/{repo}/releases?limit=2`
   * GitLab：`GET {站点}/api/v4/projects/{group%2Frepo}/releases?per_page=2`
   * 按 Releases 列表顺序（最新在前）取第一个有可下载资源的 Release；最新的 Release 没有资源时跳过并顺延，检查窗口会提示跳过了哪些
6. 读取 `tag_name`、更新说明（`body`，GitLab 为 `description`）和 `assets`；没有附件时改用更新说明里的下载链接。列表中所有 Release 都没有资源时，错误详情会列出已检查的每个 Release（名称、预发布标记、发布日期、链接）。
7. 替换 `[$ver]` / `[$tag]`，按完整文件名匹配资源。
8. 比较最新 tag 与 `LastUpdatedVersion`（并校验 `LastUpdatedRepo` 是否仍是当前仓库）：
   * 相同且没有 `--force` → 检查窗口显示"当前已是最新版本"（与有更新时是同一个窗口，按钮变为"修改配置"、"重置更新"和"关闭"）：
       * 点"修改配置" → 打开设置窗口：点"确定"保存后重新显示检查窗口并重新检查，点"取消"返回检查窗口
      * 点"重置更新" → 删除最近一次的更新记录（`LastUpdatedVersion`、`LastUpdatedRepo`、`LastReleaseUrl`、`LastReleaseId`、`LastReleasePublishedAt`），重新显示检查窗口并重新检查；此时按"发现新版本"处理，点"是"重新下载
       * 点"关闭" → 退出
   * 相同且有 `--force` → 继续更新
   * 不同 → 继续
9. 如果需要更新，在同一个检查窗口显示确认信息：
   * 展示仓库、当前版本、可用版本、更新内容
   * 只有点"是"才继续（`--force` 下自动继续）
   * 点"否"或关闭窗口则退出，不下载
   * 点"修改配置" → 打开设置窗口：点"确定"保存后重新显示检查窗口并重新检查，点"取消"返回检查窗口
10. 显示下载进度并下载资源，失败时按 `DownloadRetries` 重试。下载失败或取消时保留已下载的部分，重试及下次运行从断点继续（分段下载还保留进度文件，下次启动无需重新检查即可直接恢复）。
11. 如果勾选了"下载完成后自动更新"（默认），继续下面的步骤；否则窗口显示提示和"更新"按钮：点"更新"继续安装，点"关闭"或关闭窗口则保留下载的文件并退出。
12. 根据扩展名和 `ExtractMode` 处理下载文件：
    * zip / 7z / rar / tar / tar.gz / tar.bz2 / tar.xz → 自动解压
    * exe（`ExtractMode=exe` 时）→ 用 7-Zip 探测，是安装包则解压；探测失败只下载
    * 其他格式 → 只下载
13. `ExtractMode=archive` 时按 `BinPath` 从压缩包中提取指定路径的内容（留空则提取全部内容）；`ExtractMode=exe` 时按 `ExeInnerName` 提取 exe 内嵌包（留空则自动扫描）。
14. 删除旧版本目录（版本号不同的目录）。
15. 写入 `LastUpdatedVersion`，按规则清理下载文件。
16. 显示"更新完成"或"下载完成"，等待用户点击"关闭"后退出。
17. **不启动被更新的软件。**

## 注意事项

* GitUpdater 不会自动启动目标程序。
* 更新前必须关闭目标目录里的目标程序，否则文件可能被占用。
* GitUpdater 更新的是**它自己所在目录**。要更新哪个目录的程序，就把 `GitUpdater.exe` 放到那个目录。
* 进程名根据仓库名推导；如果实际进程名不同，检查可能不生效，文件占用时会报错。
* 不做语义版本比较，只比较 tag 字符串。
* 非压缩包格式只下载，文件会保留。
* 7z/rar 解压需要系统安装 7-Zip；zip 和 tar 系列使用 Windows 自带工具；exe 安装包探测解压使用内置 7-Zip，无需安装。
* GitHub 未认证 API 限额约为每小时 60 次；匿名访问，不需要 Token。
* 如果安装在 `Program Files` 等受保护目录，可能需要以管理员身份运行。
* 界面语言根据 Windows 显示语言自动选择，没有外部翻译文件。
* 中文源码必须保存为 UTF-8 with BOM。
* 下载失败时自动重试，总尝试次数 = `DownloadRetries` + 1。
* 分段并行下载：大于 `SegmentThreshold`（默认 10 MB）的文件先用 HEAD 探测服务器是否支持 Range，支持则分成 `DownloadSegments` 段（默认 4 段）并行下载；不支持或文件较小时自动用单连接。
* 断点续传：所有下载都支持断点续传。单连接下载以已下载部分的大小为断点，重试或下次运行时发 Range 请求从断点继续（服务器不支持 Range 时自动从头下载）；分段下载过程中进度保存在下载文件旁的进度文件 `<文件名>.gitupdater`（每 5 秒保存一次），下载中断（取消、失败、崩溃、重启）后，下次运行自动从断点恢复，无需重新检查仓库；进度文件与目标文件不匹配时自动丢弃并重新下载；下载完成后进度文件自动删除。
* 压缩包解压成功后，根据 `DeleteDownloadedFiles` 决定是否删除下载文件。
* 只下载模式（非压缩包）始终保留下载文件。
* 网络层使用 libcurl 8.23.0（x64），编译时内嵌进 exe，首次运行时释放到 `%TEMP%\GitUpdater_libcurl_8.23.0.dll`；`exe` 同目录的 `lib\libcurl-x64.dll` 优先使用。curl 的许可证见 `trunk/win32/lib/LICENSE-curl.txt`。
* 代理：默认跟随系统代理。PAC 自动配置脚本不支持（日志会提示并直连）；SOCKS5 代理不要求用户名密码认证。
