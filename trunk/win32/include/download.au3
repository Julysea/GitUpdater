#include-once
; ---------------------------------------------------------------------------
; Asset download
; ---------------------------------------------------------------------------
#include <GUIConstantsEx.au3>
#include <EditConstants.au3>
#include <WindowsConstants.au3>

; Progress callback used by NetDownload / NetDownloadSegmented. Returns False
; to cancel. While the download runs it also pumps the window's message loop:
; the Pause button sets $g_dlPauseRequested (the transfer loop notices it and
; exits with error 11), and closing the window pauses the download and exits
; (the "Pausing, please wait..." flow).
Func DownloadProgress($received, $total)
	Local $completed = -1
	Local $msg = 0
	Local $speedText = ''
	Local $now = 0
	Local $dt = 0
	Local $inst = 0

	; Smoothed download speed: sample the byte counter about once per second
	; and keep an exponential moving average so the display stays stable.
	$now = TimerInit()
	If $g_downloadSpeedTimer = 0 Then
		$g_downloadSpeedTimer = $now
		$g_downloadSpeedBytes = $received
	Else
		$dt = TimerDiff($g_downloadSpeedTimer)
		If $dt >= 500 Then
			$inst = ($received - $g_downloadSpeedBytes) * 1000 / $dt
			If $g_downloadSpeed = 0 Then
				$g_downloadSpeed = $inst
			Else
				$g_downloadSpeed = $g_downloadSpeed * 0.5 + $inst * 0.5
			EndIf
			$g_downloadSpeedTimer = $now
			$g_downloadSpeedBytes = $received
		EndIf
	EndIf
	$speedText = FormatSpeed($g_downloadSpeed)

	If $total > 0 Then
		$completed = Round($received / $total * 100)
		If $completed > 100 Then $completed = 100
	EndIf

	If $completed <> $g_downloadLastPercent Or $speedText <> $g_downloadLastSpeedText Then
		If $completed >= 0 Then
			GUICtrlSetData($g_dlCompleteValue, $completed & ' %' & $speedText)
		Else
			GUICtrlSetData($g_dlCompleteValue, Round($received / 1048576, 1) & ' MB' & $speedText)
		EndIf
		$g_downloadLastPercent = $completed
		$g_downloadLastSpeedText = $speedText
	EndIf

	; Pump the window's messages while the transfer runs so the Pause button
	; and the window close work during the download. The transfer loop checks
	; $g_netPause / $g_dlPauseRequested and exits when they are set.
	$msg = GUIGetMsg()
	_HandleLinkClick($msg)
	If $msg = $g_dlStartButton And $g_dlState = 'running' Then
		; Pause clicked: the transfer loop notices $g_netPause and exits.
		LogW('Download paused by user (Pause button)')
		$g_dlPauseRequested = True
		$g_netPause = True
	EndIf
	If $msg = $GUI_EVENT_CLOSE Then
		; Window closed during the download: show "pausing", then stop and
		; exit (the caller checks $g_dlCloseRequested after the transfer).
		LogW('Download window closed during transfer; pausing and exiting')
		GUICtrlSetData($g_dlHintLabel, $g_tPausingLabel)
		GUICtrlSetState($g_dlHintLabel, $GUI_SHOW)
		$g_dlPauseRequested = True
		$g_dlCloseRequested = True
		$g_netPause = True
	EndIf
	Return True
EndFunc

; Pump hook for the HEAD probe (see _AccelHeadRequest): closing the window
; during the probe pauses the download and exits; the Pause button stops the
; probe and returns the window to the paused state. Without this hook, clicks
; during the probe would be consumed by the pump and ignored.
Func _ProbePumpHook($msg)
	If $msg = $GUI_EVENT_CLOSE Then
		LogW('Download window closed during the probe; pausing and exiting')
		$g_dlPauseRequested = True
		$g_dlCloseRequested = True
		$g_netAbort = True
	EndIf
	If $msg = $g_dlStartButton And $g_dlState = 'running' Then
		; Pause clicked during the probe: stop the probe and go back to the
		; paused state (the caller checks $g_dlPauseRequested after the probe).
		LogW('Download paused by user (Pause button) during the probe')
		$g_dlPauseRequested = True
		$g_netPause = True
		$g_netAbort = True
	EndIf
EndFunc

; Human-readable speed: "  ·  3.2 MB/s", or '' while the speed is unknown.
Func FormatSpeed($bytesPerSec)
	If $bytesPerSec <= 0 Then Return ''
	Local $value = $bytesPerSec
	Local $unit = 'B/s'
	If $value >= 1073741824 Then
		$value /= 1073741824
		$unit = 'GB/s'
	ElseIf $value >= 1048576 Then
		$value /= 1048576
		$unit = 'MB/s'
	ElseIf $value >= 1024 Then
		$value /= 1024
		$unit = 'KB/s'
	EndIf
	Return '  ·  ' & Round($value, 1) & ' ' & $unit
EndFunc

; Human-readable file size ("102.3 MB"), or '' when unknown.
Func FormatFileSize($bytes)
	If $bytes <= 0 Then Return ''
	Local $value = $bytes
	Local $unit = 'B'
	If $value >= 1073741824 Then
		$value /= 1073741824
		$unit = 'GB'
	ElseIf $value >= 1048576 Then
		$value /= 1048576
		$unit = 'MB'
	ElseIf $value >= 1024 Then
		$value /= 1024
		$unit = 'KB'
	EndIf
	Return Round($value, 1) & ' ' & $unit
EndFunc

; Status window's "File:" line: file name plus size when known.
Func _FileLabelText($size)
	Return T('File', '文件') & $g_tColon & StringRegExpReplace($g_downloadFile, '^.*[\\/]', '') & ($size > 0 ? '  (' & FormatFileSize($size) & ')' : '')
EndFunc

; Reset the speed sampling state (called before each download attempt).
Func ResetDownloadSpeed()
	$g_downloadSpeedTimer = 0
	$g_downloadSpeedBytes = 0
	$g_downloadSpeed = 0
	$g_downloadLastSpeedText = ''
EndFunc

Func DownloadAsset($assetUrl, $assetSize, $tag, $releaseBody, $releaseId = '', $publishedAt = '', $releaseUrl = '')
	Local $remoteSize = $assetSize
	Local $changelogText = PrepareNotes($releaseBody)
	Local $versionLabel = 0
	Local $fileLabel = 0
	Local $changelogLabel = 0
	Local $changelogEdit = 0
	Local $msg = 0

	If $remoteSize < 0 Then $remoteSize = 0

	; Reset the global state (in case DownloadAsset is called again after a
	; redefine or a previous run left it in a non-idle state).
	$g_dlState = 'idle'
	$g_dlPauseRequested = False
	$g_dlCloseRequested = False

	; The download uses the download-scope proxy and accelerators.
	$g_netScope = 'download'

	; Store the display metadata so the sidecar progress file can carry it and
	; a later run can resume this download directly (without re-checking).
	; The release identity is stored too, so a resumed update writes the same
	; LastReleaseId/LastReleasePublishedAt/LastReleaseUrl to the ini.
	$g_netSegMetaTag = $tag
	$g_netSegMetaBody = $releaseBody
	$g_netSegMetaId = $releaseId
	$g_netSegMetaPub = $publishedAt
	$g_netSegMetaUrl = $releaseUrl

	; -- Download window layout (520x600, margin 12, content 496) ------------
	;  12  12  description + version (label 110x20, value 128, 12, 380x20)
	;  12  36  file label (496x20)
	;  12  60  repository link row (20)
	;  12  92  download proxy checkbox (170x22) + address input (186, 90, 322x26)
	;  12 126  accelerator checkbox (170x22) + drop-down (186, 124, 190x24)
	;           + site link (396, 128, 112x20)
	;  12 160  custom accelerator checkbox (170x22) + input (186, 158, 322x26)
	;  12 192  progress label (110x20) + progress value (128, 192, 380x20)
	;  12 220  changelog label (496x20)
	;  12 244  changelog edit (496x246)
	;  12 498  hint label (496x40, status blue)
	;  12 558  redefine button (120x30)
	; 138 558  open folder button (120x30, hidden)
	; 294 558  update button (120x30, hidden)
	; 422 558  start/pause or close button (86x30, right edge)
	; --------------------------------------------------------------------------
	$g_dlForm = GUICreate($g_tStatusFormTitle & ' - ' & GetSoftwareName($g_softwareUrl), $g_winW, $g_winH)
	_ApplyWindowFont($g_dlForm)
	_ApplyWindowIcon($g_dlForm)
	$g_dlDescription = GUICtrlCreateLabel($g_tStatusDownloadLabel & $g_tColon, $g_margin, 12, 110, 20)
	$versionLabel = GUICtrlCreateLabel($tag, 128, 12, 380, 20)
	GUICtrlSetTip($versionLabel, $g_downloadFile)
	$fileLabel = GUICtrlCreateLabel(_FileLabelText($remoteSize), $g_margin, 36, $g_contentW, 20)
	GUICtrlSetTip($fileLabel, $g_downloadFile)
	; The repository address is clickable and opens the repository page.
	_CreateRepoLink($g_softwareUrl, 60)

	; Download proxy row: checkbox (170 column) + address input from x=186.
	$g_dlChkProxy = GUICtrlCreateCheckbox($g_tDownloadProxyLabel, $g_margin, 92, $g_chkW, 22)
	$g_dlEdtProxy = GUICtrlCreateInput($g_dlProxyServer, $g_chkRightX, 90, 322, 26)
	GUICtrlSetTip($g_dlChkProxy, T('Use a proxy for the download. The download needs both connectivity and speed.', '下载使用的网络代理。下载既要通，也要速度快。'))
	GUICtrlSetTip($g_dlEdtProxy, T('Proxy address. HTTP: http://127.0.0.1:7890 - SOCKS5: socks5://127.0.0.1:1080', '代理地址。HTTP：http://127.0.0.1:7890；SOCKS5：socks5://127.0.0.1:1080'))

	; Download accelerator row: checkbox + drop-down + site link (same line).
	$g_dlChkAccel = GUICtrlCreateCheckbox($g_tDownloadAccelLabel, $g_margin, 126, $g_chkW, 22)
	Local $lblAccelSite = GUICtrlCreateLabel($ACCEL_SITE, 396, 128, 112, 20, $SS_NOTIFY)
	GUICtrlSetColor($lblAccelSite, $g_linkColor)
	; Same font family and size as the window font, underline only (UI_SPEC 1).
	GUICtrlSetFont($lblAccelSite, $g_fontSize, $g_fontWeight, $g_linkUnderline)
	GUICtrlSetCursor($lblAccelSite, $g_linkCursor)
	GUICtrlSetTip($lblAccelSite, $ACCEL_SITE)
	Local $nLink = UBound($g_linkRegistry)
	ReDim $g_linkRegistry[$nLink + 1][2]
	$g_linkRegistry[$nLink][0] = $lblAccelSite
	$g_linkRegistry[$nLink][1] = $ACCEL_SITE
	$g_dlCboAccel = GUICtrlCreateCombo('', $g_chkRightX, 124, 190, 200, BitOR($CBS_DROPDOWNLIST, $WS_VSCROLL))
	GUICtrlSetData($g_dlCboAccel, _AccelJoinList($g_accelDefaults), $g_dlAccelSelected)
	GUICtrlSetTip($g_dlChkAccel, T('Rewrite GitHub download links with a built-in accelerator (faster downloads).', '用内置加速代理改写 GitHub 下载链接（加快下载速度）。'))
	GUICtrlSetTip($g_dlCboAccel, T('The built-in accelerator to use when "download accelerator" is ticked.', '勾选"下载加速代理"时使用的内置加速代理。'))

	; Custom accelerator row: checkbox + input (same line).
	$g_dlChkAccelCustom = GUICtrlCreateCheckbox($g_tDownloadAccelCustomLabel, $g_margin, 160, $g_chkW, 22)
	$g_dlEdtAccelCustom = GUICtrlCreateInput($g_dlAccelCustom, $g_chkRightX, 158, 322, 26)
	GUICtrlSetTip($g_dlChkAccelCustom, T('Use your own accelerator address (tried first when the built-in option is also ticked).', '使用自己的加速代理地址（若同时勾选内置加速，则优先尝试）。'))
	GUICtrlSetTip($g_dlEdtAccelCustom, T('Custom accelerator address, e.g. https://gh.example.com/', '自定义加速代理地址，例如 https://gh.example.com/'))

	; Progress row.
	$g_statusCompleteLabel = GUICtrlCreateLabel($g_tStatusCompleteLabel & $g_tColon, $g_margin, 192, 110, 20)
	$g_dlCompleteValue = GUICtrlCreateLabel('', 128, 192, 380, 20)

	; Changelog.
	$changelogLabel = GUICtrlCreateLabel($g_tStatusChangelogLabel & $g_tColon, $g_margin, 220, $g_contentW, 20)
	; The changelog stays plain text: addresses inside it are not clickable.
	$changelogEdit = GUICtrlCreateEdit($changelogText, $g_margin, 244, $g_contentW, 246, BitOR($ES_MULTILINE, $ES_AUTOVSCROLL, $ES_AUTOHSCROLL, $ES_READONLY, $ES_WANTRETURN, $WS_HSCROLL, $WS_VSCROLL))

	; Hint + buttons.
	$g_dlHintLabel = GUICtrlCreateLabel('', $g_margin, 498, $g_contentW, 40)
	GUICtrlSetColor($g_dlHintLabel, 0x0000AA)
	$g_dlOpenFolderButton = GUICtrlCreateButton($g_tOpenFolderButton, 138, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	$g_statusUpdateButton = GUICtrlCreateButton($g_tUpdateButton, 294, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	$g_dlRedefineButton = GUICtrlCreateButton($g_tSettingsButton, $g_margin, $g_winH - $g_margin - $g_btnH, $g_btnW, $g_btnH, $WS_GROUP)
	$g_dlStartButton = GUICtrlCreateButton($g_tStartButton, $g_winW - $g_margin - $g_msgBtnW, $g_winH - $g_margin - $g_btnH, $g_msgBtnW, $g_btnH, $WS_GROUP)
	$g_dlCloseButton = GUICtrlCreateButton($g_tCloseButton, $g_winW - $g_margin - $g_msgBtnW, $g_winH - $g_margin - $g_btnH, $g_msgBtnW, $g_btnH, $WS_GROUP)
	GUICtrlSetTip($g_dlOpenFolderButton, T('Open the folder', '打开文件夹'))
	GUICtrlSetTip($g_statusUpdateButton, T('Extract the downloaded archive into the install folder', '把下载的压缩包解压安装到程序目录'))
	GUICtrlSetTip($g_dlRedefineButton, T('Redefine the configuration (repository URL / asset file)', '重新定义配置（仓库地址 / 资源文件）'))
	GUICtrlSetTip($g_dlStartButton, T('Start the download. While running it becomes Pause.', '开始下载。下载中变为"暂停"。'))
	GUICtrlSetTip($g_dlCloseButton, T('Close the window', '关闭窗口'))
	GUICtrlSetState($g_dlOpenFolderButton, $GUI_HIDE)
	GUICtrlSetState($g_statusUpdateButton, $GUI_HIDE)
	GUICtrlSetState($g_dlCloseButton, $GUI_HIDE)
	GUICtrlSetState($g_dlHintLabel, $GUI_HIDE)

	; Restore the saved proxy combination into the controls.
	If $g_dlProxyEnabled = 'yes' Then
		GUICtrlSetState($g_dlChkProxy, $GUI_CHECKED)
		GUICtrlSetState($g_dlEdtProxy, $GUI_ENABLE)
	Else
		GUICtrlSetState($g_dlEdtProxy, $GUI_DISABLE)
	EndIf
	If $g_dlAccelEnabled = 'yes' Then
		GUICtrlSetState($g_dlChkAccel, $GUI_CHECKED)
		GUICtrlSetState($g_dlCboAccel, $GUI_ENABLE)
	Else
		GUICtrlSetState($g_dlCboAccel, $GUI_DISABLE)
	EndIf
	If $g_dlAccelCustomEnabled = 'yes' Then
		GUICtrlSetState($g_dlChkAccelCustom, $GUI_CHECKED)
		GUICtrlSetState($g_dlEdtAccelCustom, $GUI_ENABLE)
	Else
		GUICtrlSetState($g_dlEdtAccelCustom, $GUI_DISABLE)
	EndIf

	; -- State machine ---------------------------------------------------------
	; 'idle'   : window open, download not started; settings editable
	; 'running': download in progress; settings locked
	; 'paused' : download paused (user or window close); settings editable
	; The window stays open in all states; the caller (Main) takes over after
	; DownloadAsset returns True (download complete).
	Local $state = 'idle'
	Local $useSegmented = False
	Local $segResume = False
	Local $downloadError = 0
	Local $maxAttempts = 0
	Local $success = False
	Local $attempt = 0
	Local $dlResult = ''

	; Cross-process resume: Main() already scanned the install folder for an
	; interrupted download (via _NetSegProgressFind) and loaded its per-segment
	; progress into $g_netSegProgress. Show the paused state with the saved
	; progress so the user can adjust the proxy combination and click Start.
	; The progress is filled in before the window is shown, so the first frame
	; already carries the saved percentage (no "0 %" flash).
	If $g_netSegDirectResume Then
		$state = 'paused'
		; Calculate the actual percentage from the saved progress.
		; Use the size from the progress file if $remoteSize is not known yet.
		Local $downloadedBytes = 0
		Local $totalSize = $remoteSize
		If IsArray($g_netSegProgress) Then
			For $i = 0 To UBound($g_netSegProgress) - 1
				$downloadedBytes += $g_netSegProgress[$i]
			Next
		EndIf
		; If $remoteSize is 0, try to get the size from the progress file.
		If $totalSize <= 0 Then
			Local $pf = _NetSegProgressFile($g_downloadFile)
			If FileExists($pf) Then
				$totalSize = Number(IniRead($pf, 'Progress', 'Size', '0'))
			EndIf
		EndIf
		If $totalSize > 0 And $downloadedBytes > 0 Then
			Local $percent = Round($downloadedBytes / $totalSize * 100)
			If $percent > 100 Then $percent = 100
			GUICtrlSetData($g_dlCompleteValue, $percent & ' %')
		Else
			GUICtrlSetData($g_dlCompleteValue, $g_tPausedLabel)
		EndIf
		GUICtrlSetData($g_dlHintLabel, $g_tPausedHint)
		GUICtrlSetState($g_dlHintLabel, $GUI_SHOW)
	Else
		GUICtrlSetData($g_dlHintLabel, $g_tWaitStartHint)
		GUICtrlSetState($g_dlHintLabel, $GUI_SHOW)
	EndIf

	; Reset the one-shot flag after using it to display the initial progress.
	$g_netSegDirectResume = False

	GUISetState(@SW_SHOW, $g_dlForm)
	WinActivate($g_dlForm)

	LogW('Download window opened: ' & $assetUrl)
	LogW('Destination: ' & $g_downloadFile)

	; -- Window message loop ----------------------------------------------------
	While True
		$msg = GUIGetMsg()
		If $msg = 0 Then
			Sleep(20)
			ContinueLoop
		EndIf
		If _HandleLinkClick($msg) Then ContinueLoop

		Switch $msg
			Case $g_dlStartButton
				If $state = 'idle' Or $state = 'paused' Then
					; Validate: checked checkboxes must have non-empty inputs.
					If GUICtrlRead($g_dlChkProxy) = $GUI_CHECKED And StringStripWS(GUICtrlRead($g_dlEdtProxy), 3) = '' Then
						MsgBox($MB_ICONWARNING, $g_appName, T('Please enter the download proxy address, e.g. http://127.0.0.1:7890 or socks5://127.0.0.1:1080.', '请填写下载代理地址，例如 http://127.0.0.1:7890 或 socks5://127.0.0.1:1080。'))
						ContinueLoop
					EndIf
					If GUICtrlRead($g_dlChkAccelCustom) = $GUI_CHECKED And StringStripWS(GUICtrlRead($g_dlEdtAccelCustom), 3) = '' Then
						MsgBox($MB_ICONWARNING, $g_appName, T('Please enter the custom accelerator address, e.g. https://gh.example.com/', '请填写自定义加速代理地址，例如 https://gh.example.com/'))
						ContinueLoop
					EndIf

					; Read and persist the proxy combination from the UI.
					_DlReadProxySettings()
					SaveDownloadSettings()
					; Lock the settings while running.
					_DlLockSettings(True)
					GUICtrlSetState($g_dlRedefineButton, $GUI_DISABLE)
					$state = 'running'
					$g_dlState = 'running'
					$g_dlPauseRequested = False
					$g_dlCloseRequested = False
					GUICtrlSetData($g_dlStartButton, $g_tPauseButton)
					GUICtrlSetData($g_dlHintLabel, '')
					GUICtrlSetState($g_dlHintLabel, $GUI_HIDE)
					GUICtrlSetData($g_dlDescription, $g_tStatusDownloadLabel & $g_tColon)
					; Fresh start: clear the progress display (blank until the
					; first progress callback); keep current progress when
					; resuming from pause.
					If $state <> 'paused' Then GUICtrlSetData($g_dlCompleteValue, '')

					; Run the download (probe + retry loop with pause support).
					; ByRef outputs: $useSegmented, $segResume, $downloadError,
					; $maxAttempts, $attempt. Returns 'done' / 'paused' / 'failed'.
					$dlResult = _DlRunDownload($assetUrl, $remoteSize, $useSegmented, $segResume, $downloadError, $maxAttempts, $attempt)

					If $dlResult = 'paused' Then
						If $g_dlCloseRequested Then
							; The window was closed during the transfer: the
							; progress is already saved; exit now.
							_DlSaveProgressOnExit()
							GUIDelete($g_dlForm)
							$g_dlForm = 0
							_ClearLinkRegistry()
							okExit()
						EndIf
						; User clicked Pause: go back to the paused state,
						; keep the partial file + progress.
						$state = 'paused'
						$g_dlState = 'paused'
						_DlLockSettings(False)
						GUICtrlSetState($g_dlRedefineButton, $GUI_ENABLE)
						GUICtrlSetData($g_dlStartButton, $g_tStartButton)
						GUICtrlSetData($g_dlHintLabel, $g_tPausedHint)
						GUICtrlSetState($g_dlHintLabel, $GUI_SHOW)
						; Keep the current percentage visible (don't replace with "已暂停")
						ContinueLoop
					EndIf

					If $dlResult = 'failed' Then
						; Download failed after all attempts. Keep the partial
						; file in both modes: a single-connection download can
						; be resumed from it too (Range: bytes=N-).
						GUIDelete($g_dlForm)
						$g_dlForm = 0
						_ClearLinkRegistry()
						LogW('Keeping the partial file for a later resume: ' & $g_downloadFile)
						FatalError(T('Could not download the release asset:', '无法下载 Release 资源：') & @CRLF & $assetUrl & @CRLF & @CRLF & T('Error code: ', '错误代码：') & $downloadError & @CRLF & T('Attempts: ', '尝试次数：') & $maxAttempts)
						Return False
					EndIf

					; 'done': download complete. Hand the window over to the
					; caller (Main), which shows the completion state and
					; waits for the user (Update / Close). Map the new window
					; controls onto the legacy globals so Main's existing
					; post-download code works unchanged.
					$state = 'done'
					$g_statusForm = $g_dlForm
					$g_statusDescription = $g_dlDescription
					$g_statusCompleteValue = $g_dlCompleteValue
					$g_statusCloseButton = $g_dlStartButton
					$g_statusOpenFolderButton = $g_dlOpenFolderButton
					$g_statusHintLabel = $g_dlHintLabel
					GUICtrlSetData($g_dlDescription, $g_tStatusDownloadLabel & $g_tColon)
					GUICtrlSetData($g_dlCompleteValue, '100 %')
					GUICtrlSetState($g_dlOpenFolderButton, $GUI_SHOW)
					GUICtrlSetData($g_dlStartButton, $g_tCloseButton)
					GUICtrlSetState($g_dlRedefineButton, $GUI_DISABLE)
					GUICtrlSetState($g_dlChkProxy, $GUI_DISABLE)
					GUICtrlSetState($g_dlEdtProxy, $GUI_DISABLE)
					GUICtrlSetState($g_dlChkAccel, $GUI_DISABLE)
					GUICtrlSetState($g_dlCboAccel, $GUI_DISABLE)
					GUICtrlSetState($g_dlChkAccelCustom, $GUI_DISABLE)
					GUICtrlSetState($g_dlEdtAccelCustom, $GUI_DISABLE)
					LogW('Download complete: ' & $g_downloadFile)
					Return True
				EndIf

			Case $g_dlRedefineButton
				If $state = 'idle' Or $state = 'paused' Then
					; Open the settings window. If the user changes the
					; repository URL or asset file and there is partial
					; progress, warn: continue discards the download, cancel
					; restores the old configuration.
					Local $oldUrl = $g_softwareUrl
					Local $oldAsset = $g_assetFile
					; Hide the download window while the settings window is open.
					GUISetState(@SW_HIDE, $g_dlForm)
					Local $settingsResult = ShowSettings('redefine')
					If $settingsResult <> 'ok' Then
						; User cancelled: show the download window again.
						GUISetState(@SW_SHOW, $g_dlForm)
						WinActivate($g_dlForm)
						ContinueLoop
					EndIf
					If ($g_softwareUrl <> $oldUrl Or $g_assetFile <> $oldAsset) And _DlHasPartialProgress() Then
						Local $ans = MsgBox($MB_YESNO Or $MB_ICONWARNING, $g_appName, T('Changing the download address or file name will discard the already downloaded part. Continue?', '修改下载地址或文件名将丢弃已下载的部分，是否继续？'))
						If $ans = $IDNO Then
							; The user chose not to continue: restore the
							; old configuration (ShowSettings already saved
							; the new one, so write the old values back).
							$g_softwareUrl = $oldUrl
							$g_assetFile = $oldAsset
							SaveSettings()
							; Show the download window again.
							GUISetState(@SW_SHOW, $g_dlForm)
							WinActivate($g_dlForm)
							ContinueLoop
						EndIf
						; Discard the partial download.
						_DlDiscardProgress()
					EndIf
					; Configuration changed: the caller (Main) must re-run
					; the check. Signal this by returning a special value.
					GUIDelete($g_dlForm)
					$g_dlForm = 0
					_ClearLinkRegistry()
					$g_dlRedefineFromDownload = True
					Return False
				EndIf

			Case $g_dlChkProxy
				; Toggle the proxy input based on the checkbox.
				If GUICtrlRead($g_dlChkProxy) = $GUI_CHECKED Then
					GUICtrlSetState($g_dlEdtProxy, $GUI_ENABLE)
				Else
					GUICtrlSetState($g_dlEdtProxy, $GUI_DISABLE)
				EndIf

			Case $g_dlChkAccel
				; Toggle the accelerator drop-down based on the checkbox.
				If GUICtrlRead($g_dlChkAccel) = $GUI_CHECKED Then
					GUICtrlSetState($g_dlCboAccel, $GUI_ENABLE)
				Else
					GUICtrlSetState($g_dlCboAccel, $GUI_DISABLE)
				EndIf

			Case $g_dlChkAccelCustom
				; Toggle the custom accelerator input based on the checkbox.
				If GUICtrlRead($g_dlChkAccelCustom) = $GUI_CHECKED Then
					GUICtrlSetState($g_dlEdtAccelCustom, $GUI_ENABLE)
				Else
					GUICtrlSetState($g_dlEdtAccelCustom, $GUI_DISABLE)
				EndIf

			Case $GUI_EVENT_CLOSE
				; Closing while idle/paused: save progress (if any) and exit.
				; (Closing while running is handled by DownloadProgress, which
				; sets $g_dlCloseRequested; the Start handler exits after the
				; transfer stops.)
				_DlSaveProgressOnExit()
				GUIDelete($g_dlForm)
				$g_dlForm = 0
				_ClearLinkRegistry()
				okExit()
		EndSwitch
	WEnd
EndFunc

; Read the download proxy/accelerator combination from the window controls
; into the globals. Called when the user clicks Start.
Func _DlReadProxySettings()
	$g_dlProxyEnabled = CheckboxValue($g_dlChkProxy)
	$g_dlProxyServer = StringStripWS(GUICtrlRead($g_dlEdtProxy), 3)
	$g_dlAccelEnabled = CheckboxValue($g_dlChkAccel)
	$g_dlAccelSelected = GUICtrlRead($g_dlCboAccel)
	$g_dlAccelCustomEnabled = CheckboxValue($g_dlChkAccelCustom)
	$g_dlAccelCustom = _AccelNormalize(GUICtrlRead($g_dlEdtAccelCustom))
EndFunc

; Enable or disable the proxy/accelerator controls (locked while downloading).
; When unlocking, each input is enabled only if its checkbox is ticked.
Func _DlLockSettings($lock)
	Local $st = $lock ? $GUI_DISABLE : $GUI_ENABLE
	GUICtrlSetState($g_dlChkProxy, $st)
	GUICtrlSetState($g_dlEdtProxy, $lock ? $GUI_DISABLE : ($g_dlProxyEnabled = 'yes' ? $GUI_ENABLE : $GUI_DISABLE))
	GUICtrlSetState($g_dlChkAccel, $st)
	GUICtrlSetState($g_dlCboAccel, $lock ? $GUI_DISABLE : ($g_dlAccelEnabled = 'yes' ? $GUI_ENABLE : $GUI_DISABLE))
	GUICtrlSetState($g_dlChkAccelCustom, $st)
	GUICtrlSetState($g_dlEdtAccelCustom, $lock ? $GUI_DISABLE : ($g_dlAccelCustomEnabled = 'yes' ? $GUI_ENABLE : $GUI_DISABLE))
EndFunc

; True when a partial download exists (progress file or partial target file).
Func _DlHasPartialProgress()
	If _NetSegProgressFile($g_downloadFile) <> '' And FileExists(_NetSegProgressFile($g_downloadFile)) Then Return True
	If FileExists($g_downloadFile) And FileGetSize($g_downloadFile) > 0 Then Return True
	Return False
EndFunc

; Discard the partial download (target file + progress file).
Func _DlDiscardProgress()
	Local $pf = _NetSegProgressFile($g_downloadFile)
	If FileExists($pf) Then FileDelete($pf)
	If FileExists($g_downloadFile) Then
		FileSetAttrib($g_downloadFile, '-R')
		FileDelete($g_downloadFile)
	EndIf
	$g_netSegProgress = 0
	LogW('Discarded partial download: ' & $g_downloadFile)
EndFunc

; Save the download progress on exit (called when the window is closed while
; idle/paused, so a later run can resume). For segmented downloads the
; progress file is already kept by the transfer loop; this only ensures the
; state is consistent.
Func _DlSaveProgressOnExit()
	; The segmented transfer loop saves the progress file every 5 seconds and
	; on pause/failure. Nothing extra to do here; the partial file and the
	; progress file survive the exit.
	LogW('Download window closed; partial download kept for a later resume')
EndFunc

; Run the download: Range probe + retry loop with pause support.
; ByRef outputs: $useSegmented, $segResume, $downloadError, $maxAttempts,
; $attemptCount. $remoteSize is updated when the HEAD probe learns the size.
; Returns 'done' (complete), 'paused' (user paused or closed the window) or
; 'failed' (all attempts exhausted).
Func _DlRunDownload($assetUrl, ByRef $remoteSize, ByRef $useSegmented, ByRef $segResume, ByRef $downloadError, ByRef $maxAttempts, ByRef $attemptCount)
	Local $rangeOk = False
	Local $success = False
	Local $attempt = 0
	Local $msg = 0

	$useSegmented = False
	$segResume = False
	$downloadError = 0
	$maxAttempts = $g_downloadRetries + 1
	$attemptCount = 0

	; -- Range probe -----------------------------------------------------------
	; Probe the server for Range support once before the retry loop. When the
	; size is unknown (e.g. release-note links), the HEAD response also
	; provides the Content-Length so segmented download can still be used.
	; With acceleration enabled the probe goes through the first accelerator
	; (falling back to the direct URL), so the Range check matches the URL
	; that will actually be downloaded.
	If $g_downloadSegments > 1 Then
		$g_netAbort = False
		$g_netPause = False
		$g_pumpGuiHook = '_ProbePumpHook'
		$rangeOk = _AccelHeadRequest($assetUrl)
		$g_pumpGuiHook = ''
		; The probe can be stopped by the Pause button or by closing the
		; window (see _ProbePumpHook); both set $g_dlPauseRequested.
		If $g_dlPauseRequested Or $g_netPause Then Return 'paused'
		If Not @error And $rangeOk Then
			If $remoteSize <= 0 And $g_netHeadSize > 0 Then
				$remoteSize = $g_netHeadSize
				LogW('File size from HEAD request: ' & $remoteSize & ' bytes')
				GUICtrlSetData($g_dlDescription, $g_tStatusDownloadLabel & $g_tColon)
			EndIf
			If $remoteSize > $g_segmentThreshold Then
				$useSegmented = True
				LogW('Using segmented download (' & $g_downloadSegments & ' segments)')
			EndIf
		Else
			LogW('Server does not support Range requests, using single connection')
		EndIf
	EndIf

	; -- Cross-process resume check ---------------------------------------------
	; Main() already scanned the install folder for an interrupted download
	; (via _NetSegProgressFind) and loaded its per-segment progress into
	; $g_netSegProgress. If that data is present and matches this download,
	; continue from it instead of starting over.
	If $useSegmented And $remoteSize > 0 Then
		If FileExists($g_downloadFile) And FileGetSize($g_downloadFile) = $remoteSize Then
			If IsArray($g_netSegProgress) And UBound($g_netSegProgress) = $g_downloadSegments Then
				$segResume = True
				LogW('Resuming a download interrupted by a previous run')
			EndIf
		EndIf
	; Single connection: no progress file is involved — the partial file itself
	; is the resume point. Continue from its current size when the total size
	; is known and the partial file is smaller than it.
	ElseIf Not $useSegmented And $remoteSize > 0 And FileExists($g_downloadFile) Then
		Local $partial = FileGetSize($g_downloadFile)
		If $partial > 0 And $partial < $remoteSize Then
			$segResume = True
			LogW('Resuming single-connection download: ' & $partial & ' of ' & $remoteSize & ' bytes already downloaded')
		EndIf
	EndIf

	; Notify the user if there's a partial download but it cannot be resumed.
	If Not $segResume And FileExists($g_downloadFile) And FileGetSize($g_downloadFile) > 0 Then
		MsgBox($MB_ICONINFORMATION, $g_appName, T('The previous download cannot be resumed. The download will start from the beginning.', '之前的下载无法断点续传，将从头开始下载。'))
	EndIf

	; -- Retry loop --------------------------------------------------------------
	For $attempt = 1 To $maxAttempts
		$attemptCount = $attempt
		If $attempt > 1 Then
			LogW('Retrying download (' & $attempt & '/' & $maxAttempts & ')')
			GUICtrlSetData($g_dlDescription, $g_tStatusDownloadLabel & StringFormat(T(' (retry %d): ', '（重试 %d）：'), $attempt - 1))
			If Not $segResume Then GUICtrlSetData($g_dlCompleteValue, '')
			; Interruptible wait: pump GUI messages so Pause works during the
			; retry pause (a plain Sleep would ignore clicks for 2 seconds).
			Local $waitEnd = TimerInit()
			While TimerDiff($waitEnd) < 2000
				$msg = GUIGetMsg()
				_HandleLinkClick($msg)
				If $msg = $g_dlStartButton And $g_dlState = 'running' Then
					; Pause clicked during the retry wait.
					$g_dlPauseRequested = True
					$g_netPause = True
				EndIf
				If $g_dlPauseRequested Then ExitLoop
				Sleep(100)
			WEnd
			If $g_dlPauseRequested Then Return 'paused'
		EndIf

		; Only delete the partial file when not resuming from it.
		If Not $segResume Then
			If FileExists($g_downloadFile) Then
				FileSetAttrib($g_downloadFile, '-R')
				FileDelete($g_downloadFile)
			EndIf
		EndIf

		; Reset the speed tracker, but keep the last percent when resuming
		; so the display doesn't briefly show 0% before updating.
		ResetDownloadSpeed()
		If Not $segResume Then $g_downloadLastPercent = -1
		$g_downloadCanceled = False
		$g_netPause = False
		$downloadError = 0

		If $useSegmented Then
			$success = _AccelTryDownload($assetUrl, $g_downloadFile, $remoteSize, $g_downloadSegments, $segResume, 'DownloadProgress')
		Else
			$success = _AccelTryDownload($assetUrl, $g_downloadFile, $remoteSize, 1, $segResume, 'DownloadProgress')
		EndIf
		$downloadError = @error

		; Paused by the user (Pause button or window close during transfer).
		If $g_dlPauseRequested Or $downloadError = 11 Then
			LogW('Download paused by user')
			Return 'paused'
		EndIf

		If $success And FileExists($g_downloadFile) And FileGetSize($g_downloadFile) > 0 Then
			; Verify the downloaded size matches the API-reported size.
			If $remoteSize > 0 Then
				Local $actualSize = FileGetSize($g_downloadFile)
				If $actualSize <> $remoteSize Then
					LogW('[ERROR] Size mismatch: expected ' & $remoteSize & ', got ' & $actualSize)
					$success = False
					$downloadError = -3
				EndIf
			EndIf
			If $success Then Return 'done'
		EndIf

		$success = False
		If $downloadError = 0 Then $downloadError = -2
		LogW('[ERROR] Download attempt ' & $attempt & ' failed, error=' & $downloadError)

		; Decide whether the next attempt can resume from the partial file.
		; Pass the segment count actually used by this attempt: single-connection
		; downloads run with 1 segment regardless of the configured value.
		Local $attemptSegments = $useSegmented ? $g_downloadSegments : 1
		$segResume = _AccelCanResume($g_downloadFile, $remoteSize, $attemptSegments)
		If $segResume Then LogW('Next attempt will resume from the partial file')
	Next

	Return 'failed'
EndFunc

; Shown after the download finished while "auto update" is off: a prominent
; hint plus an Update button. The button click is handled by the caller's
; message loop (WaitForStatusUpdate). Returns when the window closes.
Func ShowDownloadedPrompt()
	If $g_statusHintLabel = 0 Or $g_statusUpdateButton = 0 Then Return
	GUICtrlSetData($g_statusDescription, $g_tDownloadCompleteLabel & $g_tColon)
	GUICtrlSetData($g_statusCompleteValue, '100 %')
	GUICtrlSetData($g_statusHintLabel, $g_tDownloadedHintLabel)
	GUICtrlSetData($g_statusCloseButton, $g_tCloseButton)
	GUICtrlSetState($g_statusOpenFolderButton, $GUI_HIDE)
	GUICtrlSetState($g_statusHintLabel, $GUI_SHOW)
	GUICtrlSetState($g_statusUpdateButton, $GUI_SHOW)
	GUICtrlSetState($g_statusUpdateButton, $GUI_FOCUS)
	WinActivate($g_statusForm)
EndFunc

; Wait until the user clicks Update, Close or closes the window.
; Returns 'update' or 'close'.
Func WaitForStatusUpdate()
	Local $msg = 0
	While True
		$msg = GUIGetMsg()
		If $msg <> 0 Then
			If $msg = $GUI_EVENT_CLOSE Or $msg = $g_statusCloseButton Then Return 'close'
			If $msg = $g_statusUpdateButton Then Return 'update'
			If _HandleLinkClick($msg) Then ContinueLoop
			If $msg = $g_statusOpenFolderButton Then
				LogW('Opening install folder: ' & $g_installPath)
				ShellExecute($g_installPath)
			EndIf
		EndIf
	WEnd
EndFunc

Func CleanUpDownload($force = False)
	If $g_downloadFile = '' Then Return

	If $force Or ($g_deleteDownloaded = 'yes' And $g_didProcess) Then
		If FileExists($g_downloadFile) Then
			LogW('Removing downloaded file: ' & $g_downloadFile)
			FileSetAttrib($g_downloadFile, '-R')
			FileDelete($g_downloadFile)
		EndIf
	Else
		LogW('Keeping downloaded file: ' & $g_downloadFile)
	EndIf
EndFunc
