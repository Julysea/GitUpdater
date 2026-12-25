#Region ;**** Directives created by AutoIt3Wrapper_GUI ****
#AutoIt3Wrapper_Outfile_x64=GitUpdater.exe
#AutoIt3Wrapper_icon=..\..\gitupdater.ico
#AutoIt3Wrapper_Res_Comment=Release Updater
#AutoIt3Wrapper_Res_Description=Downloads and installs the latest release from a GitHub, Gitea or GitLab repository
#AutoIt3Wrapper_Res_Fileversion=1.0.0.0
#EndRegion ;**** Directives created by AutoIt3Wrapper_GUI ****

; ---------------------------------------------------------------------------
; GitUpdater
;
; A small updater inspired by DCUpdater. It reads the newest release from a
; GitHub, Gitea/Forgejo or GitLab repository, downloads the release asset with
; the configured file name, extracts it into the folder containing
; GitUpdater.exe, shows progress and release notes, and waits for the user to
; close the completion window. It does not start the updated application.
;
; The release host is detected from the configured URL.
;
; Example configuration (shown as hints in the settings window):
;   https://github.com/doublecmd/dcupdater
;   asset: dcupdater.zip
;   asset with version: dcupdater-[$ver]-win64.zip
;   a /releases page URL also works on Gitea/Forgejo and GitLab hosts
;
; Layout (this file is the entry point: Global state and Main()):
;   include\lang.au3       language detection and T() translation helper
;   include\log.au3        logging, error dialogs and exit helpers
;   include\helpers.au3    path, folder and process helpers
;   include\config.au3     gitupdater.ini load/save
;   include\net.au3        libcurl GET/download, proxy handling
;   include\accel.au3      accelerated download links (built-in GitHub
;                          download accelerators, custom accelerator)
;   include\http.au3       HTTP client wrapper (headers, token, logging)
;   include\json.au3       minimal JSON reading helpers
;   include\gitsource.au3   repository URL, provider detection and release info
;   include\assets.au3     release asset name matching
;   include\download.au3   asset download and progress window
;   include\archive.au3    archive extraction and file installation
;   include\extractor.au3  extraction worker (child process entry point)
;   include\ui.au3         settings, confirmation and status windows
;
; All modules are included once; functions are global in AutoIt, so the
; include order only matters for top-level code (there is none in the modules).
; ---------------------------------------------------------------------------

#include <File.au3>
#include <Date.au3>
#include <ButtonConstants.au3>
#include <GUIConstantsEx.au3>
#include <EditConstants.au3>
#include <StaticConstants.au3>
#include <WindowsConstants.au3>
#include <ComboConstants.au3>
#include <MsgBoxConstants.au3>
#include <StringConstants.au3>

; Project modules
#include "include\lang.au3"
#include "include\log.au3"
#include "include\helpers.au3"
#include "include\config.au3"
#include "include\net.au3"
#include "include\accel.au3"
#include "include\http.au3"
#include "include\json.au3"
#include "include\gitsource.au3"
#include "include\assets.au3"
#include "include\download.au3"
#include "include\archive.au3"
#include "include\extractor.au3"
#include "include\ui.au3"

Global $g_workingDir = @ScriptDir & '\'
Global $g_iniFile = $g_workingDir & 'gitupdater.ini'

; Window geometry shared by every window (settings, check, asset prompts,
; download status), so the workflow never jumps in size.
Global Const $g_winW = 520
Global Const $g_winH = 600

; UI constants (see docs\UI_SPEC.md): program name, font, margins, control
; sizes and button geometry. Every window applies the font once after
; creation (GUISetFont) and aligns its controls to these values.
Global Const $g_appName = 'GitUpdater'
Global Const $g_fontName = 'Microsoft YaHei'
Global Const $g_fontSize = 10          ; pt, one step above the system default
Global Const $g_fontWeight = 400       ; regular, never bold/italic
Global Const $g_margin = 12            ; left/right margin
Global Const $g_contentW = $g_winW - 2 * $g_margin ; content width (496)
Global Const $g_btnW = 120             ; main action button width
Global Const $g_btnH = 30              ; main action button height
Global Const $g_btnInlineH = 26        ; inline helper button height
Global Const $g_chkW = 140             ; checkbox label column width
Global Const $g_chkRightX = 156        ; controls right of a checkbox start here
Global Const $g_rowGap = 6             ; minimum gap between rows

; Settings (defaults are used on the first run and then written to the ini)
Global $g_softwareUrl = ''
Global $g_assetFile = ''
Global $g_installDir = '@ScriptDir'
Global $g_processName = ''
Global $g_deleteDownloaded = 'yes'
Global $g_stripRoot = 'yes'
Global $g_binPath = ''
Global $g_extractExe = 'no'
Global $g_exeInnerName = 'app-64.7z'
Global $g_extractMode = 'none'   ; 'none' | 'archive' | 'exe'
Global $g_autoUpdate = 'yes'
Global $g_logFile = 'gitupdater.log'
Global $g_userAgent = 'GitUpdater/1.0'
Global $g_downloadRetries = 2
Global $g_downloadSegments = 4
Global $g_segmentThreshold = 10485760

; Update-check proxy (settings window). The check is a small API request:
; only connectivity matters, speed does not. Unchecked = direct connection.
Global $g_checkProxyEnabled = 'no'
Global $g_checkProxyServer = ''

; Download proxy (download window). The download needs both connectivity
; and speed; the proxy combination is chosen in the download window and
; persisted to the ini.
Global $g_dlProxyEnabled = 'no'
Global $g_dlProxyServer = ''

; Accelerated download links (built-in GitHub download accelerators).
; The four built-in accelerators are fixed (see accel.au3); the download
; window picks one of them with a drop-down, and the custom one is
; configurable. Default: acceleration off.
Global $g_dlAccelEnabled = 'no'
Global $g_dlAccelSelected = 'https://gh-proxy.org/'
Global $g_dlAccelCustomEnabled = 'no'
Global $g_dlAccelCustom = ''

; Which network scope the current request belongs to: 'check' (update
; check, uses the check proxy) or 'download' (asset download, uses the
; download proxy + accelerators). Set by RunUpdateCheck / DownloadAsset.
Global $g_netScope = 'check'

; Runtime state
Global $g_lang = 'en'
Global $g_repoProvider = ''
Global $g_lastHttpStatus = 0
Global $g_force = False
Global $g_langOverride = ''      ; 'en' / 'zh' from --lang=..., '' = auto-detect
Global $g_installPath = ''
Global $g_downloadFile = ''
Global $g_statusForm = 0
Global $g_statusDescription = 0
Global $g_statusCompleteLabel = 0
Global $g_statusCompleteValue = 0
Global $g_statusCloseButton = 0
Global $g_statusOpenFolderButton = 0
Global $g_statusUpdateButton = 0
Global $g_didProcess = False
Global $g_exeProbeRejected = False  ; True when the exe probe found a plain executable (download only)
Global $g_downloadLastPercent = -1
Global $g_downloadCanceled = False
Global $g_downloadSpeedTimer = 0        ; TimerInit() of the last speed sample
Global $g_downloadSpeedBytes = 0        ; Bytes received at the last speed sample
Global $g_downloadSpeed = 0             ; Smoothed speed in bytes/s, 0 = unknown
Global $g_downloadLastSpeedText = ''    ; Last speed text shown in the status window

; Download window state (the window carries the download proxy/accelerator
; configuration and the Start/Pause control).
Global $g_dlForm = 0
Global $g_dlState = 'idle'              ; 'idle' | 'running' | 'paused' | 'done'
Global $g_dlPauseRequested = False      ; set by Pause / window close
Global $g_dlCloseRequested = False      ; set when the window is closed during a transfer
Global $g_dlStartButton = 0
Global $g_dlRedefineButton = 0
Global $g_dlChkProxy = 0
Global $g_dlEdtProxy = 0
Global $g_dlChkAccel = 0
Global $g_dlCboAccel = 0
Global $g_dlChkAccelCustom = 0
Global $g_dlEdtAccelCustom = 0
Global $g_dlCompleteValue = 0
Global $g_dlDescription = 0
Global $g_dlOpenFolderButton = 0
Global $g_dlUpdateButton = 0
Global $g_dlCloseButton = 0
Global $g_dlRedefineFromDownload = False ; set when the user redefines the config from the download window

; Result of the last check. RunUpdateCheck fills these while the check window
; is visible; ShowCheck displays them and Main continues with the values.
Global $g_checkJson = ''
Global $g_checkTag = ''
Global $g_checkReleaseUrl = ''
Global $g_checkReleaseBody = ''
Global $g_checkEffectiveVersion = ''
Global $g_checkVersionLabel = ''
Global $g_checkReleaseId = ''
Global $g_checkPublishedAt = ''
Global $g_checkPatternIndex = -1
Global $g_checkCurrent = ''
Global $g_checkDetails = ''
; Note shown when releases without downloadable assets were skipped before
; the selected one ('' = nothing skipped). Filled by RunUpdateCheck, shown
; by ShowCheckResult.
Global $g_checkSkippedNote = ''

; Translations (English defaults; SetLanguage fills the localized values).
; Short button labels are padded with spaces so buttons of the same row have
; a visually equal text width (UI_SPEC 7.1).
Global $g_tOKButton = '&Ok'
Global $g_tCancelButton = '&Cancel'
Global $g_tYesButton = '&Yes'
Global $g_tNoButton = '&No '
Global $g_tCloseButton = '&Close'
Global $g_tSettingsButton = '&Settings'
Global $g_tResetButton = '&Reset'
Global $g_tHelpButton = '&Help'
Global $g_tOpenFolderButton = '&Open folder'
Global $g_tUpdateButton = '&Update'
Global $g_tDownloadButton = '&Download'
Global $g_tStatusFormTitle = 'GitUpdater Status'
Global $g_tStatusDownloadLabel = 'Downloading'
Global $g_tStatusCompleteLabel = 'Complete'
Global $g_tResumingLabel = 'Resuming download...'
Global $g_tStatusExtractLabel = 'Extracting'
Global $g_tUpdatingLabel = 'Updating...'
Global $g_tStatusChangelogLabel = 'Release notes'
Global $g_tUpdateCompleteLabel = 'Update complete'
Global $g_tDownloadCompleteLabel = 'Download complete'
Global $g_tExeNotSupportedHintLabel = 'This exe is not an extractable installer (plain executable); downloaded only, not extracted.'
Global $g_tExtractModeLabel = 'Archive handling method'
Global $g_tExtractModeArchive = 'Archive handling'
Global $g_tExtractModeExe = 'Exe archive handling'
Global $g_tColon = ': '
Global $g_tStartButton = '&Start'
Global $g_tPauseButton = '&Pause'
Global $g_tPausedLabel = 'Paused'
Global $g_tPausingLabel = 'Pausing, please wait...'
Global $g_tDownloadProxyLabel = 'Download proxy'
Global $g_tDownloadAccelLabel = 'Download accelerator'
Global $g_tDownloadAccelCustomLabel = 'Custom download accelerator'
Global $g_tCheckProxyLabel = 'Update-check proxy'
Global $g_tCheckingLabel = 'Checking for updates...'
Global $g_tUpToDateLabel = 'You already have the latest version.'
Global $g_tNewVersionLabel = 'A new version is available.'
Global $g_tCheckFailedLabel = 'Could not check for updates.'

Main()
Exit

; Write the embedded help page to the temp folder and return its path.
; FileInstall is resolved at compile time relative to this script, so
; "help_zh.html" / "help_en.html" are in trunk\win32; nothing extra ships
; next to the exe.
Func ExtractHelpFile($lang)
	Local $file = @TempDir & '\GitUpdater_help_' & $lang & '.html'
	If $lang = 'zh' Then
		FileInstall('help_zh.html', $file, 1)
	Else
		FileInstall('help_en.html', $file, 1)
	EndIf
	Return $file
EndFunc

Func Main()
	; Child process entry point: extract the downloaded archive and exit.
	; Started by RunProcessDownload (archive.au3) so the status window of the
	; main process keeps responding while the extraction runs.
	If StringInStr($CmdLineRaw, '--extract-worker') > 0 Then
		RunExtractWorker()
		Exit
	EndIf

	Local $firstRun = Not FileExists($g_iniFile)
	Local $settingsOnly = StringInStr($CmdLineRaw, '--settings') > 0
	Local $json = ''
	Local $tag = ''
	Local $releaseUrl = ''
	Local $releaseBody = ''
	Local $effectiveVersion = ''
	Local $versionLabel = ''
	Local $releaseId = ''
	Local $publishedAt = ''
	Local $assets = 0
	Local $assetIndex = -1
	Local $assetName = ''
	Local $assetUrl = ''
	Local $assetSize = 0
	Local $assetFile = ''
	Local $resolvedAsset = ''
	Local $assetChoice = ''
	Local $patternAssetIndex = -1
	Local $willProcess = False
	Local $checkResult = ''

	LogW('******** GitUpdater starting ********')

	If StringInStr($CmdLineRaw, '--force') > 0 Then $g_force = True
	; --lang=en / --lang=zh forces the UI language (useful for testing the
	; other language on a system whose display language differs).
	Local $aLang = StringRegExp($CmdLineRaw, '(?i)--lang=(en|zh)', 1)
	If IsArray($aLang) Then $g_langOverride = StringLower($aLang[0])

	If Not $firstRun Then LoadSettings()
	SetLanguage()

	; Without a usable configuration there is nothing to check, so the
	; settings window still comes first on the first run and with --settings.
	If $firstRun Or $settingsOnly Or $g_softwareUrl = '' Or $g_assetFile = '' Then
		If ShowSettings() <> 'ok' Then
			LogW('Settings canceled')
			Exit
		EndIf
		If $settingsOnly Then
			LogW('Settings saved, exiting')
			Exit
		EndIf
	EndIf

	; A previous run may have left an interrupted download. If the target file
	; and its sidecar progress file are both intact, resume it directly instead
	; of re-checking the repository. $g_installPath is resolved here because the
	; normal check path resolves it too (inside RunUpdateCheck).
	$g_installPath = ResolveDir($g_installDir)
	Local $resumeFile = _NetSegProgressFind($g_installPath)
	If $resumeFile <> '' Then
		LogW('Resuming interrupted download: ' & $resumeFile)
		$g_netSegDirectResume = True
		$g_downloadFile = $resumeFile
		$assetUrl = $g_netSegResumeUrl
		$assetSize = $g_netSegResumeSize
		$tag = $g_netSegResumeTag
		$releaseBody = $g_netSegResumeBody
		$effectiveVersion = $g_netSegResumeVersion
		$versionLabel = $g_netSegResumeTag
		; Release identity from the progress file, so the completed update
		; writes the same ini records as a normally checked one.
		$releaseId = $g_netSegResumeId
		$publishedAt = $g_netSegResumePub
		$releaseUrl = $g_netSegResumeReleaseUrl
		$g_netSegMetaVersion = $effectiveVersion
		; Derive the asset name (filename) from the target path for archive detection.
		$assetName = StringRegExpReplace($resumeFile, '^.*[\\/]', '')

		If Not DownloadAsset($assetUrl, $assetSize, $versionLabel, $releaseBody, $releaseId, $publishedAt, $releaseUrl) Then
			If $g_dlRedefineFromDownload Then
				; The user redefined the configuration from the download
				; window: restart with the new values.
				$g_dlRedefineFromDownload = False
				Main()
				okExit()
			EndIf
			okExit()
		EndIf
	Else

	; Show the window first; the configuration check and the release lookup
	; run while it is visible and their result is displayed in it. This
	; replaces the old order (check everything, then open a window), which
	; left the user without any window during the network request.
	$checkResult = ShowCheck('RunUpdateCheck')
	While $checkResult = 'settings' Or $checkResult = 'reset'
		If $checkResult = 'reset' Then
			; "Reset update": drop the last-update records so the check below
			; treats the software as not yet updated and offers the latest
			; release for download again.
			LogW('Update state reset by user')
			ResetUpdateState()
		Else
			LogW('Redefining configuration from the update window')
			If RedefineSettings() = 'ok' Then
				; Restart with the saved values; the new check window displays the
				; result for the new configuration.
				Main()
			EndIf
			; Cancel: go back to the check window and check again with the
			; current configuration.
		EndIf
		$checkResult = ShowCheck('RunUpdateCheck')
	WEnd
	If $checkResult <> 'yes' Then
		LogW('Update declined, already up to date, or check failed')
		okExit()
	EndIf
	LogW('Update confirmed by user')

	; Everything below uses the values the check window displayed.
	$json = $g_checkJson
	$tag = $g_checkTag
	$releaseUrl = $g_checkReleaseUrl
	$releaseBody = $g_checkReleaseBody
	$effectiveVersion = $g_checkEffectiveVersion
	$versionLabel = $g_checkVersionLabel
	$releaseId = $g_checkReleaseId
	$publishedAt = $g_checkPublishedAt
	$patternAssetIndex = $g_checkPatternIndex
	$assets = ParseReleaseAssets($json)

	$resolvedAsset = ResolveAssetName($g_assetFile, $tag)
	If $patternAssetIndex >= 0 Then
		; The configured pattern matched an asset name directly. This is the
		; file the pattern describes; with a moving tag the resolved name
		; (built from the tag) never matches, so skip the exact/fuzzy search.
		$assetIndex = $patternAssetIndex
	Else
		$assetIndex = PickAsset($assets, $resolvedAsset)
	EndIf
	Local $isExactMatch = ($assetIndex >= 0)

	; The configured file name does not exist in the release. Find the closest
	; asset name and always ask the user before downloading a different file.
	If Not $isExactMatch Then
		Local $nearScore = 0
		$assetIndex = FindClosestAsset($assets, $resolvedAsset, $nearScore)
		If $assetIndex = -1 Then
			; Nothing matches and no close candidate exists: let the user pick
			; one of the available assets to download.
			$assetChoice = PickAssetFromList($g_assetFile, $resolvedAsset, $versionLabel, $assets, $assetIndex)
			While $assetChoice = 'settings'
				LogW('Redefining configuration from asset picker')
				If RedefineSettings() = 'ok' Then
					Main()
					okExit()
				EndIf
				$assetChoice = PickAssetFromList($g_assetFile, $resolvedAsset, $versionLabel, $assets, $assetIndex)
			WEnd
			If $assetChoice <> 'yes' Then
				LogW('Asset selection canceled by user')
				okExit()
			EndIf
			LogW('Asset selected by user: ' & $assets[$assetIndex][0])
		Else
			LogW('No exact asset. Closest match: ' & $assets[$assetIndex][0] & ' (' & Round($nearScore) & '%)')
			$assetChoice = ConfirmAsset($g_assetFile, $resolvedAsset, $assets[$assetIndex][0], $nearScore, $versionLabel, $releaseBody, $assets, $assetIndex)
			While $assetChoice = 'settings'
				LogW('Redefining configuration from asset prompt')
				If RedefineSettings() = 'ok' Then
					Main()
					okExit()
				EndIf
				$assetChoice = ConfirmAsset($g_assetFile, $resolvedAsset, $assets[$assetIndex][0], $nearScore, $versionLabel, $releaseBody, $assets, $assetIndex)
			WEnd
			If $assetChoice <> 'yes' Then
				LogW('Closest asset declined by user: ' & $assets[$assetIndex][0])
				okExit()
			EndIf
			LogW('Asset accepted by user: ' & $assets[$assetIndex][0])
		EndIf
	EndIf

	$assetName = $assets[$assetIndex][0]
	$assetUrl = $assets[$assetIndex][1]
	$assetSize = $assets[$assetIndex][2]
	$assetFile = StringRegExpReplace($assetName, '[\\/:*?"<>|]', '_')
	$g_downloadFile = $g_installPath & $assetFile

	LogW('Remote tag: ' & $tag)
	If $effectiveVersion <> $tag Then LogW('Effective version: ' & $effectiveVersion)
	If $resolvedAsset <> $g_assetFile Then LogW('Resolved asset: ' & $g_assetFile & ' -> ' & $resolvedAsset)
	LogW('Selected asset: ' & $assetName & ' (' & $assetSize & ' bytes)')

	$g_netSegMetaVersion = $effectiveVersion
	If Not DownloadAsset($assetUrl, $assetSize, $versionLabel, $releaseBody, $releaseId, $publishedAt, $releaseUrl) Then
		If $g_dlRedefineFromDownload Then
			; The user redefined the configuration from the download
			; window: restart with the new values.
			$g_dlRedefineFromDownload = False
			Main()
			okExit()
		EndIf
		okExit()
	EndIf

	EndIf ; end of resume/normal-flow branch

	$willProcess = (GetArchiveKind($assetName) <> '')

	; "Auto update" off: stop here and let the user decide. The status window
	; shows a prominent hint and an Update button; clicking it installs the
	; download right away, closing keeps the file and exits.
	If $willProcess And $g_autoUpdate <> 'yes' Then
		ShowDownloadedPrompt()
		If WaitForStatusUpdate() = 'update' Then
			LogW('Update started by user from the download prompt')
		Else
			LogW('Update deferred by user: ' & $g_downloadFile)
			GUIDelete($g_statusForm)
			$g_statusForm = 0
			_ClearLinkRegistry()
			CleanUpDownload()
			okExit()
		EndIf
	EndIf

	If $willProcess Then
		If $g_statusDescription <> 0 Then GUICtrlSetData($g_statusDescription, $g_tStatusExtractLabel & $g_tColon)
		If $g_statusCompleteValue <> 0 Then GUICtrlSetData($g_statusCompleteValue, $g_tUpdatingLabel)
		If $g_statusUpdateButton <> 0 Then GUICtrlSetState($g_statusUpdateButton, $GUI_HIDE)
	EndIf

	; The version directory cleanup matches on the bare version, so pass the
	; effective version, not the display label ("tag (version)").
	; The extraction runs in a child process (RunProcessDownload) so the
	; status window keeps responding while it runs.
	If Not RunProcessDownload($g_downloadFile, $g_installPath, $effectiveVersion) Then
		FatalError(T('Could not process the downloaded file:', '无法处理下载的文件：') & @CRLF & $g_downloadFile)
		GUIDelete($g_statusForm)
		_ClearLinkRegistry()
		CleanUpDownload()
		okExit()
	EndIf

	If $g_didProcess Then
		If $g_statusDescription <> 0 Then GUICtrlSetData($g_statusDescription, $g_tUpdateCompleteLabel & $g_tColon)
	Else
		If $g_statusDescription <> 0 Then GUICtrlSetData($g_statusDescription, $g_tDownloadCompleteLabel & $g_tColon)
	EndIf
	If $g_statusCompleteValue <> 0 Then GUICtrlSetData($g_statusCompleteValue, '100 %')
	If $g_statusCloseButton <> 0 Then GUICtrlSetData($g_statusCloseButton, $g_tCloseButton)

	; The exe probe found a plain executable (not an extractable installer):
	; tell the user with a popup that the file was only downloaded.
	If $g_exeProbeRejected Then
		MsgBox($MB_ICONINFORMATION, $g_appName, $g_tExeNotSupportedHintLabel)
	EndIf

	IniWrite($g_iniFile, 'General', 'LastUpdatedVersion', $versionLabel)
	IniWrite($g_iniFile, 'General', 'LastUpdatedRepo', GetSoftwareName($g_softwareUrl))
	If $releaseUrl <> '' Then IniWrite($g_iniFile, 'General', 'LastReleaseUrl', $releaseUrl)
	; Moving-tag fallback: remember which exact release was installed so a
	; republished tag (new nightly) is detected even without a version string.
	If $releaseId <> '' Then IniWrite($g_iniFile, 'General', 'LastReleaseId', $releaseId)
	If $publishedAt <> '' Then IniWrite($g_iniFile, 'General', 'LastReleasePublishedAt', $publishedAt)
	CleanUpDownload()

	If $g_didProcess Then
		LogW('Update complete: ' & $versionLabel)
	Else
		LogW('Download complete: ' & $g_downloadFile)
	EndIf
	WaitForStatusClose()
	GUIDelete($g_statusForm)
	_ClearLinkRegistry()
	okExit()
EndFunc

; Run the configuration check and the release lookup. Called by ShowCheck
; after the window has been shown, so every step is visible while the
; (possibly slow) network request runs.
; Returns 'ok' (update available), 'uptodate' or 'error'. The result is stored
; in the $g_check* globals for the window and for Main().
Func RunUpdateCheck()
	Local $info = 0
	Local $json = ''
	Local $errCode = 0
	Local $httpStatus = 0
	Local $tag = ''
	Local $releaseUrl = ''
	Local $releaseBody = ''
	Local $effectiveVersion = ''
	Local $versionLabel = ''
	Local $releaseId = ''
	Local $publishedAt = ''
	Local $lastVersion = ''
	Local $lastRepo = ''
	Local $currentText = ''
	Local $assets = 0
	Local $patternVersion = ''
	Local $patternIndex = -1
	Local $targetExe = ''
	Local $iniId = ''
	Local $iniPub = ''
	Local $sameRelease = True

	$g_checkJson = ''
	$g_checkTag = ''
	$g_checkReleaseUrl = ''
	$g_checkReleaseBody = ''
	$g_checkEffectiveVersion = ''
	$g_checkVersionLabel = ''
	$g_checkReleaseId = ''
	$g_checkPublishedAt = ''
	$g_checkPatternIndex = -1
	$g_checkCurrent = ''
	$g_checkDetails = ''
	$g_checkSkippedNote = ''

	$g_processName = GetProcessName($g_softwareUrl)
	$g_installPath = ResolveDir($g_installDir)

	; Configuration: the values may have been edited by hand in the ini.
	SetCheckStatus(T('Checking the configuration...', '正在检查配置...'))
	$info = ParseRepoUrl($g_softwareUrl)
	If UBound($info) = 0 Then
		Return _CheckFailed(T('The repository URL is not valid:', '仓库地址无效：') & @CRLF & $g_softwareUrl & @CRLF & @CRLF & T('Example: https://github.com/owner/repo', '示例：https://github.com/owner/repo'))
	EndIf
	If StringStripWS($g_assetFile, 3) = '' Then
		Return _CheckFailed(T('The asset file name is empty. Open the settings and fill it in.', '资源文件名为空，请在设置中填写。'))
	EndIf

	SetCheckStatus(T('Checking the install folder...', '正在检查安装目录...'))
	If Not FolderExists($g_installPath) Then
		If DirCreate($g_installPath) Then
			LogW('Created install folder: ' & $g_installPath)
		Else
			Return _CheckFailed(T('Could not create install folder:', '无法创建安装目录：') & @CRLF & $g_installPath)
		EndIf
	EndIf
	If Not IsDirWritable($g_installPath) Then
		Return _CheckFailed(T('The install folder is not writable:', '安装目录不可写：') & @CRLF & $g_installPath & @CRLF & @CRLF & T('Move GitUpdater to a writable folder or run it as administrator.', '请把 GitUpdater 放到可写目录，或以管理员身份运行。'))
	EndIf

	; Do not update while the application is running.
	If $g_processName <> '' Then
		SetCheckStatus(T('Checking whether the application is running...', '正在检查程序是否运行...'))
		$targetExe = $g_installPath & $g_processName
		If IsTargetRunning($targetExe) Then
			LogW('Application is running: ' & $targetExe)
			Return _CheckFailed($targetExe & T(' is running.', ' 正在运行。') & @CRLF & @CRLF & T('Please close it and try again.', '请关闭它后重试。'))
		EndIf

		If FileExists($targetExe) And StringInStr(FileGetAttrib($targetExe), 'R') Then
			LogW('Target file is read-only: ' & $targetExe)
			Return _CheckFailed(T('The target file is read-only:', '目标文件是只读的：') & @CRLF & $targetExe & @CRLF & @CRLF & T('Close the application and try again.', '请关闭程序后重试。'))
		EndIf
	EndIf

	SetCheckStatus(T('Reading the latest release...', '正在获取最新版本...'))
	$json = FetchRelease()
	If @error Then
		$errCode = @error
		$httpStatus = @extended
		Local $errorMsg = T('Could not read release information:', '无法获取 Release 信息：') & @CRLF & $g_softwareUrl
		If $httpStatus > 0 Then
			$errorMsg &= @CRLF & @CRLF & T('HTTP Status: ', 'HTTP 状态：') & $httpStatus
		ElseIf $g_netLastError <> '' Then
			$errorMsg &= @CRLF & @CRLF & T('Reason: ', '原因：') & $g_netLastError
		EndIf
		Return _CheckFailed($errorMsg)
	EndIf

	; Walk the fetched releases (newest first) and pick the first one that
	; carries downloadable assets. A release without assets (e.g. an empty
	; pre-release) is skipped and reported, so it cannot block the check.
	Local $releases = JsonSplitArray($json)
	Local $ri = 0
	Local $rJson = ''
	Local $rTag = ''
	Local $rAssets = 0
	Local $found = False
	Local $skipped = 0
	Local $skippedNames = ''
	Local $checkedList = ''

	For $ri = 0 To UBound($releases) - 1
		$rJson = $releases[$ri]
		$rTag = JsonGetString($rJson, 'tag_name')
		If $rTag = '' Then $rTag = JsonGetString($rJson, 'name')
		$rAssets = ParseReleaseAssets($rJson)

		; Record every checked release for the error report below.
		$checkedList &= _ReleaseListLine($rJson, $rTag, UBound($rAssets))

		If UBound($rAssets) = 0 Then
			$skipped += 1
			If $skippedNames <> '' Then $skippedNames &= ', '
			$skippedNames &= ($rTag = '' ? '(?)' : $rTag)
			LogW('Skipped release "' & $rTag & '": no downloadable assets')
			ContinueLoop
		EndIf

		; First release with assets wins.
		$found = True
		$tag = $rTag
		$releaseUrl = JsonGetString($rJson, 'html_url')
		$releaseBody = ReleaseBody($rJson)
		$assets = $rAssets
		$json = $rJson
		ExitLoop
	Next

	If Not $found Then
		; Nothing usable in the fetched list. Report every release that was
		; checked, so it is visible which releases were considered.
		Local $msg = T('The release does not contain any downloadable assets:', '该 Release 没有可下载的资源：') & @CRLF & $g_softwareUrl
		If $checkedList <> '' Then
			$msg &= @CRLF & @CRLF & T('Checked releases (none has downloadable assets):', '已检查的 Release（均无可下载资源）：') & @CRLF & $checkedList
		EndIf
		Return _CheckFailed($msg)
	EndIf
	If $tag = '' Then
		Return _CheckFailed(T('The release does not contain a version tag:', '该 Release 中没有版本标签：') & @CRLF & $g_softwareUrl)
	EndIf

	If $skipped > 0 Then
		$g_checkSkippedNote = T('Skipped ' & $skipped & ' release(s) without downloadable assets: ', '已跳过 ' & $skipped & ' 个无可下载资源的 Release：') & $skippedNames
		LogW($g_checkSkippedNote & '; using "' & $tag & '"')
	EndIf

	; Effective version: what the user sees and what "already up to date"
	; compares. Nightly-style releases reuse one moving tag ("nightly") while
	; the real version lives in the asset file name, so the version captured
	; from the configured pattern wins when available. The matched asset index
	; is reused below so the pattern match becomes the download target.
	SetCheckStatus(T('Comparing versions...', '正在比较版本...'))
	$patternIndex = FindAssetByPattern($g_assetFile, $assets, $patternVersion)
	$effectiveVersion = $patternVersion
	If $effectiveVersion = '' Then $effectiveVersion = $tag
	; Display label: append the captured version only when it carries real
	; information beyond the tag (a plain "v1.5" tag capturing "1.5" must not
	; become the redundant "v1.5 (1.5)").
	$versionLabel = $tag
	If $effectiveVersion <> $tag And $effectiveVersion <> StringRegExpReplace($tag, '^[vV]', '') Then
		$versionLabel = $tag & ' (' & $effectiveVersion & ')'
	EndIf

	; Fallback change detection for moving tags: even when no version can be
	; extracted, a new release id or publish time means the release changed.
	; The release id is a JSON number on GitHub ("id": 487795243), so it
	; needs the numeric reader; JsonGetString would always return ''.
	$releaseId = JsonGetNumber($json, 'id')
	$publishedAt = JsonGetString($json, 'published_at')

	$g_checkJson = $json
	$g_checkTag = $tag
	$g_checkReleaseUrl = $releaseUrl
	$g_checkReleaseBody = $releaseBody
	$g_checkEffectiveVersion = $effectiveVersion
	$g_checkVersionLabel = $versionLabel
	$g_checkReleaseId = $releaseId
	$g_checkPublishedAt = $publishedAt
	$g_checkPatternIndex = $patternIndex

	$lastVersion = IniRead($g_iniFile, 'General', 'LastUpdatedVersion', '')
	$lastRepo = IniRead($g_iniFile, 'General', 'LastUpdatedRepo', '')
	If $lastRepo <> '' And $lastRepo <> GetSoftwareName($g_softwareUrl) Then $lastVersion = ''

	If $lastVersion <> '' And Not $g_force And $lastVersion = $versionLabel Then
		; Same version string. When the version carries no information beyond
		; the tag (moving tag, nothing captured from the file names), also
		; require the same release: a republished tag means a new build.
		; Records written before this feature have no release id, and those
		; keep the old tag-only behaviour.
		$iniId = IniRead($g_iniFile, 'General', 'LastReleaseId', '')
		$iniPub = IniRead($g_iniFile, 'General', 'LastReleasePublishedAt', '')
		If $iniId <> '' Or $iniPub <> '' Then
			; A record without a release id (written before the id was stored,
			; or by an interrupted update that resumed) cannot match the id;
			; fall back to the publish time alone so it is not reported as
			; "republished" forever.
			If $iniId = '' Then
				$sameRelease = ($iniPub = $publishedAt)
			Else
				$sameRelease = ($iniId = $releaseId) And ($iniPub = $publishedAt)
			EndIf
		EndIf
		If ($versionLabel <> $tag) Or $sameRelease Then
			LogW('Already up to date: ' & $versionLabel)
			Return 'uptodate'
		EndIf
		LogW('Moving tag republished: ' & $tag & ' (id ' & $releaseId & ', published ' & $publishedAt & ')')
	EndIf

	$currentText = $lastVersion
	If $currentText = '' Then
		If $g_processName <> '' And FileExists($g_installPath & $g_processName) Then
			$currentText = T('(installed, version unknown)', '(已安装，版本未知)')
		Else
			$currentText = T('(not installed)', '(未安装)')
		EndIf
	EndIf
	$g_checkCurrent = $currentText

	LogW('Remote tag: ' & $tag)
	If $effectiveVersion <> $tag Then LogW('Effective version: ' & $effectiveVersion)
	Return 'ok'
EndFunc

; Store an error for the check window and switch it to its error state.
Func _CheckFailed($msg)
	LogW('[ERROR] ' & $msg)
	$g_checkDetails = $msg
	Return 'error'
EndFunc

; One line describing a checked release for the "no downloadable assets"
; error report: tag (pre-release marker, publish date) and its page URL.
Func _ReleaseListLine($rJson, $rTag, $assetCount)
	Local $line = ''
	Local $meta = ''
	Local $pub = JsonGetString($rJson, 'published_at')
	Local $url = JsonGetString($rJson, 'html_url')

	; "prerelease" is a JSON boolean, so JsonGetString cannot read it.
	If StringRegExp($rJson, '"prerelease"\s*:\s*true', 0) Then $meta &= T('pre-release', '预发布')
	If $pub <> '' Then
		; "2026-12-19T11:28:36Z" -> "2026-12-19"
		$pub = StringLeft($pub, 10)
		If $meta <> '' Then $meta &= ', '
		$meta &= $pub
	EndIf
	If $meta <> '' Then $meta = ' (' & $meta & ')'

	$line = '- ' & ($rTag = '' ? '(?)' : $rTag) & $meta & ' [' & $assetCount & ']' & @CRLF
	If $url <> '' Then $line &= '  ' & $url & @CRLF
	Return $line
EndFunc
