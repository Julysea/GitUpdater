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

; Progress of the settings re-check (see _SettingsProgressTick). The Adlib
; tick can only reach globals, so the control id and the start time live here.
Global $g_settingsProgTimer = 0
Global $g_settingsProgCtrl = 0
; Release JSON fetched by the settings dialog. The recursive Main() reuses it
; instead of fetching again, so no blank gap remains between the dialog and
; the next window.
Global $g_settingsJson = ''

; Adlib tick: fill the settings progress bar in real time (0 -> 100 over
; 2 seconds, capped). Runs while FetchRelease blocks, driven by the GUI
; message pump inside the network layer.
Func _SettingsProgressTick()
	If $g_settingsProgCtrl = 0 Then Return
	Local $pct = Int(TimerDiff($g_settingsProgTimer) / 20)
	If $pct > 100 Then $pct = 100
	GUICtrlSetData($g_settingsProgCtrl, $pct)
EndFunc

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
;         'redefine' : opened from a previous window. The caller returns to it
;                      on 'cancel' and restarts the check on 'ok'.
; The dialog always has two buttons: 确定 saves and returns 'ok',
; 取消 / close discards and returns 'cancel'. Values are only applied on 'ok'.
;
; On 'ok' the new configuration is saved and the release is re-checked right
; here, while the dialog stays open and shows a progress indicator. This keeps
; the window on screen during the (possibly slow) network request instead of
; leaving a blank gap before the next window appears. On failure the dialog
; stays open with an inline error so the configuration can be corrected.
Func ShowSettings($mode = 'initial')
	Local $form = GUICreate(T('GitUpdater Settings', 'GitUpdater 设置'), 520, 570)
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
	Local $btnOk = GUICtrlCreateButton($g_tOKButton, 416, 492, 80, 25, $WS_GROUP)
	Local $btnCancel = GUICtrlCreateButton($g_tCancelButton, 330, 492, 80, 25, $WS_GROUP)
	Local $btnHelp = GUICtrlCreateButton($g_tHelpButton, 8, 492, 80, 25, $WS_GROUP)
	Local $lblBusy = GUICtrlCreateLabel('', 8, 520, 496, 30)
	Local $progBusy = GUICtrlCreateProgress(8, 552, 496, 12, $PBS_MARQUEE)
	Local $msg = 0
	Local $inputs[10] = [$edtSoftware, $edtAsset, $chkDelete, $chkStrip, $chkAuto, $edtBinPath, $chkProxy, $edtProxy, $edtLog, $btnHelp]
	Local $i = 0

	GUICtrlSetColor($hintSoftware, 0x666666)
	GUICtrlSetColor($hintAsset1, 0x666666)
	GUICtrlSetColor($hintAsset2, 0x666666)
	GUICtrlSetColor($lblArchiveFormats, 0x666666)
	GUICtrlSetColor($hintProxy, 0x666666)
	GUICtrlSetColor($lblBusy, 0x0000AA)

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

	; The busy indicator is hidden until the first 'ok'.
	GUICtrlSetState($lblBusy, $GUI_HIDE)
	GUICtrlSetState($progBusy, $GUI_HIDE)

	LogW('Settings opened: ' & $mode)
	GUISetState(@SW_SHOW, $form)

	; Outer loop: message loop -> apply -> save -> re-check. A failed
	; re-check returns here so the user can correct the values in place.
	Local $retry = True
	While $retry
		$retry = False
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
							ExitLoop
						EndIf
				EndSwitch
			EndIf
		WEnd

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

		; 确定 = save and return. The caller decides whether to continue or exit.
		SaveSettings()

		; Re-check the new configuration right here, with the dialog still open
		; and a progress indicator visible. Without this the dialog would close
		; first and the (possibly slow) release check would run with no window at
		; all, leaving a blank gap of one to tens of seconds.
		For $i = 0 To UBound($inputs) - 1
			GUICtrlSetState($inputs[$i], $GUI_DISABLE)
		Next
		GUICtrlSetState($btnOk, $GUI_DISABLE)
		GUICtrlSetState($btnCancel, $GUI_DISABLE)
		GUICtrlSetColor($lblBusy, 0x0000AA)
		GUICtrlSetData($lblBusy, T('Saving configuration, checking the repository...', '正在保存配置并检查仓库...'))
		GUICtrlSetState($lblBusy, $GUI_SHOW)
		GUICtrlSetState($progBusy, $GUI_SHOW)
		GUICtrlSendMsg($progBusy, $PBM_SETMARQUEE, 0, 0)
		GUICtrlSetData($progBusy, 0)
		GUISetState(@SW_DISABLE, $form)

		; The bar fills 0 -> 100 over 2 seconds. A fast check must not make the
		; bar flash by: wait until the animation finished before closing. A slow
		; check keeps the bar moving in real time (elapsed / 2 s, capped at 100)
		; so the user sees that work is still happening. The tick runs while the
		; fetch blocks, driven by the GUI message pump inside the network layer.
		$g_settingsProgCtrl = $progBusy
		$g_settingsProgTimer = TimerInit()
		AdlibRegister('_SettingsProgressTick', 50)

		Local $json = FetchRelease()
		Local $errCode = @error
		Local $httpStatus = @extended

		AdlibUnRegister('_SettingsProgressTick')
		$g_settingsProgCtrl = 0
		; Finish the animation: a fast check still shows the full 0 -> 100 run.
		While TimerDiff($g_settingsProgTimer) < 2000
			GUICtrlSetData($progBusy, Int(TimerDiff($g_settingsProgTimer) / 20))
			Sleep(30)
		WEnd
		GUICtrlSetData($progBusy, 100)
		Sleep(150)

		GUISetState(@SW_ENABLE, $form)

		If Not $errCode Then
			; Hand the fetched release to the caller so the next check does not
			; repeat the network request (no blank gap before the next window).
			$g_settingsJson = $json
			GUIDelete($form)
			Return 'ok'
		EndIf

		; Failed: keep the dialog open, show the reason inline and let the user
		; correct the configuration. The error text mirrors the standalone error
		; dialog used on the first check.
		For $i = 0 To UBound($inputs) - 1
			GUICtrlSetState($inputs[$i], $GUI_ENABLE)
		Next
		GUICtrlSetState($btnOk, $GUI_ENABLE)
		GUICtrlSetState($btnCancel, $GUI_ENABLE)
		If $g_proxyMode <> 'manual' Then GUICtrlSetState($edtProxy, $GUI_DISABLE)

		Local $errorMsg = T('Could not read release information:', '无法获取 Release 信息：') & $g_softwareUrl
		If $httpStatus > 0 Then
			$errorMsg &= @CRLF & T('HTTP Status: ', 'HTTP 状态：') & $httpStatus
		ElseIf $g_netLastError <> '' Then
			$errorMsg &= @CRLF & T('Reason: ', '原因：') & $g_netLastError
		EndIf
		GUICtrlSetColor($lblBusy, 0xCC0000)
		GUICtrlSetData($lblBusy, $errorMsg)
		GUICtrlSetState($progBusy, $GUI_HIDE)
		WinActivate($form)
		LogW('[ERROR] Settings re-check failed: ' & $errorMsg)
		$retry = True
	WEnd
EndFunc

; The single release window. It is used for both a new release and the
; "already up to date" case, so there is no separate window for the latter.
; $upToDate = True shows the header, the repository, one "latest version" line
; and the hint that the configuration can be redefined; the Yes/No buttons are
; replaced by Close, so the function returns 'no' when the window is closed.
; $upToDate = False shows the installed/available versions and the release
; notes with Yes/No buttons.
; Returns 'yes' (update/download), 'settings' or 'no' (close or decline).
Func ShowRelease($repo, $current, $version, $notes, $upToDate = False)
	Local $form = GUICreate('GitUpdater - ' & GetSoftwareName($repo), 520, 500)
	Local $lblTitle = 0
	Local $lblVersion = 0
	Local $lblHint = 0
	Local $btnYes = 0
	Local $btnNo = 0
	Local $btnClose = 0
	Local $msg = 0

	If $upToDate Then
		$lblTitle = GUICtrlCreateLabel(T('You already have the latest version.', '当前已是最新版本。'), 8, 10, 496, 17)
		GUICtrlCreateLabel(T('Repository: ', '仓库：') & $repo, 8, 36, 496, 17)
		$lblVersion = GUICtrlCreateLabel(T('Latest version: ', '最新版本：') & $version, 8, 60, 496, 17)
		$lblHint = GUICtrlCreateLabel(T('Repository or asset changed? Redefine the configuration.', '仓库或资源文件有变化？可以重新定义配置。'), 8, 84, 496, 17)
	Else
		$lblTitle = GUICtrlCreateLabel(T('A new version is available.', '发现新版本。'), 8, 10, 496, 17)
		GUICtrlCreateLabel(T('Repository: ', '仓库：') & $repo, 8, 36, 496, 17)
		GUICtrlCreateLabel(T('Installed: ', '当前版本：') & $current, 8, 60, 496, 17)
		$lblVersion = GUICtrlCreateLabel(T('Available: ', '可用版本：') & $version, 8, 84, 496, 17)
	EndIf
	GUICtrlCreateLabel(T('Release notes:', '更新内容：'), 8, 112, 496, 17)
	GUICtrlCreateEdit(PrepareNotes($notes), 8, 134, 496, 300, BitOR($ES_MULTILINE, $ES_AUTOVSCROLL, $ES_AUTOHSCROLL, $ES_READONLY, $ES_WANTRETURN, $WS_HSCROLL, $WS_VSCROLL))
	Local $btnSettings = GUICtrlCreateButton($g_tSettingsButton, 202, 450, 120, 25, $WS_GROUP)
	If $upToDate Then
		$btnClose = GUICtrlCreateButton($g_tCloseButton, 416, 450, 80, 25, $WS_GROUP)
	Else
		$btnYes = GUICtrlCreateButton($g_tYesButton, 416, 450, 80, 25, $WS_GROUP)
		$btnNo = GUICtrlCreateButton($g_tNoButton, 330, 450, 80, 25, $WS_GROUP)
	EndIf

	If $upToDate Then
		; The "already up to date" state is good news, so its status lines are
		; green; the hint stays grey.
		GUICtrlSetColor($lblTitle, 0x008000)
		GUICtrlSetColor($lblVersion, 0x008000)
		GUICtrlSetColor($lblHint, 0x666666)
	EndIf
	GUICtrlSetTip($btnSettings, T('Redefine the configuration, then check for updates again', '重新定义配置，然后重新检查更新'))
	If $upToDate Then
		GUICtrlSetState($btnClose, $GUI_FOCUS)
	Else
		GUICtrlSetState($btnYes, $GUI_FOCUS)
	EndIf
	GUISetState(@SW_SHOW, $form)
	WinActivate($form)

	While True
		$msg = GUIGetMsg()
		If $msg <> 0 Then
			Switch $msg
				Case $GUI_EVENT_CLOSE, $btnNo, $btnClose
					GUIDelete($form)
					Return 'no'
				Case $btnYes
					GUIDelete($form)
					Return 'yes'
				Case $btnSettings
					GUIDelete($form)
					Return 'settings'
			EndSwitch
		EndIf
	WEnd
EndFunc

; Shown when the configured file name was not found but a close candidate
; exists. A checkbox decides what the Download button uses: unchecked (the
; default) downloads the closest file; ticked downloads the file selected in
; the list. $picked receives the index of the asset to download.
; Returns 'yes', 'settings' or 'no'.
Func ConfirmAsset($configured, $resolved, $matched, $score, $version, $notes, $assets, ByRef $picked)
	Local $form = GUICreate('GitUpdater - ' & GetSoftwareName($g_softwareUrl), 520, 520)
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
	Local $form = GUICreate('GitUpdater - ' & GetSoftwareName($g_softwareUrl), 520, 520)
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
; The caller decides whether to go back to its window or restart the check.
Func RedefineSettings()
	If ShowSettings('redefine') = 'cancel' Then
		LogW('Settings canceled, returning to the previous window')
		Return 'cancel'
	EndIf
	; The configuration may have changed, so ask again on the next check.
	$g_updateApproved = False
	LogW('Configuration saved, returning to the previous window')
	Return 'ok'
EndFunc

