#include-once
; ---------------------------------------------------------------------------
; Windows and dialogs
; ---------------------------------------------------------------------------
#include <GUIConstantsEx.au3>
#include <EditConstants.au3>
#include <StaticConstants.au3>
#include <WindowsConstants.au3>
#include <ComboConstants.au3>
#include <ProgressConstants.au3>

; Controls of the check window. It is shown before anything is checked, and
; the check routine updates the status line through SetCheckStatus while the
; network layer keeps pumping GUI messages. The result is then displayed in
; the same window. Controls live in globals because the helpers can only
; reach globals.
Global $g_checkForm = 0
Global $g_checkTitleLabel = 0
Global $g_checkCurrentLabel = 0
Global $g_checkVersionCtrl = 0
Global $g_checkNotesLabel = 0
Global $g_checkNotesEdit = 0
Global $g_checkStatusLabel = 0
Global $g_checkProgress = 0
Global $g_checkSettingsButton = 0
Global $g_checkRetryButton = 0
Global $g_checkYesButton = 0
Global $g_checkNoButton = 0
Global $g_checkCloseButton = 0
Global $g_checkBusy = False        ; True while the check routine is running
Global $g_checkStart = 0           ; TimerInit() of the current attempt
Global $g_checkTimedOut = False    ; the deadline stopped the check
Global Const $g_checkTimeoutMs = 10000

Func CheckboxValue($ctrl)
	If GUICtrlRead($ctrl) = $GUI_CHECKED Then Return 'yes'
	Return 'no'
EndFunc

Func PrepareNotes($notes)
	If $notes = '' Then $notes = T('(No release notes)', '(没有更新说明)')
	$notes = StringRegExpReplace($notes, "\r?\n", @CRLF)
	If StringLen($notes) > 50000 Then $notes = StringLeft($notes, 50000) & @CRLF & '...'
	Return $notes
EndFunc

Func WaitForStatusClose()
	Local $msg = 0
	While True
		$msg = GUIGetMsg()
		If $msg <> 0 Then
			If $msg = $GUI_EVENT_CLOSE Or $msg = $g_statusCloseButton Then Return
			If $msg = $g_statusOpenFolderButton Then
				LogW('Opening install folder: ' & $g_installPath)
				ShellExecute($g_installPath)
			EndIf
		EndIf
	WEnd
EndFunc

; Open the help page in the default browser. Two pages are embedded in the
; exe (Chinese and English) and the one matching the UI language is extracted
; to the temp folder on first use, so no extra file has to ship next to
; GitUpdater.exe. An external help_<lang>.html or help.html placed next to the
; exe takes precedence and can be edited freely.
Func ShowHelp()
	Local $file = ''

	If FileExists($g_workingDir & 'help_' & $g_lang & '.html') Then
		$file = $g_workingDir & 'help_' & $g_lang & '.html'
	ElseIf FileExists($g_workingDir & 'help.html') Then
		$file = $g_workingDir & 'help.html'
	EndIf

	If $file = '' Then
		$file = ExtractHelpFile($g_lang)
	EndIf

	If Not FileExists($file) Then
		MsgBox($MB_ICONWARNING, 'GitUpdater', T('Help file not found:', '未找到帮助文件：') & @CRLF & @CRLF & $file)
		Return
	EndIf
	LogW('Opening help: ' & $file)
	ShellExecute($file)
EndFunc

; $mode = 'initial'  : first run or --settings. The caller exits on 'cancel'.
;         'redefine' : opened from a previous window. The caller restarts the
;                      check on 'ok'.
; The dialog always has two buttons: 确定 saves and returns 'ok',
; 取消 / close discards and returns 'cancel'. Values are only applied on 'ok'.
;
; The dialog only saves the values; the release is not requested here. The
; caller shows the check window first and only then runs the network check,
; so a slow request never leaves the user without a window and the result is
; displayed in that window instead of inside this dialog.
Func ShowSettings($mode = 'initial')
	Local $form = GUICreate(T('GitUpdater Settings', 'GitUpdater 设置'), $g_winW, $g_winH)
	Local $lblSoftware = GUICtrlCreateLabel(T('Repository URL:', '仓库地址：'), 8, 10, 496, 17)
	Local $hintSoftware = GUICtrlCreateLabel(T('Example: https://github.com/doublecmd/dcupdater', '示例：https://github.com/doublecmd/dcupdater'), 8, 30, 496, 17)
	Local $edtSoftware = GUICtrlCreateInput($g_softwareUrl, 8, 50, 496, 21)
	Local $lblAsset = GUICtrlCreateLabel(T('Asset file:', '资源文件：'), 8, 82, 496, 17)
	Local $hintAsset1 = GUICtrlCreateLabel(T('Example: dcupdater.zip', '示例：dcupdater.zip'), 8, 102, 496, 17)
	Local $hintAsset2 = GUICtrlCreateLabel(T('With version: dcupdater-[$ver]-win64.zip ([$ver] has no leading v)', '带版本号：dcupdater-[$ver]-win64.zip（[$ver] 不含开头的 v）'), 8, 120, 496, 17)
	Local $edtAsset = GUICtrlCreateInput($g_assetFile, 8, 140, 496, 21)
	Local $chkDelete = GUICtrlCreateCheckbox(T('Delete downloaded archive after extraction', '解压后删除下载的压缩包'), 8, 172, 496, 17)
	Local $chkStrip = GUICtrlCreateCheckbox(T('Strip a single root folder from the archive', '自动去掉压缩包的单层根目录'), 8, 200, 496, 17)
	Local $chkAuto = GUICtrlCreateCheckbox(T('Update automatically after the download finishes', '下载完成后自动更新'), 8, 228, 496, 17)
	Local $lblBinPath = GUICtrlCreateLabel(T('Extract path in archive (empty = all):', '指定释放内容路径（默认为空，表示全部）：'), 8, 256, 496, 17)
	Local $edtBinPath = GUICtrlCreateInput($g_binPath, 8, 276, 496, 21)
	Local $lblArchiveHint = GUICtrlCreateLabel(T('Archives: extract automatically; other formats: download only.', '压缩包会自动解压升级；其他格式只下载，不处理。'), 8, 306, 496, 17)
	Local $lblArchiveFormats = GUICtrlCreateLabel(T('Supported: zip, 7z, rar, tar, tar.gz, tar.bz2, tar.xz', '支持：zip、7z、rar、tar、tar.gz、tar.bz2、tar.xz'), 8, 326, 496, 17)
	Local $chkProxy = GUICtrlCreateCheckbox(T('Use a custom proxy (unchecked: follow the system proxy)', '使用自定义代理（不勾选则跟随系统代理）'), 8, 354, 496, 17)
	Local $lblProxyAddr = GUICtrlCreateLabel(T('Proxy address:', '代理地址：'), 8, 380, 70, 17)
	Local $edtProxy = GUICtrlCreateInput($g_proxyServer, 82, 376, 422, 21)
	Local $hintProxy = GUICtrlCreateLabel(T('Protocol: http:// or socks5://, e.g. socks5://127.0.0.1:1080', '协议：http:// 或 socks5://，例如 socks5://127.0.0.1:1080'), 8, 402, 496, 13)
	Local $lblLog = GUICtrlCreateLabel(T('Log file:', '日志文件：'), 8, 422, 496, 17)
	Local $edtLog = GUICtrlCreateInput($g_logFile, 8, 442, 496, 21)
	Local $btnOk = GUICtrlCreateButton($g_tOKButton, 416, 478, 80, 25, $WS_GROUP)
	Local $btnCancel = GUICtrlCreateButton($g_tCancelButton, 330, 478, 80, 25, $WS_GROUP)
	Local $btnHelp = GUICtrlCreateButton($g_tHelpButton, 8, 478, 80, 25, $WS_GROUP)
	Local $msg = 0

	GUICtrlSetColor($hintSoftware, 0x666666)
	GUICtrlSetColor($hintAsset1, 0x666666)
	GUICtrlSetColor($hintAsset2, 0x666666)
	GUICtrlSetColor($lblArchiveFormats, 0x666666)
	GUICtrlSetColor($hintProxy, 0x666666)

	GUICtrlSetTip($edtSoftware, T('Repository URL: GitHub, Gitea/Forgejo (e.g. https://git.example.com/owner/repo) or GitLab. A Releases page URL works too.', '仓库地址：支持 GitHub、Gitea/Forgejo（如 https://git.example.com/owner/repo）和 GitLab；也可以直接粘贴 Releases 页面地址。'))
	GUICtrlSetTip($edtAsset, T('Asset file name. Use [$ver] for the latest version without the leading v (e.g. v0.107.0 -> 0.107.0), and [$tag] for the full tag. If the actual filename contains a v (e.g. TriliumNotes-v0.107.0-...), write it as TriliumNotes-v[$ver]-.... With a moving tag (e.g. "nightly") the version is taken from the real file name, so [$ver] still matches.', '资源文件名。[$ver] 表示最新版本号（去掉开头的 v，如 v0.107.0 -> 0.107.0），[$tag] 表示完整标签。如果实际文件名中包含 v（如 TriliumNotes-v0.107.0-...），需要写成 TriliumNotes-v[$ver]-...。滚动标签（如 nightly）下，版本号取自实际文件名，[$ver] 依然可以匹配。'))
	GUICtrlSetTip($chkAuto, T('Ticked: the download is installed right away. Unticked: after the download the window shows a hint and an Update button; click it to install.', '勾选：下载完成后立即解压安装。不勾选：下载完成后窗口显示提示和"更新"按钮，点击后才安装。'))
	GUICtrlSetTip($lblArchiveHint, T('ZIP and TAR formats use Windows built-in tools. 7z/RAR require 7-Zip.', 'zip 和 tar 系列使用 Windows 自带工具；7z/rar 需要安装 7-Zip。'))
	GUICtrlSetTip($btnHelp, T('Open the help page (help.html) in your browser', '用浏览器打开帮助文件 help.html'))
	GUICtrlSetTip($chkProxy, T('Unchecked: follow the Windows/IE proxy settings. Checked: use the address below.', '不勾选：跟随 Windows/IE 代理设置；勾选：使用下面的地址。'))
	GUICtrlSetTip($edtProxy, T('Proxy address. HTTP: http://127.0.0.1:7890 - SOCKS5: socks5://127.0.0.1:1080', '代理地址。HTTP：http://127.0.0.1:7890；SOCKS5：socks5://127.0.0.1:1080'))

	If $g_proxyMode = 'manual' Then
		GUICtrlSetState($chkProxy, $GUI_CHECKED)
	Else
		GUICtrlSetState($edtProxy, $GUI_DISABLE)
	EndIf

	If $g_deleteDownloaded = 'yes' Then GUICtrlSetState($chkDelete, $GUI_CHECKED)
	If $g_stripRoot = 'yes' Then GUICtrlSetState($chkStrip, $GUI_CHECKED)
	If $g_autoUpdate = 'yes' Then GUICtrlSetState($chkAuto, $GUI_CHECKED)

	LogW('Settings opened: ' & $mode)
	GUISetState(@SW_SHOW, $form)

	While True
		$msg = GUIGetMsg()
		If $msg <> 0 Then
			Switch $msg
				Case $GUI_EVENT_CLOSE, $btnCancel
					GUIDelete($form)
					Return 'cancel'
				Case $btnHelp
					ShowHelp()
				Case $chkProxy
					If GUICtrlRead($chkProxy) = $GUI_CHECKED Then
						GUICtrlSetState($edtProxy, $GUI_ENABLE)
					Else
						GUICtrlSetState($edtProxy, $GUI_DISABLE)
					EndIf
				Case $btnOk
					If StringStripWS(GUICtrlRead($edtSoftware), 3) = '' Or StringStripWS(GUICtrlRead($edtAsset), 3) = '' Then
						MsgBox($MB_ICONWARNING, 'GitUpdater', T('Please enter the repository URL and asset file.', '请填写仓库地址和资源文件。'))
					ElseIf GUICtrlRead($chkProxy) = $GUI_CHECKED And StringStripWS(GUICtrlRead($edtProxy), 3) = '' Then
						MsgBox($MB_ICONWARNING, 'GitUpdater', T('Please enter the proxy address, e.g. http://127.0.0.1:7890 or socks5://127.0.0.1:1080.', '请填写代理地址，例如 http://127.0.0.1:7890 或 socks5://127.0.0.1:1080。'))
					Else
						$g_softwareUrl = StringStripWS(GUICtrlRead($edtSoftware), 3)
						$g_assetFile = StringStripWS(GUICtrlRead($edtAsset), 3)
						$g_deleteDownloaded = CheckboxValue($chkDelete)
						$g_stripRoot = CheckboxValue($chkStrip)
						$g_autoUpdate = CheckboxValue($chkAuto)
						If GUICtrlRead($chkProxy) = $GUI_CHECKED Then
							$g_proxyMode = 'manual'
						Else
							$g_proxyMode = 'system'
						EndIf
						$g_proxyServer = StringStripWS(GUICtrlRead($edtProxy), 3)
						$g_binPath = StringStripWS(GUICtrlRead($edtBinPath), 3)
						$g_logFile = StringStripWS(GUICtrlRead($edtLog), 3)

						; 确定 = save and return. The caller decides whether to
						; check right away or exit.
						SaveSettings()
						GUIDelete($form)
						Return 'ok'
					EndIf
			EndSwitch
		EndIf
	WEnd
EndFunc

; Called by the check routine while the check window is visible, so the user
; can see which step is running. The network layer keeps pumping GUI messages,
; which lets the text and the marquee update while a request is in flight.
Func SetCheckStatus($text)
	If $g_checkStatusLabel <> 0 Then GUICtrlSetData($g_checkStatusLabel, $text)
	LogW('Check: ' & $text)
EndFunc

; Put the check window back into the "busy" state (used on open and on retry).
Func ShowCheckBusy()
	$g_checkBusy = True
	$g_checkTimedOut = False
	$g_netAbort = False
	$g_checkStart = TimerInit()
	GUICtrlSetColor($g_checkTitleLabel, 0x0000AA)
	GUICtrlSetData($g_checkTitleLabel, T('Checking for updates...', '正在检查更新...'))
	GUICtrlSetState($g_checkStatusLabel, $GUI_SHOW)
	GUICtrlSetColor($g_checkStatusLabel, 0x666666)
	GUICtrlSetData($g_checkStatusLabel, T('Starting the check...', '正在开始检查...'))
	GUICtrlSetState($g_checkNotesEdit, $GUI_SHOW)
	GUICtrlSetData($g_checkNotesLabel, T('Release notes:', '更新说明：'))
	GUICtrlSetData($g_checkNotesEdit, '')
	GUICtrlSetState($g_checkCurrentLabel, $GUI_HIDE)
	GUICtrlSetState($g_checkVersionCtrl, $GUI_HIDE)
	GUICtrlSetState($g_checkSettingsButton, $GUI_HIDE)
	GUICtrlSetState($g_checkRetryButton, $GUI_HIDE)
	GUICtrlSetState($g_checkYesButton, $GUI_HIDE)
	GUICtrlSetState($g_checkNoButton, $GUI_HIDE)
	; Closing while the check runs must work: the button and the window's X
	; both stop the check and exit (see _CheckPumpHook).
	GUICtrlSetState($g_checkCloseButton, $GUI_SHOW)
	GUICtrlSetState($g_checkProgress, $GUI_SHOW)
	GUICtrlSendMsg($g_checkProgress, $PBM_SETMARQUEE, 1, 30)
	WinActivate($g_checkForm)
EndFunc

; Called by the network layer for every GUI message it pumps while a transfer
; is running. The check window stays usable: X and Close end the program at
; once, and the whole check is limited to $g_checkTimeoutMs.
Func _CheckPumpHook($msg)
	If Not $g_checkBusy Then Return
	If $msg = $GUI_EVENT_CLOSE Or $msg = $g_checkCloseButton Then _AbortCheck()
	If $g_checkStart <> 0 And TimerDiff($g_checkStart) >= $g_checkTimeoutMs Then
		$g_checkTimedOut = True
		$g_netAbort = True
	EndIf
EndFunc

; Stop the running transfer and close the program. Used when the user closes
; the check window while it is still checking.
Func _AbortCheck()
	LogW('Check canceled by user')
	$g_pumpGuiHook = ''
	$g_netAbort = True
	; NetGet writes the response to this file; it is normally deleted after
	; the transfer, which Exit skips.
	FileDelete(@TempDir & '\gitupdater_http_' & @AutoItPID & '.tmp')
	If $g_checkForm <> 0 Then GUIDelete($g_checkForm)
	$g_checkForm = 0
	okExit()
EndFunc

; Display the result of a finished check in the window: update available,
; already up to date, or the error details with a retry button.
Func ShowCheckResult($state)
	$g_checkBusy = False
	GUICtrlSendMsg($g_checkProgress, $PBM_SETMARQUEE, 0, 0)
	GUICtrlSetState($g_checkProgress, $GUI_HIDE)
	GUICtrlSetState($g_checkStatusLabel, $GUI_HIDE)
	GUICtrlSetState($g_checkSettingsButton, $GUI_SHOW)

	Switch $state
		Case 'error'
			GUICtrlSetColor($g_checkTitleLabel, 0xCC0000)
			GUICtrlSetData($g_checkTitleLabel, T('Could not check for updates.', '无法检查更新。'))
			GUICtrlSetData($g_checkNotesLabel, T('Details:', '详细信息：'))
			GUICtrlSetData($g_checkNotesEdit, PrepareNotes($g_checkDetails))
			GUICtrlSetState($g_checkRetryButton, $GUI_SHOW)
			GUICtrlSetState($g_checkCloseButton, $GUI_SHOW)
			GUICtrlSetState($g_checkCloseButton, $GUI_FOCUS)
		Case 'uptodate'
			; Good news, so the status line is green; the hint stays grey.
			GUICtrlSetColor($g_checkTitleLabel, 0x008000)
			GUICtrlSetData($g_checkTitleLabel, T('You already have the latest version.', '当前已是最新版本。'))
			GUICtrlSetData($g_checkNotesLabel, T('Release notes:', '更新说明：'))
			GUICtrlSetData($g_checkNotesEdit, PrepareNotes($g_checkReleaseBody))
			GUICtrlSetData($g_checkVersionCtrl, T('Latest version: ', '最新版本：') & $g_checkVersionLabel)
			GUICtrlSetState($g_checkVersionCtrl, $GUI_SHOW)
			GUICtrlSetColor($g_checkStatusLabel, 0x666666)
			GUICtrlSetData($g_checkStatusLabel, T('Repository or asset changed? Redefine the configuration.', '仓库或资源文件有变化？可以重新定义配置。'))
			GUICtrlSetState($g_checkStatusLabel, $GUI_SHOW)
			GUICtrlSetState($g_checkCloseButton, $GUI_SHOW)
			GUICtrlSetState($g_checkCloseButton, $GUI_FOCUS)
		Case Else
			GUICtrlSetColor($g_checkTitleLabel, 0x0000AA)
			GUICtrlSetData($g_checkTitleLabel, T('A new version is available.', '发现新版本。'))
			GUICtrlSetData($g_checkNotesLabel, T('Release notes:', '更新说明：'))
			GUICtrlSetData($g_checkNotesEdit, PrepareNotes($g_checkReleaseBody))
			GUICtrlSetData($g_checkCurrentLabel, T('Installed: ', '当前版本：') & $g_checkCurrent)
			GUICtrlSetData($g_checkVersionCtrl, T('Available: ', '可用版本：') & $g_checkVersionLabel)
			GUICtrlSetState($g_checkCurrentLabel, $GUI_SHOW)
			GUICtrlSetState($g_checkVersionCtrl, $GUI_SHOW)
			; The Close button is visible while checking; the update prompt
			; replaces it with Yes/No.
			GUICtrlSetState($g_checkCloseButton, $GUI_HIDE)
			GUICtrlSetState($g_checkNoButton, $GUI_SHOW)
			GUICtrlSetState($g_checkYesButton, $GUI_SHOW)
			GUICtrlSetState($g_checkYesButton, $GUI_FOCUS)
	EndSwitch
	WinActivate($g_checkForm)
EndFunc

; The single window that is shown before anything is checked: it appears
; immediately, then the configuration and the release are checked while it is
; visible, and the result (update available / already up to date / error) is
; displayed in place. This avoids the old order, where the checks ran first
; and the user saw no window at all during the network request.
;
; $checkFunc is called with the window already on screen. It returns 'ok',
; 'uptodate' or 'error' and fills the $g_check* result globals that this
; window displays.
; Returns 'yes' (update approved), 'no' (closed/declined) or 'settings'.
Func ShowCheck($checkFunc)
	Local $msg = 0
	Local $state = ''
	Local $name = GetSoftwareName($g_softwareUrl)

	; The URL may be wrong; the check reports that inside the window, so the
	; title needs a fallback instead of ending with a bare dash.
	If $name = '' Then $name = 'GitUpdater'
	$g_checkForm = GUICreate('GitUpdater - ' & $name, $g_winW, $g_winH)
	$g_checkTitleLabel = GUICtrlCreateLabel('', 8, 10, 496, 17)
	GUICtrlSetFont($g_checkTitleLabel, 10, 600)
	GUICtrlCreateLabel(T('Repository: ', '仓库：') & $g_softwareUrl, 8, 36, 496, 17)
	$g_checkCurrentLabel = GUICtrlCreateLabel('', 8, 60, 496, 17)
	$g_checkVersionCtrl = GUICtrlCreateLabel('', 8, 84, 496, 17)
	$g_checkNotesLabel = GUICtrlCreateLabel(T('Release notes:', '更新说明：'), 8, 112, 496, 17)
	$g_checkNotesEdit = GUICtrlCreateEdit('', 8, 134, 496, 286, BitOR($ES_MULTILINE, $ES_AUTOVSCROLL, $ES_AUTOHSCROLL, $ES_READONLY, $ES_WANTRETURN, $WS_HSCROLL, $WS_VSCROLL))
	$g_checkStatusLabel = GUICtrlCreateLabel('', 8, 426, 496, 30)
	$g_checkProgress = GUICtrlCreateProgress(8, 462, 496, 10, $PBS_MARQUEE)
	$g_checkSettingsButton = GUICtrlCreateButton($g_tSettingsButton, 202, 480, 120, 25, $WS_GROUP)
	; The accelerator must differ from "Close" (and from "No"): hidden
	; controls still resolve their mnemonic, so a shared letter would trigger
	; the wrong button in the other states.
	$g_checkRetryButton = GUICtrlCreateButton(T('&Retry', '重试(&R)'), 330, 480, 80, 25, $WS_GROUP)
	$g_checkYesButton = GUICtrlCreateButton($g_tYesButton, 416, 480, 80, 25, $WS_GROUP)
	$g_checkNoButton = GUICtrlCreateButton($g_tNoButton, 330, 480, 80, 25, $WS_GROUP)
	$g_checkCloseButton = GUICtrlCreateButton($g_tCloseButton, 416, 480, 80, 25, $WS_GROUP)

	GUICtrlSetTip($g_checkSettingsButton, T('Redefine the configuration, then check for updates again', '重新定义配置，然后重新检查更新'))
	GUICtrlSetTip($g_checkRetryButton, T('Check the repository again with the current configuration', '用当前配置重新检查仓库'))

	ShowCheckBusy()
	GUISetState(@SW_SHOW, $g_checkForm)
	WinActivate($g_checkForm)

	; Let the network layer reach the window while it waits (Close/X and the
	; 10-second deadline are handled there).
	$g_pumpGuiHook = '_CheckPumpHook'

	While True
		; The window is already visible here. The network layer pumps GUI
		; messages, so the window paints and the marquee keeps moving.
		$state = Call($checkFunc)
		If $g_checkTimedOut Then
			Local $secs = $g_checkTimeoutMs / 1000
			LogW('Check stopped after ' & Round(TimerDiff($g_checkStart) / 1000) & 's (timeout)')
			$g_checkDetails = T('The check did not finish within ' & $secs & ' seconds, so it was stopped.', '检查超过 ' & $secs & ' 秒仍未完成，已结束。') & @CRLF & @CRLF & T('Check the network or the repository URL, then try again.', '请检查网络或仓库地址后重试。')
			$state = 'error'
		EndIf
		ShowCheckResult($state)

		; --force skips the confirmation and continues right away, as before.
		If $g_force And $state = 'ok' Then
			$g_pumpGuiHook = ''
			GUIDelete($g_checkForm)
			$g_checkForm = 0
			Return 'yes'
		EndIf

		While True
			$msg = GUIGetMsg()
			If $msg <> 0 Then
				Switch $msg
					Case $GUI_EVENT_CLOSE, $g_checkNoButton, $g_checkCloseButton
						$g_pumpGuiHook = ''
						GUIDelete($g_checkForm)
						$g_checkForm = 0
						Return 'no'
					Case $g_checkYesButton
						$g_pumpGuiHook = ''
						GUIDelete($g_checkForm)
						$g_checkForm = 0
						Return 'yes'
					Case $g_checkSettingsButton
						$g_pumpGuiHook = ''
						GUIDelete($g_checkForm)
						$g_checkForm = 0
						Return 'settings'
					Case $g_checkRetryButton
						ShowCheckBusy()
						ExitLoop
				EndSwitch
			EndIf
		WEnd
	WEnd
EndFunc

; Shown when the configured file name was not found but a close candidate
; exists. A checkbox decides what the Download button uses: unchecked (the
; default) downloads the closest file; ticked downloads the file selected in
; the list. $picked receives the index of the asset to download.
; Returns 'yes', 'settings' or 'no'.
Func ConfirmAsset($configured, $resolved, $matched, $score, $version, $notes, $assets, ByRef $picked)
	Local $form = GUICreate('GitUpdater - ' & GetSoftwareName($g_softwareUrl), $g_winW, $g_winH)
	Local $lblTitle = GUICtrlCreateLabel(T('The configured file name was not found in this release.', '该 Release 中没有配置的文件名。'), 8, 10, 496, 17)
	Local $lblQuestion = GUICtrlCreateLabel(T('Download the closest file, or tick the box to pick another one:', '下载名称最接近的文件，或勾选下面的复选框自行选择：'), 8, 32, 496, 17)
	Local $lblVersion = GUICtrlCreateLabel(T('Available: ', '可用版本：') & $version, 8, 58, 496, 17)
	Local $lblConfigured = GUICtrlCreateLabel(T('Configured file: ', '配置的文件：') & $configured, 8, 80, 496, 17)
	Local $lblResolved = GUICtrlCreateLabel(T('Looked for: ', '查找的文件：') & $resolved, 8, 102, 496, 17)
	Local $lblMatched = GUICtrlCreateLabel(T('Closest file: ', '最接近的文件：') & $matched, 8, 124, 496, 17)
	Local $lblScore = GUICtrlCreateLabel(T('Similarity: ', '相似度：') & Round($score) & ' %', 8, 146, 496, 17)
	GUICtrlSetColor($lblConfigured, 0x0000CC)
	GUICtrlSetFont($lblConfigured, -1, 300)
	GUICtrlSetColor($lblMatched, 0x0000CC)
	GUICtrlSetFont($lblMatched, -1, 300)
	GUICtrlSetColor($lblScore, 0x0000CC)
	GUICtrlSetFont($lblScore, -1, 300)
	Local $chkPick = GUICtrlCreateCheckbox(T('Download the file I select in the list', '下载我在列表中选择的内容'), 8, 172, 496, 17)
	Local $lblFiles = GUICtrlCreateLabel(T('Available files:', '可用文件：'), 8, 196, 496, 17)
	Local $listFiles = GUICtrlCreateList('', 8, 218, 496, 226)
	Local $btnSettings = GUICtrlCreateButton($g_tSettingsButton, 202, 460, 120, 25, $WS_GROUP)
	Local $btnDownload = GUICtrlCreateButton(T('&Download', '下载(&D)'), 416, 460, 80, 25, $WS_GROUP)
	Local $btnCancel = GUICtrlCreateButton($g_tCancelButton, 330, 460, 80, 25, $WS_GROUP)
	Local $msg = 0
	Local $i = 0

	For $i = 0 To UBound($assets) - 1
		GUICtrlSetData($listFiles, $assets[$i][0] & '|')
	Next
	; The list is only usable when the checkbox is ticked. The grey background
	; makes the disabled state obvious at a glance.
	GUICtrlSetState($listFiles, $GUI_DISABLE)
	GUICtrlSetBkColor($listFiles, 0xE1E1E1)

	GUICtrlSetColor($lblQuestion, 0x0000AA)
	GUICtrlSetTip($lblMatched, $matched)
	GUICtrlSetTip($chkPick, T('Unchecked: download the closest file. Ticked: download the file selected in the list.', '不勾选：下载最接近的文件；勾选：下载在列表中选中的文件。'))
	GUICtrlSetTip($btnSettings, T('Redefine the asset file name, then check for updates again', '重新定义资源文件名，然后重新检查更新'))
	GUICtrlSetTip($btnDownload, T('Download the closest file, or the selected file when the box is ticked', '下载最接近的文件；勾选复选框时下载选中的文件'))
	GUISetState(@SW_SHOW, $form)
	WinActivate($form)

	While True
		$msg = GUIGetMsg()
		If $msg <> 0 Then
			Switch $msg
				Case $GUI_EVENT_CLOSE, $btnCancel
					GUIDelete($form)
					Return 'no'
				Case $btnDownload
					$picked = -1
					If GUICtrlRead($chkPick) = $GUI_CHECKED Then
						; Use the file selected in the list. Read the selected
						; text (always matches what the user sees) and resolve
						; it back to the asset index by name.
						Local $selText = StringStripWS(GUICtrlRead($listFiles), 3)
						For $i = 0 To UBound($assets) - 1
							If StringLower($assets[$i][0]) = StringLower($selText) Then
								$picked = $i
								ExitLoop
							EndIf
						Next
						If $picked = -1 Then
							MsgBox($MB_ICONWARNING, 'GitUpdater', T('Please select a file in the list first.', '请先在列表中选择文件。'))
							ContinueLoop
						EndIf
					Else
						; Use the closest file (highest similarity).
						For $i = 0 To UBound($assets) - 1
							If StringLower($assets[$i][0]) = StringLower($matched) Then
								$picked = $i
								ExitLoop
							EndIf
						Next
						If $picked = -1 Then
							MsgBox($MB_ICONWARNING, 'GitUpdater', T('Could not determine which file to download.', '无法确定要下载的文件。'))
							ContinueLoop
						EndIf
					EndIf
					GUIDelete($form)
					Return 'yes'
				Case $chkPick
					; Enable the list and turn it white only while ticked;
					; grey background when disabled.
					If GUICtrlRead($chkPick) = $GUI_CHECKED Then
						GUICtrlSetState($listFiles, $GUI_ENABLE)
						GUICtrlSetBkColor($listFiles, 0xFFFFFF)
					Else
						GUICtrlSetState($listFiles, $GUI_DISABLE)
						GUICtrlSetBkColor($listFiles, 0xE1E1E1)
					EndIf
				Case $btnSettings
					GUIDelete($form)
					Return 'settings'
			EndSwitch
		EndIf
	WEnd
EndFunc

; Shown when the configured file name matches nothing in the release and no
; close candidate exists. The user picks one of the available assets to
; download. $picked receives the index of the selected asset.
; Returns 'yes', 'settings' or 'no'.
Func PickAssetFromList($configured, $resolved, $version, $assets, ByRef $picked)
	Local $form = GUICreate('GitUpdater - ' & GetSoftwareName($g_softwareUrl), $g_winW, $g_winH)
	Local $lblTitle = GUICtrlCreateLabel(T('No release asset matched the configured file name.', '没有找到匹配的资源文件。'), 8, 10, 496, 17)
	Local $lblQuestion = GUICtrlCreateLabel(T('Select a file to download from the list below:', '请在下面的列表中选择一个文件下载：'), 8, 32, 496, 17)
	Local $lblVersion = GUICtrlCreateLabel(T('Available: ', '可用版本：') & $version, 8, 58, 496, 17)
	Local $lblConfigured = GUICtrlCreateLabel(T('Configured file: ', '配置的文件：') & $configured, 8, 80, 496, 17)
	Local $lblResolved = GUICtrlCreateLabel(T('Looked for: ', '查找的文件：') & $resolved, 8, 102, 496, 17)
	Local $lblFiles = GUICtrlCreateLabel(T('Available files:', '可用文件：'), 8, 130, 496, 17)
	Local $listFiles = GUICtrlCreateList('', 8, 152, 496, 292)
	Local $btnSettings = GUICtrlCreateButton($g_tSettingsButton, 202, 460, 120, 25, $WS_GROUP)
	Local $btnDownload = GUICtrlCreateButton(T('&Download', '下载(&D)'), 416, 460, 80, 25, $WS_GROUP)
	Local $btnCancel = GUICtrlCreateButton($g_tCancelButton, 330, 460, 80, 25, $WS_GROUP)
	Local $msg = 0
	Local $i = 0

	For $i = 0 To UBound($assets) - 1
		GUICtrlSetData($listFiles, $assets[$i][0] & '|')
	Next
	GUICtrlSetState($listFiles, $GUI_FOCUS)

	GUICtrlSetColor($lblQuestion, 0x0000AA)
	GUICtrlSetTip($btnSettings, T('Redefine the asset file name, then check for updates again', '重新定义资源文件名，然后重新检查更新'))
	GUICtrlSetTip($btnDownload, T('Download the selected file', '下载选中的文件'))
	GUISetState(@SW_SHOW, $form)
	WinActivate($form)

	While True
		$msg = GUIGetMsg()
		If $msg <> 0 Then
			Switch $msg
				Case $GUI_EVENT_CLOSE, $btnCancel
					GUIDelete($form)
					Return 'no'
				Case $btnDownload
					; Resolve the selected file by its text (always matches what
					; the user sees) back to the asset index by name.
					Local $selText = StringStripWS(GUICtrlRead($listFiles), 3)
					$picked = -1
					For $i = 0 To UBound($assets) - 1
						If StringLower($assets[$i][0]) = StringLower($selText) Then
							$picked = $i
							ExitLoop
						EndIf
					Next
					If $picked = -1 Then
						MsgBox($MB_ICONWARNING, 'GitUpdater', T('Please select a file first.', '请先选择一个文件。'))
						ContinueLoop
					EndIf
					GUIDelete($form)
					Return 'yes'
				Case $btnSettings
					GUIDelete($form)
					Return 'settings'
			EndSwitch
		EndIf
	WEnd
EndFunc

; Opens the settings window from a previous window.
; Returns 'ok' when the values were saved, 'cancel' when they were discarded.
; On 'ok' the caller restarts the check with the new configuration.
Func RedefineSettings()
	If ShowSettings('redefine') = 'cancel' Then
		LogW('Settings canceled')
		Return 'cancel'
	EndIf
	LogW('Configuration saved')
	Return 'ok'
EndFunc

