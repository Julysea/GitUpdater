#include-once
; ---------------------------------------------------------------------------
; Language detection and translation helper
; ---------------------------------------------------------------------------
Func SetLanguage()
	Local $lang = @MUILang
	If $lang = '' Then $lang = @OSLang

	$g_lang = 'en'
	If StringInStr('|0804|1004|0404|0C04|1404|', '|' & $lang & '|') Then $g_lang = 'zh'

	$g_tOKButton = T('&Ok', '确定(&O)')
	$g_tCancelButton = T('&Cancel', '取消(&C)')
	$g_tYesButton = T('&Yes', '是(&Y)')
	$g_tNoButton = T('&No', '否(&N)')
	$g_tCloseButton = T('&Close', '关闭(&C)')
	$g_tSettingsButton = T('&Settings', '重新定义配置(&S)')
	$g_tHelpButton = T('&Help', '帮助(&H)')
	$g_tOpenFolderButton = T('&Open folder', '打开文件夹(&O)')
	$g_tUpdateButton = T('&Update', '更新(&U)')
	$g_tStatusFormTitle = T('GitUpdater Status', 'GitUpdater 状态')
	$g_tStatusDownloadLabel = T('Downloading', '正在下载')
	$g_tStatusCompleteLabel = T('Complete', '完成')
	$g_tResumingLabel = T('Resuming download...', '恢复下载中...')
	$g_tStatusExtractLabel = T('Extracting', '正在解压')
	$g_tStatusChangelogLabel = T('Release notes', '更新说明')
	$g_tUpdateCompleteLabel = T('Update complete', '更新完成')
	$g_tDownloadCompleteLabel = T('Download complete', '下载完成')
	$g_tDownloadedHintLabel = T('Downloaded. Click "Update" to install it now.', '已下载完成，点击"更新"立即安装。')
	$g_tColon = T(': ', '：')

	; Link configuration (see the "Link configuration" block in ui.au3):
	; the text shown by every clickable link in the UI.
	$g_linkRepoPrefix = T('Repository: ', '仓库：')
	$g_linkRepoTip = T('Click to open the repository page in your browser', '点击在浏览器中打开仓库页面')
EndFunc

Func T($en, $zh)
	If $g_lang = 'zh' Then Return $zh
	Return $en
EndFunc

