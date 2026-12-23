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
Global $g_linkRowH = 20              ; Height of a link row (label height)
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

; ---------------------------------------------------------------------------
; Window helpers (UI_SPEC 1/3): every window applies the uniform font once
; after creation and carries the application icon.
; ---------------------------------------------------------------------------

; Apply the uniform window font (UI_SPEC 1): Microsoft YaHei 10pt, weight
; 400, set once per window. Controls never set their own font family or
; size; links only add the underline attribute on top of this font.
Func _ApplyWindowFont($form)
	GUISetFont($g_fontSize, $g_fontWeight, 0, $g_fontName, $form)
EndFunc

; Set the application icon on a window: load it from the exe resource, fall
; back to gitupdater.ico next to the exe (UI_SPEC 3). LoadIconW/LoadImageW
; live in user32.dll.
Func _ApplyWindowIcon($form)
	Local $hIcon = DllCall('user32.dll', 'handle', 'LoadIconW', 'hwnd', 0, 'wstr', $g_appName)[0]
	If $hIcon = 0 Then
		Local $ico = $g_workingDir & 'gitupdater.ico'
		If FileExists($ico) Then $hIcon = DllCall('user32.dll', 'handle', 'LoadImageW', 'hwnd', 0, 'wstr', $ico, 'uint', 1, 'int', 0, 'int', 0, 'uint', 0)[0]
	EndIf
	If $hIcon <> 0 Then
		DllCall('user32.dll', 'lresult', 'SendMessageW', 'hwnd', $form, 'uint', 0x0080, 'wparam', 1, 'lparam', $hIcon) ; WM_SETICON, ICON_BIG
		DllCall('user32.dll', 'lresult', 'SendMessageW', 'hwnd', $form, 'uint', 0x0080, 'wparam', 0, 'lparam', $hIcon) ; WM_SETICON, ICON_SMALL
	EndIf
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
		MsgBox($MB_ICONWARNING, $g_appName, T('Help file not found:', '未找到帮助文件：') & @CRLF & @CRLF & $file)
		Return
	EndIf
	LogW('Opening help: ' & $file)
	ShellExecute($file)
EndFunc

; Error message window used instead of MsgBox, so an address inside the text
; can be clicked. Same layout as the other windows; Close ends it.
;
; -- Layout (520x600) -------------------------------------------------------
;  12  12  message edit (496x532)
; 422 558  close button (86x30, bottom right)
; ---------------------------------------------------------------------------
Func ShowLinkMessage($title, $msg)
	Local $form = GUICreate($title, $g_winW, $g_winH)
	_ApplyWindowFont($form)
	_ApplyWindowIcon($form)
	Local $edit = GUICtrlCreateEdit(StringRegExpReplace($msg, "\r?\n", @CRLF), $g_margin, $g_margin, $g_contentW, 532, BitOR($ES_MULTILINE, $ES_AUTOVSCROLL, $ES_AUTOHSCROLL, $ES_READONLY, $ES_WANTRETURN, $WS_HSCROLL, $WS_VSCROLL))
	Local $btnClose = GUICtrlCreateButton($g_tCloseButton, $g_winW - $g_margin - $g_msgBtnW, $g_winH - $g_margin - $g_btnH, $g_msgBtnW, $g_btnH, $WS_GROUP)
	Local $message = 0

	GUICtrlSetTip($btnClose, T('Close this window', '关闭本窗口'))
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
;
; -- Layout (520x600, margin 12, content 496) -------------------------------
;  12  12  repository label (496x20)
;  12  36  repository example hint (496x20, grey)
;  12  60  repository input (496x26)
;  12  92  asset label (496x20)
;  12 116  asset example hint (496x20, grey)
;  12 140  asset version hint (496x20, grey)
;  12 164  asset input (496x26)
;  12 196  delete-archive checkbox (496x22)
;  12 222  strip-root checkbox (496x22)
;  12 248  auto-update checkbox (496x22)
;  12 280  extract checkbox (170x22) + mode drop-down (186, 278, 190x24)
;  12 312  extract path label (496x20)
;  12 336  extract path input (496x26)
;  12 374  check-proxy checkbox (170x22) + protocol hint (186, 376, 322x20, grey)
;  12 406  proxy address label (496x20)
;  12 430  proxy address input (496x26)
;  12 558  help button (120x30)
; 294 558  cancel button (120x30)
; 422 558  ok button (86x30, right edge)
; ---------------------------------------------------------------------------
Func ShowSettings($mode = 'initial')
	Local $form = GUICreate(T('GitUpdater Settings', 'GitUpdater 设置'), $g_winW, $g_winH)
	_ApplyWindowFont($form)
	_ApplyWindowIcon($form)
	Local $lblSoftware = GUICtrlCreateLabel(T('Repository URL', '仓库地址') & $g_tColon, $g_margin, 12, $g_contentW, 20)
	Local $hintSoftware = GUICtrlCreateLabel(T('Example: https://github.com/doublecmd/dcupdater', '示例：https://github.com/doublecmd/dcupdater'), $g_margin, 36, $g_contentW, 20)
	Local $edtSoftware = GUICtrlCreateInput($g_softwareUrl, $g_margin, 60, $g_contentW, 26)
	Local $lblAsset = GUICtrlCreateLabel(T('Asset file', '资源文件') & $g_tColon, $g_margin, 92, $g_contentW, 20)
	Local $hintAsset1 = GUICtrlCreateLabel(T('Example: dcupdater.zip', '示例：dcupdater.zip'), $g_margin, 116, $g_contentW, 20)
	Local $hintAsset2 = GUICtrlCreateLabel(T('With version: dcupdater-[$ver]-win64.zip ([$ver] has no leading v)', '带版本号：dcupdater-[$ver]-win64.zip（[$ver] 不含开头的 v）'), $g_margin, 140, $g_contentW, 20)
	Local $edtAsset = GUICtrlCreateInput($g_assetFile, $g_margin, 164, $g_contentW, 26)
	Local $chkDelete = GUICtrlCreateCheckbox(T('Delete the archive after extraction', '解压后删除压缩包'), $g_margin, 196, $g_contentW, 22)
	Local $chkStrip = GUICtrlCreateCheckbox(T('Strip a single root folder', '自动去掉单层根目录'), $g_margin, 222, $g_contentW, 22)
	Local $chkAuto = GUICtrlCreateCheckbox(T('Update automatically after download', '下载完成后自动更新'), $g_margin, 248, $g_contentW, 22)
	; Extract mode row: checkbox (170 column) + drop-down from x=186. The
	; checkbox text is its own label (clicking it toggles the box); the
	; drop-down is selection-only ($CBS_DROPDOWNLIST).
	Local $chkExe = GUICtrlCreateCheckbox($g_tExtractModeLabel, $g_margin, 280, $g_chkW, 22)
	Local $cboExtractMode = GUICtrlCreateCombo('', $g_chkRightX, 278, 190, 200, BitOR($CBS_DROPDOWNLIST, $WS_VSCROLL))
	GUICtrlSetData($cboExtractMode, $g_tExtractModeArchive & '|' & $g_tExtractModeExe, $g_extractMode = 'exe' ? $g_tExtractModeExe : $g_tExtractModeArchive)
	Local $lblExtractPath = GUICtrlCreateLabel('', $g_margin, 312, $g_contentW, 20)
	Local $edtExtractPath = GUICtrlCreateInput('', $g_margin, 336, $g_contentW, 26)
	; Update-check proxy: the check is a small API request where only
	; connectivity matters. Download proxy/accelerator settings live in the
	; download window (they are only needed at download time).
	Local $chkProxy = GUICtrlCreateCheckbox($g_tCheckProxyLabel, $g_margin, 374, $g_chkW, 22)
	Local $hintProxy = GUICtrlCreateLabel(T('Protocol: http:// or socks5://', '协议：http:// 或 socks5://'), $g_chkRightX, 376, 322, 20)
	Local $lblProxyAddr = GUICtrlCreateLabel(T('Proxy address', '代理地址') & $g_tColon, $g_margin, 406, $g_contentW, 20)
	Local $edtProxy = GUICtrlCreateInput($g_checkProxyServer, $g_margin, 430, $g_contentW, 26)
	Local $btnOk = GUICtrlCreateButton($g_tOKButton, $g_winW - $g_margin - $g_msgBtnW, $g_winH - $g_margin - $g_btnH, $g_msgBtnW, $g_btnH, $WS_GROUP)
	Local $btnCancel = GUICtrlCreateButton($g_tCancelButton, $g_winW - $g_margin - $g_btnW - 6 - $g_btnW, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	Local $btnHelp = GUICtrlCreateButton($g_tHelpButton, $g_margin, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	Local $msg = 0
	; Tracks the mode currently shown in the dropdown. 'none' (checkbox off)
	; still shows the default dropdown entry "压缩包处理", so it maps to
	; 'archive' for the purpose of swapping input values.
	Local $curMode = ($g_extractMode = 'none') ? 'archive' : $g_extractMode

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
	GUICtrlSetTip($chkProxy, T('Use a proxy for the update check (a small API request; only connectivity matters). Unchecked: direct connection.', '更新检测使用的网络代理（小数据量的 API 请求，只要通就行）。不勾选：直连。'))
	GUICtrlSetTip($edtProxy, T('Proxy address. HTTP: http://127.0.0.1:7890 - SOCKS5: socks5://127.0.0.1:1080', '代理地址。HTTP：http://127.0.0.1:7890；SOCKS5：socks5://127.0.0.1:1080'))
	GUICtrlSetTip($btnOk, T('Save the settings', '保存设置'))
	GUICtrlSetTip($btnCancel, T('Discard the changes', '放弃修改'))

	If $g_checkProxyEnabled = 'yes' Then
		GUICtrlSetState($chkProxy, $GUI_CHECKED)
		GUICtrlSetState($edtProxy, $GUI_ENABLE)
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
		GUICtrlSetData($lblExtractPath, T('Embedded package name in exe (default app-64.7z; empty = auto-scan)', 'exe 内嵌包文件名（默认为 app-64.7z，自动扫描）') & $g_tColon)
		GUICtrlSetData($edtExtractPath, $g_exeInnerName)
	Else
		GUICtrlSetData($lblExtractPath, T('Extract path in archive (empty = all)', '指定释放内容路径（默认为空，表示全部）') & $g_tColon)
		GUICtrlSetData($edtExtractPath, $g_binPath)
	EndIf
	_SetExtractPathTip($edtExtractPath, $g_extractMode)
	If $g_extractMode = 'none' Then
		GUICtrlSetState($cboExtractMode, $GUI_DISABLE)
		GUICtrlSetState($lblExtractPath, $GUI_DISABLE)
		GUICtrlSetState($edtExtractPath, $GUI_DISABLE)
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
						GUICtrlSetData($lblExtractPath, T('Embedded package name in exe (default app-64.7z; empty = auto-scan)', 'exe 内嵌包文件名（默认为 app-64.7z，自动扫描）') & $g_tColon)
						GUICtrlSetData($edtExtractPath, $g_exeInnerName)
					Else
						GUICtrlSetData($lblExtractPath, T('Extract path in archive (empty = all)', '指定释放内容路径（默认为空，表示全部）') & $g_tColon)
						GUICtrlSetData($edtExtractPath, $g_binPath)
					EndIf
					_SetExtractPathTip($edtExtractPath, $curMode)
				Case $chkProxy
					If GUICtrlRead($chkProxy) = $GUI_CHECKED Then
						GUICtrlSetState($edtProxy, $GUI_ENABLE)
					Else
						GUICtrlSetState($edtProxy, $GUI_DISABLE)
					EndIf
				Case $btnOk
					If StringStripWS(GUICtrlRead($edtSoftware), 3) = '' Or StringStripWS(GUICtrlRead($edtAsset), 3) = '' Then
						MsgBox($MB_ICONWARNING, $g_appName, T('Please enter the repository URL and asset file.', '请填写仓库地址和资源文件。'))
					ElseIf GUICtrlRead($chkProxy) = $GUI_CHECKED And StringStripWS(GUICtrlRead($edtProxy), 3) = '' Then
						MsgBox($MB_ICONWARNING, $g_appName, T('Please enter the proxy address, e.g. http://127.0.0.1:7890 or socks5://127.0.0.1:1080.', '请填写代理地址，例如 http://127.0.0.1:7890 或 socks5://127.0.0.1:1080。'))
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
						; Update-check proxy (the download proxy/accelerator
						; settings live in the download window).
						$g_checkProxyEnabled = CheckboxValue($chkProxy)
						$g_checkProxyServer = StringStripWS(GUICtrlRead($edtProxy), 3)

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
	; The title is a status line: status blue in every state (UI_SPEC 2).
	GUICtrlSetColor($g_checkTitleLabel, 0x0000AA)
	GUICtrlSetData($g_checkTitleLabel, $g_tCheckingLabel)
	GUICtrlSetState($g_checkStatusLabel, $GUI_SHOW)
	GUICtrlSetColor($g_checkStatusLabel, 0x666666)
	GUICtrlSetData($g_checkStatusLabel, T('Starting the check...', '正在开始检查...'))
	GUICtrlSetState($g_checkNotesEdit, $GUI_SHOW)
	GUICtrlSetData($g_checkNotesLabel, T('Release notes', '更新说明') & $g_tColon)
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
			GUICtrlSetColor($g_checkTitleLabel, 0x0000AA)
			GUICtrlSetData($g_checkTitleLabel, $g_tCheckFailedLabel)
			GUICtrlSetData($g_checkNotesLabel, T('Details', '详细信息') & $g_tColon)
			GUICtrlSetData($g_checkNotesEdit, PrepareNotes($g_checkDetails))
			GUICtrlSetState($g_checkRetryButton, $GUI_SHOW)
			GUICtrlSetState($g_checkCloseButton, $GUI_SHOW)
			GUICtrlSetState($g_checkCloseButton, $GUI_FOCUS)
		Case 'uptodate'
			; Status blue like every other state; the hint stays grey.
			GUICtrlSetColor($g_checkTitleLabel, 0x0000AA)
			GUICtrlSetData($g_checkTitleLabel, $g_tUpToDateLabel)
			GUICtrlSetData($g_checkNotesLabel, T('Release notes', '更新说明') & $g_tColon)
			GUICtrlSetData($g_checkNotesEdit, PrepareNotes($g_checkReleaseBody))
			GUICtrlSetData($g_checkVersionCtrl, T('Latest version', '最新版本') & $g_tColon & $g_checkVersionLabel)
			GUICtrlSetState($g_checkVersionCtrl, $GUI_SHOW)
			GUICtrlSetColor($g_checkStatusLabel, 0x666666)
			GUICtrlSetData($g_checkStatusLabel, _CheckStatusHint(T('Repository or asset changed? Redefine the configuration.', '仓库或资源文件有变化？可以重新定义配置。')))
			GUICtrlSetState($g_checkStatusLabel, $GUI_SHOW)
			GUICtrlSetState($g_checkCloseButton, $GUI_SHOW)
			GUICtrlSetState($g_checkCloseButton, $GUI_FOCUS)
		Case Else
			GUICtrlSetColor($g_checkTitleLabel, 0x0000AA)
			GUICtrlSetData($g_checkTitleLabel, $g_tNewVersionLabel)
			GUICtrlSetData($g_checkNotesLabel, T('Release notes', '更新说明') & $g_tColon)
			GUICtrlSetData($g_checkNotesEdit, PrepareNotes($g_checkReleaseBody))
			GUICtrlSetData($g_checkCurrentLabel, T('Installed', '当前版本') & $g_tColon & $g_checkCurrent)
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
	Local $prefixLabel = GUICtrlCreateLabel($prefix, $g_margin, $y, $g_contentW, $g_linkRowH)
	Local $width = _CtrlTextWidth($prefixLabel, $prefix)
	If $width <= 0 Then $width = 76
	GUICtrlSetPos($prefixLabel, $g_margin, $y, $width, $g_linkRowH)
	Local $label = GUICtrlCreateLabel($url, $g_margin + $width, $y, $g_contentW - $width, $g_linkRowH, $SS_NOTIFY)
	GUICtrlSetColor($label, $g_linkColor)
	; Same font family and size as the window font, underline only (UI_SPEC 1).
	GUICtrlSetFont($label, $g_fontSize, $g_fontWeight, $g_linkUnderline)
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

; Read-only text boxes (error details) also show addresses.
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
;
; -- Layout (520x600, margin 12, content 496) -------------------------------
;  12  12  title label (496x20)
;  12  36  repository link row (prefix + address, 20)
;  12  64  installed version label (496x20, conditional)
;  12  88  available version label (496x20, conditional)
;  12 116  release notes label (496x20)
;  12 140  release notes edit (496x340)
;  12 488  status label (496x40, grey/blue)
;  12 532  marquee progress (496x18, conditional)
;  12 558  settings button (120x30, conditional)
; 138 558  retry button (120x30, conditional)
; 294 558  no button (120x30, conditional)
; 422 558  yes / close button (86x30, conditional)
; ---------------------------------------------------------------------------
Func ShowCheck($checkFunc)
	Local $msg = 0
	Local $state = ''
	Local $name = GetSoftwareName($g_softwareUrl)

	; The URL may be wrong; the check reports that inside the window, so the
	; title needs a fallback instead of ending with a bare dash.
	If $name = '' Then $name = $g_appName
	$g_checkForm = GUICreate($g_appName & ' - ' & $name, $g_winW, $g_winH)
	_ApplyWindowFont($g_checkForm)
	_ApplyWindowIcon($g_checkForm)
	$g_checkTitleLabel = GUICtrlCreateLabel('', $g_margin, 12, $g_contentW, 20)
	_CreateRepoLink($g_softwareUrl, 36)
	$g_checkCurrentLabel = GUICtrlCreateLabel('', $g_margin, 64, $g_contentW, 20)
	$g_checkVersionCtrl = GUICtrlCreateLabel('', $g_margin, 88, $g_contentW, 20)
	$g_checkNotesLabel = GUICtrlCreateLabel(T('Release notes', '更新说明') & $g_tColon, $g_margin, 116, $g_contentW, 20)
	; The release notes stay plain text: addresses inside them are not clickable.
	$g_checkNotesEdit = GUICtrlCreateEdit('', $g_margin, 140, $g_contentW, 340, BitOR($ES_MULTILINE, $ES_AUTOVSCROLL, $ES_AUTOHSCROLL, $ES_READONLY, $ES_WANTRETURN, $WS_HSCROLL, $WS_VSCROLL))
	$g_checkStatusLabel = GUICtrlCreateLabel('', $g_margin, 488, $g_contentW, 40)
	$g_checkProgress = GUICtrlCreateProgress($g_margin, 532, $g_contentW, 18, $PBS_MARQUEE)
	$g_checkSettingsButton = GUICtrlCreateButton($g_tSettingsButton, $g_margin, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	; The accelerator must differ from "Close" (and from "No"): hidden
	; controls still resolve their mnemonic, so a shared letter would trigger
	; the wrong button in the other states.
	$g_checkRetryButton = GUICtrlCreateButton(T('&Retry', '重试(&R)'), 138, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	$g_checkYesButton = GUICtrlCreateButton($g_tYesButton, $g_winW - $g_margin - $g_msgBtnW, $g_winH - $g_margin - $g_btnH, $g_msgBtnW, $g_btnH, $WS_GROUP)
	$g_checkNoButton = GUICtrlCreateButton($g_tNoButton, 294, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	$g_checkCloseButton = GUICtrlCreateButton($g_tCloseButton, $g_winW - $g_margin - $g_msgBtnW, $g_winH - $g_margin - $g_btnH, $g_msgBtnW, $g_btnH, $WS_GROUP)

	GUICtrlSetTip($g_checkSettingsButton, T('Redefine the configuration, then check for updates again', '重新定义配置，然后重新检查更新'))
	GUICtrlSetTip($g_checkRetryButton, T('Check the repository again with the current configuration', '用当前配置重新检查仓库'))
	GUICtrlSetTip($g_checkYesButton, T('Start the update', '开始更新'))
	GUICtrlSetTip($g_checkNoButton, T('Do not update', '不更新'))
	GUICtrlSetTip($g_checkCloseButton, T('Close the window', '关闭窗口'))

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
;
; -- Layout (520x600, margin 12, content 496) -------------------------------
;  12  12  title label (496x20)
;  12  36  question label (496x20, status blue)
;  12  64  available version label (496x20)
;  12  88  configured file label (496x20)
;  12 112  looked-for file label (496x20)
;  12 136  closest file label (496x20)
;  12 160  similarity label (496x20)
;  12 184  repository link row (20)
;  12 212  pick checkbox (496x22)
;  12 244  available files label (496x20)
;  12 268  file list (496x274)
;  12 558  settings button (120x30)
; 294 558  cancel button (120x30)
; 422 558  download button (86x30, right edge)
; ---------------------------------------------------------------------------
Func ConfirmAsset($configured, $resolved, $matched, $score, $version, $notes, $assets, ByRef $picked)
	Local $form = GUICreate($g_appName & ' - ' & GetSoftwareName($g_softwareUrl), $g_winW, $g_winH)
	_ApplyWindowFont($form)
	_ApplyWindowIcon($form)
	Local $lblTitle = GUICtrlCreateLabel(T('The configured file name was not found in this release.', '该 Release 中没有配置的文件名。'), $g_margin, 12, $g_contentW, 20)
	Local $lblQuestion = GUICtrlCreateLabel(T('Download the closest file, or tick the box to pick another one', '下载名称最接近的文件，或勾选下面的复选框自行选择') & $g_tColon, $g_margin, 36, $g_contentW, 20)
	Local $lblVersion = GUICtrlCreateLabel(T('Available', '可用版本') & $g_tColon & $version, $g_margin, 64, $g_contentW, 20)
	Local $lblConfigured = GUICtrlCreateLabel(T('Configured file', '配置的文件') & $g_tColon & $configured, $g_margin, 88, $g_contentW, 20)
	Local $lblResolved = GUICtrlCreateLabel(T('Looked for', '查找的文件') & $g_tColon & $resolved, $g_margin, 112, $g_contentW, 20)
	; Matched asset's size from the release API; '' when unknown.
	Local $matchedSize = ''
	For $i = 0 To UBound($assets) - 1
		If StringLower($assets[$i][0]) = StringLower($matched) Then
			$matchedSize = FormatFileSize($assets[$i][2])
			ExitLoop
		EndIf
	Next
	Local $lblMatched = GUICtrlCreateLabel(T('Closest file', '最接近的文件') & $g_tColon & $matched & ($matchedSize = '' ? '' : '  (' & $matchedSize & ')'), $g_margin, 136, $g_contentW, 20)
	Local $lblScore = GUICtrlCreateLabel(T('Similarity', '相似度') & $g_tColon & Round($score) & ' %', $g_margin, 160, $g_contentW, 20)
	; The repository address is clickable and opens the repository page.
	_CreateRepoLink($g_softwareUrl, 184)
	Local $chkPick = GUICtrlCreateCheckbox(T('Download the file selected in the list', '下载列表中选中的文件'), $g_margin, 212, $g_contentW, 22)
	Local $lblFiles = GUICtrlCreateLabel(T('Available files', '可用文件') & $g_tColon, $g_margin, 244, $g_contentW, 20)
	Local $listFiles = GUICtrlCreateList('', $g_margin, 268, $g_contentW, 274)
	Local $btnSettings = GUICtrlCreateButton($g_tSettingsButton, $g_margin, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	Local $btnDownload = GUICtrlCreateButton($g_tDownloadButton, $g_winW - $g_margin - $g_msgBtnW, $g_winH - $g_margin - $g_btnH, $g_msgBtnW, $g_btnH, $WS_GROUP)
	Local $btnCancel = GUICtrlCreateButton($g_tCancelButton, $g_winW - $g_margin - $g_btnW - 6 - $g_btnW, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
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
	GUICtrlSetTip($btnCancel, T('Do not download', '不下载'))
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
							MsgBox($MB_ICONWARNING, $g_appName, T('Please select a file in the list first.', '请先在列表中选择文件。'))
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
							MsgBox($MB_ICONWARNING, $g_appName, T('Could not determine which file to download.', '无法确定要下载的文件。'))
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
;
; -- Layout (520x600, margin 12, content 496) -------------------------------
;  12  12  title label (496x20)
;  12  36  question label (496x20, status blue)
;  12  64  available version label (496x20)
;  12  88  configured file label (496x20)
;  12 112  looked-for file label (496x20)
;  12 140  available files label (496x20)
;  12 164  file list (496x378)
;  12 558  settings button (120x30)
; 294 558  cancel button (120x30)
; 422 558  download button (86x30, right edge)
; ---------------------------------------------------------------------------
Func PickAssetFromList($configured, $resolved, $version, $assets, ByRef $picked)
	Local $form = GUICreate($g_appName & ' - ' & GetSoftwareName($g_softwareUrl), $g_winW, $g_winH)
	_ApplyWindowFont($form)
	_ApplyWindowIcon($form)
	Local $lblTitle = GUICtrlCreateLabel(T('No release asset matched the configured file name.', '没有找到匹配的资源文件。'), $g_margin, 12, $g_contentW, 20)
	Local $lblQuestion = GUICtrlCreateLabel(T('Select a file to download from the list below', '请在下面的列表中选择一个文件下载') & $g_tColon, $g_margin, 36, $g_contentW, 20)
	Local $lblVersion = GUICtrlCreateLabel(T('Available', '可用版本') & $g_tColon & $version, $g_margin, 64, $g_contentW, 20)
	Local $lblConfigured = GUICtrlCreateLabel(T('Configured file', '配置的文件') & $g_tColon & $configured, $g_margin, 88, $g_contentW, 20)
	Local $lblResolved = GUICtrlCreateLabel(T('Looked for', '查找的文件') & $g_tColon & $resolved, $g_margin, 112, $g_contentW, 20)
	Local $lblFiles = GUICtrlCreateLabel(T('Available files', '可用文件') & $g_tColon, $g_margin, 140, $g_contentW, 20)
	Local $listFiles = GUICtrlCreateList('', $g_margin, 164, $g_contentW, 378)
	Local $btnSettings = GUICtrlCreateButton($g_tSettingsButton, $g_margin, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	Local $btnDownload = GUICtrlCreateButton($g_tDownloadButton, $g_winW - $g_margin - $g_msgBtnW, $g_winH - $g_margin - $g_btnH, $g_msgBtnW, $g_btnH, $WS_GROUP)
	Local $btnCancel = GUICtrlCreateButton($g_tCancelButton, $g_winW - $g_margin - $g_btnW - 6 - $g_btnW, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	Local $msg = 0
	Local $i = 0

	For $i = 0 To UBound($assets) - 1
		GUICtrlSetData($listFiles, $assets[$i][0] & '|')
	Next
	GUICtrlSetState($listFiles, $GUI_FOCUS)

	GUICtrlSetColor($lblQuestion, 0x0000AA)
	GUICtrlSetTip($btnSettings, T('Redefine the asset file name, then check for updates again', '重新定义资源文件名，然后重新检查更新'))
	GUICtrlSetTip($btnDownload, T('Download the selected file', '下载选中的文件'))
	GUICtrlSetTip($btnCancel, T('Do not download', '不下载'))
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
						MsgBox($MB_ICONWARNING, $g_appName, T('Please select a file first.', '请先选择一个文件。'))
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

