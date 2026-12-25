# GitUpdater

GitUpdater is a Windows Releases updater inspired by [DCUpdater](../dcupdater). It supports GitHub, Gitea/Forgejo (including Codeberg and self-hosted instances) and GitLab.

It reads the latest release from the release host, downloads the specified release asset, extracts it into the folder containing `GitUpdater.exe` as needed, and shows download progress, release notes, and completion status. The host is detected from the configured URL, so a Releases page URL can be pasted as is.

**GitUpdater only handles updates, not launching software.** It does not start the target application after updating.

## Features

* No built-in repository rules
* The settings window has empty defaults for repository and asset file, with example hints displayed above the input boxes
* Users fill in their own repository URL (GitHub / Gitea / GitLab) and asset file name
* Supports `[$ver]` / `[$tag]` version placeholders, suitable for repositories with versioned asset names
* Reads the first entry of the Releases list, matching the order shown on the Releases page
* Uses download links from the release notes when a release has no attached assets
* Compares only the latest tag string: skips if the same, updates if different; no rc/beta semantic version comparison
* The window is shown before anything is checked: the configuration check and the release lookup run while it is visible, and both the progress text (checking the configuration / install folder / latest release...) and the final result are displayed in it
* Displayed addresses are clickable (the repository URL in the check window, and links in error details) and open in the default browser; prefixes such as "Repository:" are not part of the clickable area; links inside the release notes are plain text and not clickable
* Shows "Already up to date" in the same check window when no update is needed, with a "Settings" button, a "Reset update" button and a "Close" button; "Reset update" deletes the last-update records and checks again, so the latest release can be downloaded again
* A failed check shows the reason in the same window, with a "Retry" button to check again and "Settings" to fix the configuration
* The check stops after 10 seconds at most: a timeout is shown with its reason and a Retry button; while checking, "Close" or the window's X stops the check and exits immediately
* The settings window has only two buttons, "Ok" and "Cancel": "Ok" saves and returns to the previous window; "Cancel" or closing the window discards changes and returns to the previous window. On first run and with `--settings`, both exit the program
* Download progress, automatic retry on failure, release notes
* Segmented parallel downloads: large files (over 10 MB by default) are split into multiple segments (4 by default) and downloaded in parallel for higher speed; small files or servers without Range support fall back to a single connection automatically
* Resume: an interrupted download (cancel, failure, crash, reboot) continues from where it stopped; retries do not start over. Segmented downloads keep a progress file, so the next run resumes the unfinished download directly without re-checking the repository; single-connection downloads (small files) resume from the breakpoint after the check flow completes
* Confirmation window shows update details; updates only proceed after clicking "Yes"
* Clicking "No" or closing the window cancels the update
* Shows "Update complete" after finishing, waits for user to click "Close" before exiting; an "Open folder" button opens the software directory in Explorer
* The settings window has an "Update automatically after the download finishes" checkbox (ticked by default): unticked, the window shows a hint and an "Update" button when the download finishes; click Update to install, or close the window to keep the file
* Does not automatically start the updated application
* Install directory is fixed to the folder containing `GitUpdater.exe`
* Process check uses repository name + `.exe` (e.g., `dcupdater.exe`)
* Anonymous GitHub access, no Token required
* Proxy support: follows the Windows/IE system proxy by default, or tick "Use a custom proxy" in the settings window and enter an address. The protocol is detected from the scheme (`http://`, `https://`, `socks5://`, `socks5h://`), e.g. `http://127.0.0.1:7890` or `socks5://127.0.0.1:1080`
* Accelerated downloads: tick "Use built-in accelerators for download links" and pick one of the 4 built-in GitHub download accelerators (from gh-proxy.com) in the drop-down to rewrite GitHub download links for faster downloads, falling back to the direct link when it fails; a custom accelerator can be ticked separately. The two options are independent: built-in only -> the selected built-in one; custom only -> just the custom one; both -> the custom one is tried first. Independent of the proxy above (both can be active at the same time); only GitHub downloads are accelerated
* Networking uses an embedded libcurl (packed into the exe and unpacked to the temp folder at runtime), so no curl or third-party component has to be installed; download progress is exact byte-based and shows the live download speed (e.g. `45 %  ·  3.2 MB/s`)
* Auto-extracts common archive formats (zip / 7z / rar / tar / tar.gz / tar.bz2 / tar.xz); other formats are downloaded only
* Optional exe installer extraction (NSIS, Inno Setup, MSI, SFX, ...): probed and extracted with 7-Zip, embedded packages released automatically; 7-Zip is embedded in the exe, no installation needed
* Built-in Chinese/English support, no external translation files needed
* Help button in the settings window opens the help page in the default browser; Chinese and English pages are embedded in the exe, the one matching the Windows UI language is chosen automatically, and it is extracted to the temp folder on first use (a `help_zh.html` / `help_en.html` next to the exe overrides the built-in page)
* Log file
* Custom icon

## Directory Structure

```
GitUpdater/
  README.md
  README_EN.md
  build.ps1                 ; Build script (cleans build/, compiles, outputs GitUpdater.exe)
  gitupdater.ico            ; Application icon
  docs/                     ; Design and implementation documents (tech docs)
  trunk/win32/
    GitUpdater.au3          ; Entry script (globals, Main)
    include/                ; Modules grouped by feature
      lang.au3              ; Language detection and translation
      log.au3               ; Logging, error dialogs, exit
      helpers.au3           ; Path, folder and process helpers
      config.au3            ; Configuration load/save (gitupdater.ini)
      net.au3               ; Network layer (libcurl: release API requests and asset download, proxy, segmented download and resume)
      accel.au3             ; Accelerated download links (built-in GitHub download accelerators, custom accelerator)
      http.au3              ; HTTP client wrapper (headers, logging)
      json.au3              ; JSON reading
      gitsource.au3         ; Repository URL parsing, host detection and release info
      assets.au3            ; Release asset name matching
      download.au3          ; Download and progress window
      archive.au3           ; Extraction and file installation (incl. exe installer probing/extraction, embedded 7-Zip)
      ui.au3                ; Settings, confirmation and status windows
    lib/                    ; Embedded third-party components (packed into the exe at build time, unpacked to %TEMP% at runtime)
      libcurl-x64.dll       ; Networking (libcurl)
      LICENSE-curl.txt
      7zip/                 ; Embedded 7-Zip (used for exe installer probing/extraction, released on first use)
        7z.exe
        7z.dll
        LICENSE-7zip.txt
    help_zh.html            ; Chinese help page source, embedded into the exe (extracted to %TEMP% when shown)
    help_en.html            ; English help page source, embedded into the exe (chosen by the UI language)
    gitupdater.ini.example  ; Configuration example
```

## Quick Start

1. Compile `trunk/win32/GitUpdater.au3` to produce `GitUpdater.exe`.
2. Place `GitUpdater.exe` in the directory of the program you want to update, for example:
   * DCUpdater: `D:\Apps\dcupdater\`
   * Any other program: its installation directory
3. Run `GitUpdater.exe`. The first run shows the settings window.
4. Fill in the **repository URL** and **asset file**. Example hints are displayed above the input boxes.
5. After clicking "Ok" to save, the check window appears immediately (window first, then the checks). It shows the current step while the configuration and the release are checked, and then the result in the same window: update details (installed and available versions plus release notes) or "Already up to date" with a Close button. (When the settings window was opened from a prompt via "Settings", "Cancel" returns to the previous window instead of exiting.)
6. Click "Yes" to start downloading, or "No" / close the window to exit without updating. If the check fails, the window shows the reason and offers "Retry" and "Settings".
7. After updating, the window shows "Update complete". Click "Close" to exit.
8. GitUpdater does not start the target program; you need to start it yourself.

> Please close the target application in the target directory before updating. GitUpdater derives the process name from the repository name and checks for it.

## Example Configurations

### DCUpdater

```text
Repository URL:
https://github.com/doublecmd/dcupdater

Asset file:
dcupdater.zip
```

### Asset name with a version number

If the published file name contains the version (e.g. `dcupdater-1.5-win64.zip`), use the `[$ver]` placeholder:

```text
Repository URL:
https://github.com/doublecmd/dcupdater

Asset file:
dcupdater-[$ver]-win64.zip
```

The program reads the latest tag, for example `v1.5`, and replaces `[$ver]` with the version number without the leading `v`:

```text
dcupdater-1.5-win64.zip
```

`[$tag]` keeps the full tag (`v1.5`), which fits asset names that include the `v`.

## Building

Install [AutoIt v3](https://www.autoitscript.com/site/autoit/) (SciTE / AutoIt3Wrapper recommended):

* Right-click `trunk/win32/GitUpdater.au3` → **Compile (x64)**
* Or use the command line:

```bat
"C:\Program Files (x86)\AutoIt3\SciTE\AutoIt3Wrapper\AutoIt3Wrapper.exe" /in "trunk\win32\GitUpdater.au3" /out "GitUpdater.exe"
```

The generated `GitUpdater.exe` is output to the source directory by default.

> The source file contains Chinese strings and must be saved as **UTF-8 with BOM**.

## Configuration

The configuration file is `gitupdater.ini` in the same directory as `GitUpdater.exe`, automatically generated after the first-run settings window.
You can also add `--settings` at startup to reopen the settings window; "Ok" saves and exits, "Cancel" exits without saving.

### `[General]`

| Key | Default | Description |
| --- | --- | --- |
| `AutoUpdate` | `yes` | `yes`: install the download right away after it finishes; `no`: the window shows a hint and an "Update" button after the download — click Update to install, or close the window to keep the file |

### `[Internet]`

| Key | Default | Description |
| --- | --- | --- |
| `SoftwareUrl` | empty | **Required**, repository URL (GitHub / Gitea / GitLab, a `/releases` suffix is fine) |
| `AssetFile` | empty | **Required**, release asset file name; supports `[$ver]` / `[$tag]` placeholders |
| `UserAgent` | `GitUpdater/1.0` | User-Agent for release host API requests |
| `DownloadRetries` | `2` | Number of retries on download failure (total attempts = retries + 1) |
| `DownloadSegments` | `4` | Number of parallel segments for segmented downloads; `1` disables segmentation (single connection) |
| `SegmentThreshold` | `10485760` | Files smaller than this size (10 MB by default) are never segmented and always use a single connection |
| `ProxyMode` | `system` | `system` follows the Windows/IE proxy settings; `manual` uses `ProxyServer`; `none` connects directly. The settings checkbox maps to `manual` / `system` |
| `ProxyServer` | empty | Manual proxy address, protocol detected from the scheme: `http://127.0.0.1:7890`, `socks5://127.0.0.1:1080`, `socks5h://127.0.0.1:1080`; a bare `host:port` is treated as HTTP |
| `ProxyBypass` | empty | Hosts that skip the proxy, separated by `;` or `,` (e.g. `localhost,127.0.0.1,*.local`); usually left empty |
| `AccelEnabled` | `no` | `yes`: rewrite GitHub download links with the built-in accelerators (faster downloads); `no`: download directly. The settings checkbox "Use built-in accelerators for download links" |
| `AccelSelected` | `https://gh-proxy.org/` | The built-in accelerator used when `AccelEnabled=yes`; must be one of the 4 built-in addresses (picked in the settings drop-down); any other value falls back to the default |
| `AccelCustom` | empty | Custom accelerator address (same format as the built-in ones, e.g. `https://gh.example.com/`); used when the custom accelerator checkbox (`AccelCustomEnabled=yes`) is ticked |
| `AccelCustomEnabled` | `no` | `yes`: use the custom accelerator (independent of `AccelEnabled`; when both are ticked the custom one is tried first); `no`: do not use it |

#### How the proxy works

Every request (release API and asset download) is made by the embedded libcurl, so there is a single proxy path, not two implementations:

* Checkbox clear -> `ProxyMode=system`: reads `ProxyEnable` / `ProxyServer` / `ProxyOverride` from `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings` (the same values Windows/IE use; Clash and v2rayN write them when system proxy is enabled). If `ProxyServer` looks like `http=..;https=..;socks=..`, the HTTP entry wins; a lone `socks=` entry is used as `socks5h`. `ProxyEnable=0` means direct.
* Checkbox ticked -> `ProxyMode=manual`: uses `ProxyServer` and detects the protocol from the scheme: `http://`, `https://`, `socks5://`, `socks5h://`; a bare `host:port` is HTTP.
* `socks5://` resolves the host name locally and sends the IP to the proxy; `socks5h://` lets the proxy resolve it, which avoids local DNS poisoning.
* PAC/auto-config scripts (`AutoConfigURL`) are not supported: one log line is written and the request goes direct. SOCKS5 proxies that require a username/password are not supported.
* Failures are retried: the release API up to 3 times (transport errors only), downloads according to `DownloadRetries`.

#### How accelerated downloads work

Accelerated downloads are a different thing from the proxy above and do not conflict with it; both can be active at the same time: the proxy decides *how to connect*, the accelerator decides *which address to download from*.

* With an accelerator option ticked, GitHub download links are rewritten to `accelerator address + original link`, e.g. `https://gh-proxy.org/https://github.com/owner/repo/releases/download/v1/file.zip`.
* "Use built-in accelerators for download links" and "Custom accelerator" are two independent options with no parent/child relation: tick built-in only -> the built-in accelerator selected in the drop-down is used; tick custom only -> only the custom one is used; tick both -> both are used and the custom one is tried first.
* The 4 built-in accelerators (`gh-proxy.org`, `v4.gh-proxy.org`, `v6.gh-proxy.org`, `cdn.gh-proxy.org`) come from [gh-proxy.com](https://gh-proxy.com/), are fixed and read-only, and one of them is picked in the settings drop-down; when it fails the download falls back to the direct link.
* Only GitHub download links are accelerated; Gitea/Forgejo/GitLab downloads are unaffected and stay direct.
* Release API requests (update checks) do not go through the accelerators; they still use the proxy settings above.
* The accelerator only rewrites the download link; the connection itself still uses the configured proxy (system or custom), so both can be active at the same time.

### `[Extract]`

| Key | Default | Description |
| --- | --- | --- |
| `StripRootFolder` | `yes` | If the archive has only one top-level folder, automatically moves its contents to the install directory |
| `DeleteDownloadedFiles` | `yes` | Deletes downloaded files after successful archive extraction; download-only mode keeps the file |
| `ExtractMode` | `none` | Extract mode: `none` = extract everything directly (exe files are download only); `archive` = extract a specific path inside the archive by `BinPath`; `exe` = probe and extract exe installers, extracting the embedded package by `ExeInnerName`. Corresponds to the checkbox + drop-down + input row in the settings window |
| `BinPath` | empty | Used when `ExtractMode=archive`: path inside the archive to extract (relative to archive root). Empty means extract all contents; `BIN` means extract only the `BIN` directory; `foo/bar` means extract the `foo/bar` path. Both `/` and `\` work as separators and leading/trailing slashes are ignored (`foo\bar\` is the same as `foo/bar`) |
| `ExeInnerName` | `app-64.7z` | Used when `ExtractMode=exe`: name or wildcard of the embedded package inside the exe installer (e.g. `app-64.7z`, `*.nupkg`). Empty = auto-scan all known archive types (`.7z`, `.zip`, `.nupkg`, `.msi`, `.cab`, ...) |
| `ExtractExe` | `no` | Legacy key, kept for compatibility. `ExtractMode` takes precedence when present |

### `[Meta]`

| Key | Default | Description |
| --- | --- | --- |
| `ConfigVersion` | `1` | Configuration version |

### Runtime-written state

* `LastUpdatedVersion`: Tag of the last update, e.g., `v0.24.0-rc.1`
* `LastUpdatedRepo`: Repository name that `LastUpdatedVersion` belongs to
* `LastReleaseUrl`: Release page URL of the last update

### Removed old configuration keys

The following configuration keys are now ignored:

* `InstallDir`: Install directory is fixed to `@ScriptDir`
* `PostExecution`: GitUpdater no longer starts the application
* `ProcessName`: Now derived from the repository name
* `ExtractCommand`: Now auto-extracts based on archive format
* `ReleaseTag`: Fixed to read the first entry of Releases
* `AssetPattern`: Replaced by `AssetFile`, supports `[$ver]` / `[$tag]`
* `ApiToken`: Anonymous GitHub access
* `TranslationFile`: Chinese/English built-in
* `LogFile`: The log is always written to `gitupdater.log` next to the exe
* `SupressInetRead`: Error dialogs can no longer be silenced (fatal errors always show a prompt)

### New configuration keys

* `DownloadRetries`: Number of retries on download failure, default `2`
* `DownloadSegments` / `SegmentThreshold`: Segment count and size threshold for segmented parallel downloads, default `4` / `10485760`
* `AccelEnabled` / `AccelSelected` / `AccelCustom` / `AccelCustomEnabled`: Accelerated downloads (built-in accelerator drop-down selection + custom accelerator)
* `ExtractMode` / `ExeInnerName`: Extract mode (extract all / extract by `BinPath` / probe and extract exe installers) and the embedded package name inside the exe

## Asset File Placeholders

`AssetFile` is the asset file name, not a regular expression or wildcard.

Two placeholders are supported:

| Placeholder | Meaning | Example |
| --- | --- | --- |
| `[$ver]` | Latest tag without the leading `v` | `v0.24.0-rc.1` → `0.24.0-rc.1` |
| `[$tag]` | Full latest tag | `v0.24.0-rc.1` → `v0.24.0-rc.1` |

Examples:

```ini
; Fixed file name
AssetFile=dcupdater.zip

; File name with a version number
AssetFile=dcupdater-[$ver]-win64.zip

; Asset name contains the full tag
AssetFile=myapp-[$tag].zip
```

* File name matching is case-insensitive.
* Must exactly match the asset file name in the release (after placeholder replacement).
* If not filled in or no match is found after replacement, a list of available assets is shown and you can pick one to download; when a closest file name is found, a window shows it together with the similarity and downloads it by default — tick "Download the file I select in the list" to download the file you select in the list instead.
* The asset confirmation window offers "Settings" to change the asset name: "Ok" saves and re-checks, "Cancel" returns to that window.
* No automatic selection; no built-in repository rules.
* **Note**: `[$ver]` does **not** include the leading `v` after replacement. If the actual asset filename contains a `v` (e.g., `TriliumNotes-v0.107.0-windows-x64.zip`), write it as `TriliumNotes-v[$ver]-windows-x64.zip`; otherwise it resolves to `TriliumNotes-0.107.0-windows-x64.zip` and fails to match.

## Extraction and Download Strategy

GitUpdater handles files automatically based on the file extension, no extraction command configuration needed:

| Format | Handling |
| --- | --- |
| `.zip` | PowerShell auto-extract |
| `.7z` / `.rar` | 7-Zip extraction (requires 7-Zip installed) |
| `.tar` / `.tar.gz` / `.tgz` | Windows built-in tar |
| `.tar.bz2` / `.tbz2` / `.tbz` | Windows built-in tar |
| `.tar.xz` / `.txz` | Windows built-in tar |
| `.exe` (with `ExtractMode=exe` enabled) | Probes and extracts installers (NSIS, Inno Setup, MSI, SFX, ...), embedded packages released automatically |
| Other formats | **Download only**, no extraction, no execution |

* For 7z/rar, GitUpdater searches for a system-installed 7-Zip first; if not found, it tries Windows tar and reports an error if that also fails.
* exe probing/extraction uses the embedded 7-Zip (no installation needed), released to `%TEMP%\GitUpdater_7zip\` on first use.
* Download-only mode keeps the downloaded file even if `DeleteDownloadedFiles=yes`.
* Only after successful archive extraction does `DeleteDownloadedFiles` determine whether to delete the file.
* Installers like `setup.exe` and `.msi` are never run automatically.

## Version Comparison

GitUpdater **does not parse version numbers**; it only compares the latest tag string:

* Previous: `v0.24.0-rc.1`, latest: `v0.24.0-rc.1` → skip, the same window shows "Already up to date" with "Settings", "Reset update" and "Close" buttons
* Previous: `v0.24.0-rc.1`, latest: `v0.24.0-rc.2` → update
* Previous: `v0.24.0-rc.1`, latest: `v0.24.0` → update

The recorded version is also bound to the repository name: if `SoftwareUrl` is changed to another repository later, the check runs again even when the tag is the same instead of reporting "already up to date".

Use `--force` to ignore the same tag and force re-download.

## Command Line Arguments

| Argument | Description |
| --- | --- |
| `--settings` | Open the settings window; "Ok" saves and exits, "Cancel" exits without saving |
| `--force` | Skip waiting for confirmation and the same-tag check, update directly (the check window still shows the progress) |

For example:

```bat
GitUpdater.exe --settings
GitUpdater.exe --force
```

## Workflow

1. Read `gitupdater.ini`.
2. If the repository or asset file is empty (first run), show the settings window: "Ok" saves and continues, "Cancel" or closing exits. With `--settings`, "Ok" saves and exits without checking.
3. Scan the install folder for a download interrupted by a previous run (progress files `*.gitupdater`): if one is found and its target file is intact, skip the check and resume directly from the breakpoint in the download window (the window shows "Resuming download..."); otherwise continue with the check flow below.
4. Show the check window first, then run the checks inside it (the status line shows the current step):
   * Validate the configuration: repository URL is valid, asset file name is not empty
   * Install directory is fixed to the folder containing `GitUpdater.exe`; check write permission
   * Derive process name from the repository name (e.g., `dcupdater` → `dcupdater.exe`), check if the target application is running and whether the target file is read-only
   * Any failure is shown in the same window with a "Retry" button to check again and "Settings" to fix the configuration
   * The check lasts at most 10 seconds; a timeout is shown with its reason. While checking, "Close" or the window's X stops the check and exits immediately
5. Detect the release host from the URL and call the matching API:
   * GitHub: `GET https://api.github.com/repos/{owner}/{repo}/releases?per_page=2`
   * Gitea/Forgejo: `GET {site}/api/v1/repos/{owner}/{repo}/releases?limit=2`
   * GitLab: `GET {site}/api/v4/projects/{group%2Frepo}/releases?per_page=2`
   * Take the first entry of the Releases list that carries downloadable assets; when the newest release has none it is skipped (and reported in the check window) in favour of the next one
6. Read `tag_name`, the release notes (`body`, or `description` on GitLab), and `assets`; when there are no attachments, use the links from the release notes instead. When no release in the list has assets, the error details list every checked release (name, pre-release marker, publish date, link).
7. Replace `[$ver]` / `[$tag]`, match assets by full file name.
8. Compare the latest tag with `LastUpdatedVersion` (and verify `LastUpdatedRepo` still matches the configured repository):
   * Same and no `--force` → the check window shows "Already up to date" (the same window as for an update; the buttons become "Settings", "Reset update" and "Close"):
       * "Settings" → open the settings window: "Ok" saves and shows the check window again with a new check; "Cancel" returns to the check window
       * "Reset update" → delete the last-update records (`LastUpdatedVersion`, `LastUpdatedRepo`, `LastReleaseUrl`, `LastReleaseId`, `LastReleasePublishedAt`), show the check window again and re-check; it is then treated as "a new version is available" and clicking "Yes" downloads it again
       * "Close" → exit
   * Same and with `--force` → continue updating
   * Different → continue
9. If an update is needed, show the confirmation in the same check window:
   * Display repository, current version, available version, and release notes
   * Only proceed after clicking "Yes" (with `--force` it continues automatically)
   * Clicking "No" or closing the window exits without downloading
   * "Settings" → open the settings window: "Ok" saves and shows the check window again with a new check; "Cancel" returns to the check window
10. Show download progress and download the asset; retry on failure according to `DownloadRetries`. A failed or canceled download keeps its partial file; retries and the next run continue from the breakpoint (segmented downloads also keep the progress file, so the next run resumes directly without re-checking).
11. If "Update automatically after the download finishes" is ticked (default), continue below; otherwise the window shows a hint and an Update button: click Update to install, click Close or close the window to keep the file and exit.
12. Process the downloaded file based on its extension and `ExtractMode`:
    * zip / 7z / rar / tar / tar.gz / tar.bz2 / tar.xz → auto-extract
    * exe (with `ExtractMode=exe`) → probed with 7-Zip; extracted if it is an installer, download only if the probe fails
    * Other formats → download only
13. With `ExtractMode=archive`, extract the specified path from the archive based on `BinPath` (empty means extract all contents); with `ExtractMode=exe`, extract the embedded package based on `ExeInnerName` (empty means auto-scan).
14. Remove old version directories (directories with a different version number).
15. Write `LastUpdatedVersion`, clean up downloaded files according to rules.
16. Show "Update complete" or "Download complete", wait for user to click "Close" before exiting.
17. **Does not start the updated application.**

## Notes

* GitUpdater does not automatically start the target application.
* The target application in the target directory must be closed before updating, otherwise files may be in use.
* GitUpdater updates **the directory it resides in**. To update a program in a specific directory, place `GitUpdater.exe` in that directory.
* The process name is derived from the repository name; if the actual process name differs, the check may not work, and file-in-use errors will occur.
* No semantic version comparison; only tag strings are compared.
* Non-archive formats are downloaded only; files are kept.
* 7z/rar extraction requires a system-installed 7-Zip; zip and tar formats use Windows built-in tools; exe installer probing/extraction uses the embedded 7-Zip, no installation needed.
* Unauthenticated GitHub API rate limit is approximately 60 requests per hour; access is anonymous, no Token needed.
* If installed in protected directories like `Program Files`, you may need to run as administrator.
* The interface language is automatically selected based on Windows display language; no external translation files.
* The source file contains Chinese strings and must be saved as **UTF-8 with BOM**.
* On download failure, automatic retries are performed; total attempts = `DownloadRetries` + 1.
* Segmented parallel downloads: files larger than `SegmentThreshold` (10 MB by default) are first probed with a HEAD request for Range support; if supported, they are split into `DownloadSegments` segments (4 by default) and downloaded in parallel; otherwise (or for smaller files) a single connection is used.
* Resume: all downloads support resuming from a breakpoint. Single-connection downloads use the size of the already downloaded part as the breakpoint; retries and the next run send a Range request to continue from it (if the server does not support Range, the download starts over automatically). During a segmented download, progress is saved to a progress file `<file name>.gitupdater` next to the download file (every 5 seconds). After an interrupted download (cancel, failure, crash, reboot), the next run resumes from the breakpoint without re-checking the repository; a progress file that does not match its target file is discarded and the download starts over; the progress file is deleted automatically when the download completes.
* After successful archive extraction, the downloaded file is deleted according to `DeleteDownloadedFiles`.
* Download-only mode (non-archive formats) always keeps the downloaded file.
* Networking uses libcurl 8.23.0 (x64), embedded into the exe at compile time and unpacked to `%TEMP%\GitUpdater_libcurl_8.23.0.dll` on first run; a `lib\libcurl-x64.dll` next to the exe takes precedence. See `trunk/win32/lib/LICENSE-curl.txt` for the curl license.
* Proxy: follows the system proxy by default. PAC/auto-config scripts are not supported (a log line is written and the connection goes direct); SOCKS5 proxies must not require username/password authentication.
