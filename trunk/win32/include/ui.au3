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
Global $g_repoLinkLastClick = 0      ; TimerInit() of the last link activation
Global $g_urlSubclassProc = 0        ; DllCallback for clickable URLs in edit boxes
Global Const $WM_APP_URLCLICK = 0x8000 + 100

; ---------------------------------------------------------------------------
; Link configuration
;
; Every clickable link in the UI is described by one configuration record and
; created through the helpers below, so adding a link to a window is a single
; call and click handling is uniform everywhere.
;
;   Link style (label links):
;     $g_linkColor / $g_linkUnderline / $g_linkCursor / $g_linkRowH
;   Link text (prefix and tooltip):
;     $g_linkRepoPrefix / $g_linkRepoTip
;   Active links:
;     $g_linkRegistry - one row per live link: [control id, url]. Windows
;     register their links here; _HandleLinkClick dispatches clicks for any
;     registered control, so message loops never compare control ids by hand.
; ---------------------------------------------------------------------------
Global $g_linkColor = 0x0000CC       ; Link text color (blue)
Global $g_linkUnderline = 4          ; GUICtrlSetFont weight: 4 = underline
Global $g_linkCursor = 32649         ; IDC_HAND
Global $g_linkRowH = 17              ; Height of a link row
Global $g_linkRepoPrefix = ''        ; Resolved by SetLanguage; '' = use default
Global $g_linkRepoTip = ''           ; Resolved by SetLanguage; '' = use default
Global $g_linkRegistry[0][2]         ; [control id, url] of every live link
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
			If _HandleLinkClick($msg) Then ContinueLoop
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

; Error message window used instead of MsgBox, so an address inside the text
; can be clicked. Same layout as the other windows; Close ends it.
Func ShowLinkMessage($title, $msg)
	Local $form = GUICreate($title, $g_winW, $g_winH)
	Local $edit = GUICtrlCreateEdit(StringRegExpReplace($msg, "\r?\n", @CRLF), 8, 8, 496, 542, BitOR($ES_MULTILINE, $ES_AUTOVSCROLL, $ES_AUTOHSCROLL, $ES_READONLY, $ES_WANTRETURN, $WS_HSCROLL, $WS_VSCROLL))
	Local $btnClose = GUICtrlCreateButton($g_tCloseButton, 416, 560, 80, 25, $WS_GROUP)
	Local $message = 0

	_EnableEditLinks($edit)
	GUISetState(@SW_SHOW, $form)
	WinActivate($form)
	While True
		$message = GUIGetMsg()
		If $message = $GUI_EVENT_CLOSE Or $message = $btnClose Then ExitLoop
	WEnd
	GUIDelete($form)
	_ClearLinkRegistry()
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
	; Uniform 30px row spacing for all rows.
	Local $lblSoftware = GUICtrlCreateLabel(T('Repository URL:', '仓库地址：'), 8, 23, 496, 16)
	Local $hintSoftware = GUICtrlCreateLabel(T('Example: https://github.com/doublecmd/dcupdater', '示例：https://github.com/doublecmd/dcupdater'), 8, 46, 496, 15)
	Local $edtSoftware = GUICtrlCreateInput($g_softwareUrl, 8, 64, 496, 20)
	Local $lblAsset = GUICtrlCreateLabel(T('Asset file:', '资源文件：'), 8, 103, 496, 16)
	Local $hintAsset1 = GUICtrlCreateLabel(T('Example: dcupdater.zip', '示例：dcupdater.zip'), 8, 126, 496, 15)
	Local $hintAsset2 = GUICtrlCreateLabel(T('With version: dcupdater-[$ver]-win64.zip ([$ver] has no leading v)', '带版本号：dcupdater-[$ver]-win64.zip（[$ver] 不含开头的 v）'), 8, 144, 496, 15)
	Local $edtAsset = GUICtrlCreateInput($g_assetFile, 8, 162, 496, 20)
	Local $chkDelete = GUICtrlCreateCheckbox(T('Delete downloaded archive after extraction', '解压后删除下载的压缩包'), 8, 192, 496, 16)
	Local $chkStrip = GUICtrlCreateCheckbox(T('Strip a single root folder from the archive', '自动去掉压缩包的单层根目录'), 8, 222, 496, 16)
	Local $chkAuto = GUICtrlCreateCheckbox(T('Update automatically after the download finishes', '下载完成后自动更新'), 8, 252, 496, 16)
	; Same layout as the other checkbox + drop-down rows: the text is the
	; checkbox's own label (clicking it toggles the box), and the drop-down
	; starts at x=150 like the accelerator row. The checkbox width stops
	; before the drop-down so the two controls do not overlap.
	Local $chkExe = GUICtrlCreateCheckbox($g_tExtractModeLabel, 8, 282, 138, 16)
	Local $cboExtractMode = GUICtrlCreateCombo('', 150, 280, 160, 200, BitOR($CBS_DROPDOWNLIST, $WS_VSCROLL))
	GUICtrlSetData($cboExtractMode, $g_tExtractModeArchive & '|' & $g_tExtractModeExe, $g_extractMode = 'exe' ? $g_tExtractModeExe : $g_tExtractModeArchive)
	Local $lblExtractPath = GUICtrlCreateLabel('', 8, 312, 496, 16)
	Local $edtExtractPath = GUICtrlCreateInput('', 8, 330, 496, 20)
	Local $chkProxy = GUICtrlCreateCheckbox(T('Use a custom proxy', '使用自定义代理'), 8, 360, 120, 16)
	Local $hintProxy = GUICtrlCreateLabel(T('Protocol: http:// or socks5://', '协议：http:// 或 socks5://'), 130, 362, 200, 14)
	Local $lblProxyAddr = GUICtrlCreateLabel(T('Proxy address:', '代理地址：'), 8, 390, 70, 16)
	Local $edtProxy = GUICtrlCreateInput($g_proxyServer, 82, 388, 422, 20)
	; Width stops before the drop-down (x=150) so the two controls do not
	; overlap: a wider checkbox would repaint over the drop-down on hover.
	Local $chkAccel = GUICtrlCreateCheckbox(T('Use built-in accelerators for download links (faster downloads)', '使用内置加速代理'), 8, 420, 138, 16)
	Local $btnOk = GUICtrlCreateButton($g_tOKButton, 416, 560, 80, 25, $WS_GROUP)
	Local $btnCancel = GUICtrlCreateButton($g_tCancelButton, 330, 560, 80, 25, $WS_GROUP)
	Local $btnHelp = GUICtrlCreateButton($g_tHelpButton, 8, 560, 80, 25, $WS_GROUP)
	Local $msg = 0
	; Tracks the mode currently shown in the dropdown. 'none' (checkbox off)
	; still shows the default dropdown entry "压缩包处理", so it maps to
	; 'archive' for the purpose of swapping input values.
	Local $curMode = ($g_extractMode = 'none') ? 'archive' : $g_extractMode

	; Accelerator options (always visible, no parent/child relation):
	;   - "use built-in accelerators" ticked -> the built-in accelerator
	;     selected in the drop-down below is used;
	;   - "custom accelerator" ticked -> only the custom address is tried;
	;   - both ticked -> the custom one first, then the selected built-in one.
	; The drop-down with the four built-in accelerators sits on the same row
	; as the checkbox (right of it); the gh-proxy.com link is to its right;
	; the custom accelerator is on the next row.

	Local $lblAccelSite = GUICtrlCreateLabel($ACCEL_SITE, 358, 420, 144, 17, $SS_NOTIFY)
	GUICtrlSetColor($lblAccelSite, $g_linkColor)
	GUICtrlSetFont($lblAccelSite, -1, 400, $g_linkUnderline)
	GUICtrlSetCursor($lblAccelSite, $g_linkCursor)
	GUICtrlSetTip($lblAccelSite, $ACCEL_SITE)
	Local $nLink = UBound($g_linkRegistry)
	ReDim $g_linkRegistry[$nLink + 1][2]
	$g_linkRegistry[$nLink][0] = $lblAccelSite
	$g_linkRegistry[$nLink][1] = $ACCEL_SITE
	Local $cboAccel = GUICtrlCreateCombo('', 150, 418, 200, 200, BitOR($CBS_DROPDOWNLIST, $WS_VSCROLL))
	GUICtrlSetData($cboAccel, _AccelJoinList($g_accelDefaults), $g_accelSelected)
	; The input starts at x=150, aligned with the two drop-downs above; the
	; checkbox width stops before it so the controls do not overlap.
	Local $chkAccelCustom = GUICtrlCreateCheckbox(T('Custom accelerator', '自定义加速代理'), 8, 450, 138, 16)
	Local $edtAccelCustom = GUICtrlCreateInput($g_accelCustom, 150, 448, 250, 20)

	GUICtrlSetColor($hintSoftware, 0x666666)
	GUICtrlSetColor($hintAsset1, 0x666666)
	GUICtrlSetColor($hintAsset2, 0x666666)
	GUICtrlSetColor($hintProxy, 0x666666)

	GUICtrlSetTip($edtSoftware, T('Repository URL:' & @CRLF & 'GitHub, Gitea/Forgejo' & @CRLF & '(e.g. https://git.example.com/owner/repo)' & @CRLF & 'or GitLab.' & @CRLF & 'A Releases page URL works too.', '仓库地址：' & @CRLF & '支持 GitHub、Gitea/Forgejo' & @CRLF & '（如 https://git.example.com/owner/repo）' & @CRLF & '和 GitLab；' & @CRLF & '也可以直接粘贴 Releases 页面地址。'))
	GUICtrlSetTip($edtAsset, T('Asset file name.' & @CRLF & '[$ver] = latest version without the leading v' & @CRLF & '(e.g. v0.107.0 -> 0.107.0)' & @CRLF & '[$tag] = full tag.' & @CRLF & 'If the filename contains a v,' & @CRLF & 'write it as TriliumNotes-v[$ver]-....' & @CRLF & 'With a moving tag (e.g. "nightly")' & @CRLF & 'the version is taken from the real' & @CRLF & 'file name, so [$ver] still matches.', '资源文件名。' & @CRLF & '[$ver] = 最新版本号（不含开头的 v）' & @CRLF & '（如 v0.107.0 -> 0.107.0）' & @CRLF & '[$tag] = 完整标签。' & @CRLF & '如果文件名中包含 v' & @CRLF & '（如 TriliumNotes-v0.107.0-...），' & @CRLF & '需要写成 TriliumNotes-v[$ver]-...。' & @CRLF & '滚动标签（如 nightly）下，' & @CRLF & '版本号取自实际文件名，' & @CRLF & '[$ver] 依然可以匹配。'))
	GUICtrlSetTip($chkAuto, T('Ticked: the download is installed right away. Unticked: after the download the window shows a hint and an Update button; click it to install.', '勾选：下载完成后立即解压安装。不勾选：下载完成后窗口显示提示和"更新"按钮，点击后才安装。'))
	GUICtrlSetTip($chkExe, T('Ticked: specify how to extract (archive path or exe embedded package). Unticked: extract everything directly; exe files are download only.', '勾选：指定提取方式（压缩包内路径或 exe 内嵌包）。不勾选：直接全部解压；exe 文件只下载不处理。'))
	GUICtrlSetTip($cboExtractMode, T('Choose the file type to configure: archive or exe installer.', '选择要配置的文件类型：压缩包或 exe 安装包。'))
	; The tip of $edtExtractPath is dynamic: it follows the mode selected in
	; the drop-down (see _SetExtractPathTip below). No tip is set here.
	GUICtrlSetTip($btnHelp, T('Open the help page (help.html) in your browser', '用浏览器打开帮助文件 help.html'))
	GUICtrlSetTip($chkProxy, T('Unchecked: follow the Windows/IE proxy settings. Checked: use the address below.', '不勾选：跟随 Windows/IE 代理设置；勾选：使用下面的地址。'))
	GUICtrlSetTip($edtProxy, T('Proxy address. HTTP: http://127.0.0.1:7890 - SOCKS5: socks5://127.0.0.1:1080', '代理地址。HTTP：http://127.0.0.1:7890；SOCKS5：socks5://127.0.0.1:1080'))
	GUICtrlSetTip($chkAccel, T('Uses the built-in accelerator selected in the drop-down below (one of the four from gh-proxy.com).', '使用下方下拉框选中的内置加速代理（gh-proxy.com 的四个之一）。'))
	GUICtrlSetTip($cboAccel, T('The built-in accelerator to use when "use built-in accelerators" is ticked.', '勾选"使用内置加速代理"时使用的内置加速代理。'))
	GUICtrlSetTip($chkAccelCustom, T('Uses only your own accelerator address (tried first when the built-in option is also ticked). The same format as the built-in ones, e.g. https://gh.example.com/', '只使用自己的加速代理地址（若同时勾选内置加速，则优先尝试）。格式与内置的相同，例如 https://gh.example.com/'))
	GUICtrlSetTip($edtAccelCustom, T('Custom accelerator address, e.g. https://gh.example.com/', '自定义加速代理地址，例如 https://gh.example.com/'))

	If $g_proxyMode = 'manual' Then
		GUICtrlSetState($chkProxy, $GUI_CHECKED)
	Else
		GUICtrlSetState($edtProxy, $GUI_DISABLE)
	EndIf

	If $g_deleteDownloaded = 'yes' Then GUICtrlSetState($chkDelete, $GUI_CHECKED)
	If $g_stripRoot = 'yes' Then GUICtrlSetState($chkStrip, $GUI_CHECKED)
	If $g_autoUpdate = 'yes' Then GUICtrlSetState($chkAuto, $GUI_CHECKED)
	; Extract mode row: checkbox + dropdown + path input. The input shows the
	; value of the selected mode; switching the dropdown swaps the value.
	If $g_extractMode <> 'none' Then GUICtrlSetState($chkExe, $GUI_CHECKED)
	If $g_extractMode = 'exe' Then
		GUICtrlSetData($cboExtractMode, $g_tExtractModeExe)
		GUICtrlSetData($lblExtractPath, T('Embedded package name in exe (default app-64.7z; empty = auto-scan):', 'exe 内嵌包文件名（默认为 app-64.7z，自动扫描）：'))
		GUICtrlSetData($edtExtractPath, $g_exeInnerName)
	Else
		GUICtrlSetData($lblExtractPath, T('Extract path in archive (empty = all):', '指定释放内容路径（默认为空，表示全部）：'))
		GUICtrlSetData($edtExtractPath, $g_binPath)
	EndIf
	_SetExtractPathTip($edtExtractPath, $g_extractMode)
	If $g_extractMode = 'none' Then
		GUICtrlSetState($cboExtractMode, $GUI_DISABLE)
		GUICtrlSetState($lblExtractPath, $GUI_DISABLE)
		GUICtrlSetState($edtExtractPath, $GUI_DISABLE)
	EndIf
	If $g_accelEnabled = 'yes' Then
		GUICtrlSetState($chkAccel, $GUI_CHECKED)
		GUICtrlSetState($cboAccel, $GUI_ENABLE)
	Else
		GUICtrlSetState($cboAccel, $GUI_DISABLE)
	EndIf
	If $g_accelCustomEnabled = 'yes' Then
		GUICtrlSetState($chkAccelCustom, $GUI_CHECKED)
		GUICtrlSetState($edtAccelCustom, $GUI_ENABLE)
	Else
		GUICtrlSetState($edtAccelCustom, $GUI_DISABLE)
	EndIf

	LogW('Settings opened: ' & $mode)
	GUISetState(@SW_SHOW, $form)

	While True
		$msg = GUIGetMsg()
		If $msg <> 0 Then
			If _HandleLinkClick($msg) Then ContinueLoop
			Switch $msg
				Case $GUI_EVENT_CLOSE, $btnCancel
					GUIDelete($form)
					_ClearLinkRegistry()
					Return 'cancel'
				Case $btnHelp
					ShowHelp()
				Case $chkExe
					If GUICtrlRead($chkExe) = $GUI_CHECKED Then
						GUICtrlSetState($cboExtractMode, $GUI_ENABLE)
						GUICtrlSetState($lblExtractPath, $GUI_ENABLE)
						GUICtrlSetState($edtExtractPath, $GUI_ENABLE)
						_SetExtractPathTip($edtExtractPath, $curMode)
					Else
						GUICtrlSetState($cboExtractMode, $GUI_DISABLE)
						GUICtrlSetState($lblExtractPath, $GUI_DISABLE)
						GUICtrlSetState($edtExtractPath, $GUI_DISABLE)
						GUICtrlSetTip($edtExtractPath, '')
					EndIf
				Case $cboExtractMode
					; Save the current input value into the global of the mode
					; being left, then load the value of the newly selected mode.
					Local $selMode = GUICtrlRead($cboExtractMode)
					Local $curVal = StringStripWS(GUICtrlRead($edtExtractPath), 3)
					If $curMode = 'exe' Then
						$g_exeInnerName = $curVal
					Else
						$g_binPath = $curVal
					EndIf
					$curMode = ($selMode = $g_tExtractModeExe) ? 'exe' : 'archive'
					If $curMode = 'exe' Then
						GUICtrlSetData($lblExtractPath, T('Embedded package name in exe (default app-64.7z; empty = auto-scan):', 'exe 内嵌包文件名（默认为 app-64.7z，自动扫描）：'))
						GUICtrlSetData($edtExtractPath, $g_exeInnerName)
					Else
						GUICtrlSetData($lblExtractPath, T('Extract path in archive (empty = all):', '指定释放内容路径（默认为空，表示全部）：'))
						GUICtrlSetData($edtExtractPath, $g_binPath)
					EndIf
					_SetExtractPathTip($edtExtractPath, $curMode)
				Case $chkProxy
					If GUICtrlRead($chkProxy) = $GUI_CHECKED Then
						GUICtrlSetState($edtProxy, $GUI_ENABLE)
					Else
						GUICtrlSetState($edtProxy, $GUI_DISABLE)
					EndIf
				Case $chkAccel
					If GUICtrlRead($chkAccel) = $GUI_CHECKED Then
						GUICtrlSetState($cboAccel, $GUI_ENABLE)
					Else
						GUICtrlSetState($cboAccel, $GUI_DISABLE)
					EndIf
				Case $chkAccelCustom
					If GUICtrlRead($chkAccelCustom) = $GUI_CHECKED Then
						GUICtrlSetState($edtAccelCustom, $GUI_ENABLE)
					Else
						GUICtrlSetState($edtAccelCustom, $GUI_DISABLE)
					EndIf
				Case $btnOk
					If StringStripWS(GUICtrlRead($edtSoftware), 3) = '' Or StringStripWS(GUICtrlRead($edtAsset), 3) = '' Then
						MsgBox($MB_ICONWARNING, 'GitUpdater', T('Please enter the repository URL and asset file.', '请填写仓库地址和资源文件。'))
					ElseIf GUICtrlRead($chkProxy) = $GUI_CHECKED And StringStripWS(GUICtrlRead($edtProxy), 3) = '' Then
						MsgBox($MB_ICONWARNING, 'GitUpdater', T('Please enter the proxy address, e.g. http://127.0.0.1:7890 or socks5://127.0.0.1:1080.', '请填写代理地址，例如 http://127.0.0.1:7890 或 socks5://127.0.0.1:1080。'))
					ElseIf GUICtrlRead($chkAccelCustom) = $GUI_CHECKED And StringStripWS(GUICtrlRead($edtAccelCustom), 3) = '' Then
						MsgBox($MB_ICONWARNING, 'GitUpdater', T('Please enter the custom accelerator address, e.g. https://gh.example.com/', '请填写自定义加速代理地址，例如 https://gh.example.com/'))
					Else
						$g_softwareUrl = StringStripWS(GUICtrlRead($edtSoftware), 3)
						$g_assetFile = StringStripWS(GUICtrlRead($edtAsset), 3)
						$g_deleteDownloaded = CheckboxValue($chkDelete)
						$g_stripRoot = CheckboxValue($chkStrip)
						$g_autoUpdate = CheckboxValue($chkAuto)
						; Extract mode: checkbox off -> 'none' (extract all, exe
						; download only); on -> the dropdown selection. The input
						; value goes to the global of the selected mode.
						Local $pathVal = StringStripWS(GUICtrlRead($edtExtractPath), 3)
						If CheckboxValue($chkExe) = 'no' Then
							$g_extractMode = 'none'
							$g_extractExe = 'no'
							$g_binPath = ''
							$g_exeInnerName = ''
						ElseIf $curMode = 'exe' Then
							$g_extractMode = 'exe'
							$g_extractExe = 'yes'
							$g_exeInnerName = $pathVal
							$g_binPath = ''
						Else
							$g_extractMode = 'archive'
							$g_extractExe = 'no'
							$g_binPath = $pathVal
							$g_exeInnerName = ''
						EndIf
						If GUICtrlRead($chkProxy) = $GUI_CHECKED Then
							$g_proxyMode = 'manual'
						Else
							$g_proxyMode = 'system'
						EndIf
						$g_proxyServer = StringStripWS(GUICtrlRead($edtProxy), 3)
						$g_accelEnabled = CheckboxValue($chkAccel)
						$g_accelSelected = GUICtrlRead($cboAccel)
						$g_accelCustomEnabled = CheckboxValue($chkAccelCustom)
						$g_accelCustom = _AccelNormalize(GUICtrlRead($edtAccelCustom))

						; 确定 = save and return. The caller decides whether to
						; check right away or exit.
						SaveSettings()
						GUIDelete($form)
						_ClearLinkRegistry()
						Return 'ok'
					EndIf
			EndSwitch
		EndIf
	WEnd
EndFunc

; Tooltip of the extract-path input. Follows the mode selected in the
; drop-down: 'archive' shows the in-archive path hint, 'exe' shows the
; embedded-package hint, 'none' (checkbox unticked) clears the tip.
Func _SetExtractPathTip($ctrl, $mode)
	If $mode = 'exe' Then
		GUICtrlSetTip($ctrl, T('Name or wildcard of the embedded package in the exe (empty = auto-scan).', 'exe 内嵌包文件名或通配符（留空 = 自动扫描）。'))
	ElseIf $mode = 'archive' Then
		GUICtrlSetTip($ctrl, T('Path inside the archive (empty = all).', '压缩包内路径（留空 = 全部）。'))
	Else
		GUICtrlSetTip($ctrl, '')
	EndIf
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
	_HandleLinkClick($msg)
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
	_ClearLinkRegistry()
	okExit()
EndFunc

; Status-line text for a finished check: the skip note (releases without
; downloadable assets) comes first, then the state's own hint.
Func _CheckStatusHint($hint)
	If $g_checkSkippedNote = '' Then Return $hint
	Return $g_checkSkippedNote & @CRLF & $hint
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
			GUICtrlSetData($g_checkStatusLabel, _CheckStatusHint(T('Repository or asset changed? Redefine the configuration.', '仓库或资源文件有变化？可以重新定义配置。')))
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
			; Releases without downloadable assets were skipped: tell the
			; user which ones, in the grey status line.
			If $g_checkSkippedNote <> '' Then
				GUICtrlSetColor($g_checkStatusLabel, 0x666666)
				GUICtrlSetData($g_checkStatusLabel, $g_checkSkippedNote)
				GUICtrlSetState($g_checkStatusLabel, $GUI_SHOW)
			EndIf
			; The Close button is visible while checking; the update prompt
			; replaces it with Yes/No.
			GUICtrlSetState($g_checkCloseButton, $GUI_HIDE)
			GUICtrlSetState($g_checkNoButton, $GUI_SHOW)
			GUICtrlSetState($g_checkYesButton, $GUI_SHOW)
			GUICtrlSetState($g_checkYesButton, $GUI_FOCUS)
	EndSwitch
	WinActivate($g_checkForm)
EndFunc

; Width of $text in the font of an existing control (pixels).
Func _CtrlTextWidth($ctrl, $text)
	Local $hWnd = GUICtrlGetHandle($ctrl)
	Local $hFont = GUICtrlSendMsg($ctrl, 0x0031, 0, 0) ; WM_GETFONT
	Local $hDC = DllCall('user32.dll', 'ptr', 'GetDC', 'hwnd', $hWnd)[0]
	Local $hOld = 0
	Local $size = DllStructCreate('long cx;long cy')

	If $hFont <> 0 Then $hOld = DllCall('gdi32.dll', 'ptr', 'SelectObject', 'ptr', $hDC, 'ptr', $hFont)[0]
	DllCall('gdi32.dll', 'bool', 'GetTextExtentPoint32W', 'ptr', $hDC, 'wstr', $text, 'int', StringLen($text), 'struct*', $size)
	If $hOld <> 0 Then DllCall('gdi32.dll', 'ptr', 'SelectObject', 'ptr', $hDC, 'ptr', $hOld)
	DllCall('user32.dll', 'int', 'ReleaseDC', 'hwnd', $hWnd, 'ptr', $hDC)
	Return DllStructGetData($size, 'cx')
EndFunc

; Create a clickable link label from the link configuration and register it in
; $g_linkRegistry, so _HandleLinkClick dispatches its clicks like every other
; link. The prefix is a separate plain label, so only the address itself
; receives clicks. The URL label uses $SS_NOTIFY, which makes a click arrive
; in the message loop as the label's control id; plain labels send no
; notification at all.
; $url: the address to open. $y: the row position. $prefix: text shown before
; the address ('' = the configured repository prefix, see SetLanguage).
Func _CreateRepoLink($url, $y = 36, $prefix = '')
	If $prefix = '' Then $prefix = $g_linkRepoPrefix
	Local $prefixLabel = GUICtrlCreateLabel($prefix, 8, $y, 496, $g_linkRowH)
	Local $width = _CtrlTextWidth($prefixLabel, $prefix)
	If $width <= 0 Then $width = 76
	GUICtrlSetPos($prefixLabel, 8, $y, $width, $g_linkRowH)
	Local $label = GUICtrlCreateLabel($url, 8 + $width, $y, 496 - $width, $g_linkRowH, $SS_NOTIFY)
	GUICtrlSetColor($label, $g_linkColor)
	GUICtrlSetFont($label, -1, 400, $g_linkUnderline)
	GUICtrlSetCursor($label, $g_linkCursor)
	GUICtrlSetTip($label, $url & @CRLF & @CRLF & $g_linkRepoTip)
	; Register the link: one configuration record per live link.
	Local $n = UBound($g_linkRegistry)
	ReDim $g_linkRegistry[$n + 1][2]
	$g_linkRegistry[$n][0] = $label
	$g_linkRegistry[$n][1] = $url
	Return $label
EndFunc

; Dispatch a GUI message against the link registry: when $msg is the control
; id of a registered link, open its URL. Returns True when the message was a
; link click, so callers can skip their own handling. Every window message
; loop and pump hook calls this instead of comparing control ids by hand.
Func _HandleLinkClick($msg)
	Local $i = 0
	For $i = 0 To UBound($g_linkRegistry) - 1
		If $g_linkRegistry[$i][0] = $msg Then
			_OpenUrl($g_linkRegistry[$i][1])
			Return True
		EndIf
	Next
	Return False
EndFunc

; Drop all registered links. Called when a window that owns links is closed,
; so the registry only ever holds the links currently on screen.
Func _ClearLinkRegistry()
	ReDim $g_linkRegistry[0][2]
EndFunc

; Open a link in the default browser. Used by every clickable address in the
; UI, so the debounce also stops the STN_CLICKED/STN_DBLCLK pair of a double
; click from opening two tabs.
Func _OpenUrl($url)
	If $url = '' Then Return
	Local $now = TimerInit()
	If $g_repoLinkLastClick <> 0 And TimerDiff($g_repoLinkLastClick) < 1200 Then Return
	$g_repoLinkLastClick = $now
	; Accept the same shorthand the parser accepts ("owner/repo" means GitHub
	; and a missing scheme means https), so the link also works when the
	; configured value is not a complete URL.
	If Not StringRegExp($url, '(?i)^https?://') Then
		If StringRegExp($url, '^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+') Then
			$url = 'https://github.com/' & $url
		Else
			$url = 'https://' & $url
		EndIf
	EndIf
	LogW('Opening link: ' & $url)
	ShellExecute($url)
EndFunc

; Read-only text boxes (release notes, error details) also show addresses.
; A click on such an address opens it; clicks on ordinary text are ignored.
Func _OpenUrlAtCursor($hEdit)
	If $hEdit = 0 Then Return False

	Local $pt = DllStructCreate('long x;long y')
	DllCall('user32.dll', 'bool', 'GetCursorPos', 'struct*', $pt)
	DllCall('user32.dll', 'bool', 'ScreenToClient', 'hwnd', $hEdit, 'struct*', $pt)
	Local $cx = DllStructGetData($pt, 'x')
	Local $cy = DllStructGetData($pt, 'y')

	; Only a click inside the text area counts. (WindowFromPoint cannot be
	; used here: an IME window can sit above the edit at the cursor point.)
	Local $rect = DllStructCreate('long l;long t;long r;long b')
	DllCall('user32.dll', 'bool', 'GetClientRect', 'hwnd', $hEdit, 'struct*', $rect)
	If $cx < 0 Or $cy < 0 Or $cx >= DllStructGetData($rect, 'r') Or $cy >= DllStructGetData($rect, 'b') Then Return False

	Local $lParam = BitOR(BitAND($cx, 0xFFFF), BitShift(BitAND($cy, 0xFFFF), -16))
	Local $packed = DllCall('user32.dll', 'lresult', 'SendMessageW', 'hwnd', $hEdit, 'uint', 0x00D7, 'wparam', 0, 'lparam', $lParam)[0] ; EM_CHARFROMPOS
	If $packed < 0 Then Return False
	; A multiline edit returns the character index in the low word and the
	; line index in the high word.
	Local $char = BitAND($packed, 0xFFFF)

	Local $len = DllCall('user32.dll', 'lresult', 'SendMessageW', 'hwnd', $hEdit, 'uint', 0x000E, 'wparam', 0, 'lparam', 0)[0] ; WM_GETTEXTLENGTH
	Local $buf = DllStructCreate('wchar[' & ($len + 1) & ']')
	DllCall('user32.dll', 'lresult', 'SendMessageW', 'hwnd', $hEdit, 'uint', 0x000D, 'wparam', $len + 1, 'lparam', DllStructGetPtr($buf)) ; WM_GETTEXT
	Local $text = DllStructGetData($buf, 1)
	If $len = 0 Then Return False
	Local $pos = $char + 1
	If $pos > $len Then $pos = $len

	; Expand to the whitespace-delimited token around the clicked character.
	Local $start = $pos
	While $start > 1 And Not StringRegExp(StringMid($text, $start - 1, 1), '\s')
		$start -= 1
	WEnd
	Local $end = $pos
	While $end <= $len And Not StringRegExp(StringMid($text, $end, 1), '\s')
		$end += 1
	WEnd

	Local $token = StringMid($text, $start, $end - $start)
	Local $m = StringRegExp($token, '(?i)https?://[^\s<>"'']+', 1)
	If @error Then Return False
	Local $url = $m[0]

	; Trailing punctuation usually belongs to the surrounding markdown.
	While StringLen($url) > 0 And StringInStr('.,;:!?)]}>\*_`''"', StringRight($url, 1)) > 0
		$url = StringLeft($url, StringLen($url) - 1)
	WEnd
	If StringLen($url) < 9 Then Return False

	_OpenUrl($url)
	Return True
EndFunc

; Make the addresses in a read-only edit box clickable. The edit is subclassed
; so it can report its own WM_LBUTTONUP; the click is posted to the parent
; window, where _OnEditLinkClick opens the address under the cursor. This is
; needed because a click inside a child edit does not reach the GUI message
; loop otherwise.
Func _EnableEditLinks($ctrl)
	Local $hEdit = GUICtrlGetHandle($ctrl)
	If $hEdit = 0 Then Return

	If $g_urlSubclassProc = 0 Then
		$g_urlSubclassProc = DllCallbackRegister('_EditLinkProc', 'lresult', 'hwnd;uint;wparam;lparam;uint_ptr;dword_ptr')
		GUIRegisterMsg($WM_APP_URLCLICK, '_OnEditLinkClick')
	EndIf
	DllCall('comctl32.dll', 'bool', 'SetWindowSubclass', 'hwnd', $hEdit, 'ptr', DllCallbackGetPtr($g_urlSubclassProc), 'uint_ptr', 1, 'dword_ptr', 0)
EndFunc

Func _EditLinkProc($hWnd, $iMsg, $wParam, $lParam, $iId, $pData)
	If $iMsg = $WM_LBUTTONUP Then
		Local $hParent = DllCall('user32.dll', 'hwnd', 'GetParent', 'hwnd', $hWnd)[0]
		DllCall('user32.dll', 'bool', 'PostMessageW', 'hwnd', $hParent, 'uint', $WM_APP_URLCLICK, 'wparam', $hWnd, 'lparam', 0)
	EndIf
	Return DllCall('comctl32.dll', 'lresult', 'DefSubclassProc', 'hwnd', $hWnd, 'uint', $iMsg, 'wparam', $wParam, 'lparam', $lParam)[0]
EndFunc

Func _OnEditLinkClick($hWnd, $msg, $wParam, $lParam)
	_OpenUrlAtCursor($wParam)
	Return $GUI_RUNDEFMSG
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
	_CreateRepoLink($g_softwareUrl)
	$g_checkCurrentLabel = GUICtrlCreateLabel('', 8, 60, 496, 17)
	$g_checkVersionCtrl = GUICtrlCreateLabel('', 8, 84, 496, 17)
	$g_checkNotesLabel = GUICtrlCreateLabel(T('Release notes:', '更新说明：'), 8, 112, 496, 17)
	$g_checkNotesEdit = GUICtrlCreateEdit('', 8, 134, 496, 366, BitOR($ES_MULTILINE, $ES_AUTOVSCROLL, $ES_AUTOHSCROLL, $ES_READONLY, $ES_WANTRETURN, $WS_HSCROLL, $WS_VSCROLL))
	_EnableEditLinks($g_checkNotesEdit)
	$g_checkStatusLabel = GUICtrlCreateLabel('', 8, 506, 496, 30)
	$g_checkProgress = GUICtrlCreateProgress(8, 542, 496, 10, $PBS_MARQUEE)
	$g_checkSettingsButton = GUICtrlCreateButton($g_tSettingsButton, 202, 560, 120, 25, $WS_GROUP)
	; The accelerator must differ from "Close" (and from "No"): hidden
	; controls still resolve their mnemonic, so a shared letter would trigger
	; the wrong button in the other states.
	$g_checkRetryButton = GUICtrlCreateButton(T('&Retry', '重试(&R)'), 330, 560, 80, 25, $WS_GROUP)
	$g_checkYesButton = GUICtrlCreateButton($g_tYesButton, 416, 560, 80, 25, $WS_GROUP)
	$g_checkNoButton = GUICtrlCreateButton($g_tNoButton, 330, 560, 80, 25, $WS_GROUP)
	$g_checkCloseButton = GUICtrlCreateButton($g_tCloseButton, 416, 560, 80, 25, $WS_GROUP)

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
			_CloseCheckWindow()
			Return 'yes'
		EndIf

		While True
			$msg = GUIGetMsg()
			If $msg <> 0 Then
				If _HandleLinkClick($msg) Then ContinueLoop
				Switch $msg
					Case $GUI_EVENT_CLOSE, $g_checkNoButton, $g_checkCloseButton
						_CloseCheckWindow()
						Return 'no'
					Case $g_checkYesButton
						_CloseCheckWindow()
						Return 'yes'
					Case $g_checkSettingsButton
						_CloseCheckWindow()
						Return 'settings'
					Case $g_checkRetryButton
						ShowCheckBusy()
						ExitLoop
				EndSwitch
			EndIf
		WEnd
	WEnd
EndFunc

; Close the check window: stop the pump hook, destroy the window and drop its
; registered links. Used by every exit path of ShowCheck.
Func _CloseCheckWindow()
	$g_pumpGuiHook = ''
	GUIDelete($g_checkForm)
	$g_checkForm = 0
	_ClearLinkRegistry()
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
	; Matched asset's size from the release API; '' when unknown.
	Local $matchedSize = ''
	For $i = 0 To UBound($assets) - 1
		If StringLower($assets[$i][0]) = StringLower($matched) Then
			$matchedSize = FormatFileSize($assets[$i][2])
			ExitLoop
		EndIf
	Next
	Local $lblMatched = GUICtrlCreateLabel(T('Closest file: ', '最接近的文件：') & $matched & ($matchedSize = '' ? '' : '  (' & $matchedSize & ')'), 8, 124, 496, 17)
	Local $lblScore = GUICtrlCreateLabel(T('Similarity: ', '相似度：') & Round($score) & ' %', 8, 146, 496, 17)
	; The repository address is clickable and opens the repository page.
	_CreateRepoLink($g_softwareUrl, 168)
	GUICtrlSetColor($lblConfigured, 0x0000CC)
	GUICtrlSetFont($lblConfigured, -1, 300)
	GUICtrlSetColor($lblMatched, 0x0000CC)
	GUICtrlSetFont($lblMatched, -1, 300)
	GUICtrlSetColor($lblScore, 0x0000CC)
	GUICtrlSetFont($lblScore, -1, 300)
	Local $chkPick = GUICtrlCreateCheckbox(T('Download the file I select in the list', '下载我在列表中选择的内容'), 8, 194, 496, 17)
	Local $lblFiles = GUICtrlCreateLabel(T('Available files:', '可用文件：'), 8, 218, 496, 17)
	Local $listFiles = GUICtrlCreateList('', 8, 240, 496, 284)
	Local $btnSettings = GUICtrlCreateButton($g_tSettingsButton, 202, 540, 120, 25, $WS_GROUP)
	Local $btnDownload = GUICtrlCreateButton(T('&Download', '下载(&D)'), 416, 540, 80, 25, $WS_GROUP)
	Local $btnCancel = GUICtrlCreateButton($g_tCancelButton, 330, 540, 80, 25, $WS_GROUP)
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
			If _HandleLinkClick($msg) Then ContinueLoop
			Switch $msg
				Case $GUI_EVENT_CLOSE, $btnCancel
					GUIDelete($form)
					_ClearLinkRegistry()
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
					_ClearLinkRegistry()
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
					_ClearLinkRegistry()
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
	Local $listFiles = GUICtrlCreateList('', 8, 152, 496, 372)
	Local $btnSettings = GUICtrlCreateButton($g_tSettingsButton, 202, 540, 120, 25, $WS_GROUP)
	Local $btnDownload = GUICtrlCreateButton(T('&Download', '下载(&D)'), 416, 540, 80, 25, $WS_GROUP)
	Local $btnCancel = GUICtrlCreateButton($g_tCancelButton, 330, 540, 80, 25, $WS_GROUP)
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

