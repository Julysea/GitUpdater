#include-once
; ---------------------------------------------------------------------------
; Language detection and translation helper
; ---------------------------------------------------------------------------
Func SetLanguage()
	Local $lang = @MUILang
	If $lang = '' Then $lang = @OSLang

	$g_lang = 'en'
	If StringInStr('|0804|1004|0404|0C04|1404|', '|' & $lang & '|') Then $g_lang = 'zh'
	; Command-line override (--lang=en / --lang=zh) wins over auto-detection.
	If $g_langOverride = 'en' Or $g_langOverride = 'zh' Then $g_lang = $g_langOverride

	; Button texts. Short labels are padded with spaces so the buttons of a
	; row have a visually equal text width (UI_SPEC 7.1); the padding is done
	; here, not in the layout code.
	$g_tOKButton = T('&Ok', '确 定(&O)')
	$g_tCancelButton = T('&Cancel', '取消(&C)')
	$g_tYesButton = T('&Yes', '是(&Y)')
	$g_tNoButton = T('&No ', '否(&N)')
	$g_tCloseButton = T('&Close', '关闭(&C)')
	$g_tSettingsButton = T('&Settings', '重新定义配置(&S)')
	$g_tHelpButton = T('&Help', '帮助(&H)')
	$g_tOpenFolderButton = T('&Open folder', '打开文件夹(&O)')
	$g_tUpdateButton = T('&Update', '更新(&U)')
	$g_tDownloadButton = T('&Download', '下载(&D)')
	$g_tStatusFormTitle = T('GitUpdater Status', 'GitUpdater 状态')
	$g_tStatusDownloadLabel = T('Downloading', '正在下载')
	$g_tStatusCompleteLabel = T('Complete', '完成')
	$g_tResumingLabel = T('Resuming download...', '恢复下载中...')
	$g_tStatusExtractLabel = T('Extracting', '正在解压')
	$g_tStatusChangelogLabel = T('Release notes', '更新说明')
	$g_tUpdateCompleteLabel = T('Update complete', '更新完成')
	$g_tDownloadCompleteLabel = T('Download complete', '下载完成')
	$g_tDownloadedHintLabel = T('Downloaded. Click "Update" to install it now.', '已下载完成，点击"更新"立即安装。')
	$g_tExeNotSupportedHintLabel = T('This exe is not an extractable installer (plain executable); downloaded only, not extracted.', '该 exe 不是可解压的安装包（普通可执行文件），已仅下载，未解压。')
	$g_tExtractModeLabel = T('Archive handling', '压缩包处理')
	$g_tExtractModeArchive = T('Archive handling', '压缩包处理')
	$g_tExtractModeExe = T('Exe archive handling', 'exe 压缩包处理')
	$g_tColon = T(': ', '：')
	$g_tStartButton = T('&Start', '开 始(&S)')
	$g_tPauseButton = T('&Pause', '暂停(&P)')
	$g_tPausedLabel = T('Paused', '已暂停')
	$g_tPausingLabel = T('Pausing, please wait...', '正在暂停，请稍候...')
	$g_tDownloadProxyLabel = T('Download proxy', '下载网络代理')
	$g_tDownloadAccelLabel = T('Download accelerator', '下载加速代理')
	$g_tDownloadAccelCustomLabel = T('Custom accelerator', '自定义加速代理')
	$g_tCheckProxyLabel = T('Update-check proxy', '更新检测代理')
	$g_tWaitStartHint = T('Click "Start" to begin the download.', '点击"开始"开始下载。')
	$g_tPausedHint = T('Paused. Change the proxy combination, then click "Start" to continue.', '已暂停。可修改代理组合，然后点击"开始"继续。')
	$g_tCheckingLabel = T('Checking for updates...', '正在检查更新...')
	$g_tUpToDateLabel = T('You already have the latest version.', '当前已是最新版本。')
	$g_tNewVersionLabel = T('A new version is available.', '发现新版本。')
	$g_tCheckFailedLabel = T('Could not check for updates.', '无法检查更新。')

	; Link configuration (see the "Link configuration" block in ui.au3):
	; the text shown by every clickable link in the UI.
	$g_linkRepoPrefix = T('Repository: ', '仓库：')
	$g_linkRepoTip = T('Click to open the repository page in your browser', '点击在浏览器中打开仓库页面')
EndFunc

Func T($en, $zh)
	If $g_lang = 'zh' Then Return $zh
	Return $en
EndFunc

