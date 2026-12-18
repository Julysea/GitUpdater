# EXE 文件解压笔记

> 整理自 2026-12-14 对话：以 `OpenChamber-2.10.0-win-x64.exe` 为例，演示如何用 7-Zip 解压 exe 文件，并总结可直接解压的 exe 类型。

---

## 一、实战：解压 OpenChamber 安装包

### 1. 环境

- 目标文件：`D:\Temp\tempTemp\OpenChamber-2.10.0-win-x64.exe`（约 167 MB）
- 工具：7-Zip 22.01（`D:\OSTools\media\FFmpegTools\7z.exe`）

### 2. 识别文件类型

```powershell
& 'D:\OSTools\media\FFmpegTools\7z.exe' l 'OpenChamber-2.10.0-win-x64.exe'
```

输出关键信息：

```
Type = Nsis
SubType = NSIS-3 Unicode
Method = Deflate
```

确认是 **NSIS-3 安装程序**，真正的程序内容藏在 `$PLUGINSDIR\app-64.7z`（约 174 MB）中。

### 3. 两层解压

**第一层：解压 NSIS 外壳**

```powershell
& 'D:\OSTools\media\FFmpegTools\7z.exe' x `
  'OpenChamber-2.10.0-win-x64.exe' `
  '-oD:\Temp\tempTemp\OpenChamber-extracted' -y
```

得到 10 个文件，包括 `$PLUGINSDIR\app-64.7z`、卸载程序等。

**第二层：解压内部的应用包**

```powershell
& 'D:\OSTools\media\FFmpegTools\7z.exe' x `
  'OpenChamber-extracted\$PLUGINSDIR\app-64.7z' `
  '-oD:\Temp\tempTemp\OpenChamber-extracted\app' -y
```

得到完整 Electron 应用：**2297 个文件，约 630 MB**。

### 4. 解压结果

```
OpenChamber-extracted\
├── $PLUGINSDIR\          # NSIS 插件与内嵌压缩包
│   └── app-64.7z         # 真正的应用包
├── $R0\                  # 卸载程序
└── app\                  # ★ 完整应用
    ├── OpenChamber.exe   # 主程序（约 250 MB）
    ├── resources\        # 应用资源（app.asar 通常在此）
    ├── locales\          # 多语言文件
    ├── *.pak / *.bin     # Chromium 运行时资源
    └── *.dll             # 运行时 DLL
```

> 💡 如需进一步查看应用源码，核心逻辑一般在 `app\resources\app.asar`，可用 `asar extract` 解开。

---

## 二、知识总结：哪些 exe 可以直接解压

判断标准不是后缀，而是**内部有没有压缩数据块**。

### 1. 安装程序类（最常见）

| 类型 | 识别特征 | 7-Zip 支持 | 说明 |
|------|---------|-----------|------|
| **NSIS** | 文件头 `EF BE AD DE Nullsoft` | ✅ 直接解 | 本次案例即此类 |
| **Inno Setup** | 内部有 ZLib/自定义块 | ✅ 直接解 | 解出 `{tmp}` 目录下的安装文件 |
| **MSI**（Windows Installer） | OLE 复合文档头 `D0 CF 11 E0` | ✅ 直接解 | 本质是 CAB 数据库，`.msi`/`.msp` 都能开 |
| **InstallShield** | exe 内嵌 `.cab` 或 `.msi` | ✅ 通常可解 | 老版本多为 CAB，新版常内嵌 MSI |
| **WiX Burn 捆绑包** | exe 内嵌多个 MSI/MSP | ✅ 可解 | 解出 `attachedContainer` 里的 MSI 再解一层 |
| **Squirrel**（Electron 常用） | `Setup.exe` + `.nupkg` | ✅ | `.nupkg` 本质就是 zip |

### 2. 自解压包（SFX）类

| 类型 | 说明 |
|------|------|
| **7-Zip SFX** | `7z.sfx`/`7zS.sfx` 打包的 exe，7-Zip 原生支持 |
| **WinRAR SFX** | 内嵌 RAR，7-Zip 可解 |
| **ZIP SFX** | 内嵌 ZIP（`PK` 头），7-Zip 可解 |
| **IExpress** | 微软自带工具，exe 内嵌 CAB |
| **CAB SFX** | 内嵌 CAB 的 exe |

### 3. "伪装成 exe 的压缩包"

很多软件发布时直接把 zip 改名成 exe（或反过来）。7-Zip 靠**文件头签名**识别，不看后缀：

- **Portable 便携版**：很多就是 zip 改名
- **`.jar` / `.apk` / `.xpi` / `.docx` / `.epub`**：全是 zip
- **`.appx`**：zip 包
- **`.nupkg`**：zip 包
- **`.tar.gz` / `.tgz`**：gzip + tar

### 4. 需要专用工具（7-Zip 解不了，但原理类似）

| 类型 | 工具 |
|------|------|
| **PyInstaller** 打包的 exe | `pyinstxtractor` |
| **.NET 单文件 exe** | `ilspycmd` / `dotnet` 解包 |
| **Vercel pkg** 打包的 Node exe | 内置机制或手动抽 |
| **AppImage**（Linux，ELF 不是 exe） | `--appimage-extract` |
| **PE 内嵌资源**（图标、版本信息等） | Resource Hacker / `restool` |

---

## 三、快速判断技巧

拿到一个 exe 不确定能不能解，先看文件头签名：

```powershell
Format-Hex -Path xxx.exe -Count 16
```

| 文件头 | 含义 |
|--------|------|
| `4D 5A`（`MZ`） | PE 可执行文件，再试 7-Zip 能否识别内部结构 |
| `EF BE AD DE` | NSIS |
| `D0 CF 11 E0` | MSI / OLE 复合文档 |
| `50 4B 03 04`（`PK`） | 就是 zip |

或者直接用 7-Zip 右键 →「7-Zip → 打开压缩包」，能列出内容就说明可解。

---

## 四、一句话总结

**NSIS、Inno Setup、MSI、InstallShield、各种 SFX、Squirrel 这些"安装器"本质都是压缩包，7-Zip 基本通吃；而 PyInstaller、.NET 单文件这类需要专用工具。**

---

## 附：本次用到的命令速查

```powershell
# 列出 exe 内部结构（判断类型）
7z l xxx.exe

# 解压第一层
7z x xxx.exe -o输出目录 -y

# 解压内嵌的 app-64.7z（第二层）
7z x 输出目录\$PLUGINSDIR\app-64.7z -o输出目录\app -y

# 查看文件头签名
Format-Hex -Path xxx.exe -Count 16

# 查看 7-Zip 支持的所有格式
7z i
```
