#include-once
; ---------------------------------------------------------------------------
; Asset download
; ---------------------------------------------------------------------------
#include <GUIConstantsEx.au3>
#include <EditConstants.au3>
#include <WindowsConstants.au3>

; Progress callback used by NetDownload. Returns False to cancel.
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
			GUICtrlSetData($g_statusCompleteValue, $completed & ' %' & $speedText)
		Else
			GUICtrlSetData($g_statusCompleteValue, Round($received / 1048576, 1) & ' MB' & $speedText)
		EndIf
		$g_downloadLastPercent = $completed
		$g_downloadLastSpeedText = $speedText
	EndIf

	$msg = GUIGetMsg()
	_HandleLinkClick($msg)
	If $msg = $GUI_EVENT_CLOSE Or $msg = $g_statusCloseButton Then
		LogW('Download canceled')
		$g_downloadCanceled = True
		Return False
	EndIf
	Return True
EndFunc

; Pump hook for the HEAD probe (see _AccelHeadRequest): the status window's
; Cancel button (or X) sets $g_netAbort, which stops the probe loop inside
; _NetHeadRequest. Without this hook, clicks during the probe would be
; consumed by the pump and ignored.
Func _ProbePumpHook($msg)
	If $msg = $GUI_EVENT_CLOSE Or $msg = $g_statusCloseButton Then
		LogW('Download canceled')
		$g_downloadCanceled = True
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
	Return T('File: ', '文件：') & StringRegExpReplace($g_downloadFile, '^.*[\\/]', '') & ($size > 0 ? '  (' & FormatFileSize($size) & ')' : '')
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
	Local $downloadError = 0
	Local $changelogText = PrepareNotes($releaseBody)
	Local $versionLabel = 0
	Local $fileLabel = 0
	Local $changelogLabel = 0
	Local $changelogEdit = 0
	Local $attempt = 0
	Local $maxAttempts = 1
	Local $success = False
	Local $msg = 0

	If $remoteSize < 0 Then $remoteSize = 0

	; Store the display metadata so the sidecar progress file can carry it and
	; a later run can resume this download directly (without re-checking).
	; The release identity is stored too, so a resumed update writes the same
	; LastReleaseId/LastReleasePublishedAt/LastReleaseUrl to the ini.
	$g_netSegMetaTag = $tag
	$g_netSegMetaBody = $releaseBody
	$g_netSegMetaId = $releaseId
	$g_netSegMetaPub = $publishedAt
	$g_netSegMetaUrl = $releaseUrl

	$g_statusForm = GUICreate($g_tStatusFormTitle & ' - ' & GetSoftwareName($g_softwareUrl), $g_winW, $g_winH)
	$g_statusDescription = GUICtrlCreateLabel($g_tStatusDownloadLabel & $g_tColon, 8, 8, 110, 17)
	$versionLabel = GUICtrlCreateLabel($tag, 120, 8, 384, 17)
	GUICtrlSetTip($versionLabel, $g_downloadFile)
	$fileLabel = GUICtrlCreateLabel(_FileLabelText($remoteSize), 8, 32, 496, 17)
	GUICtrlSetTip($fileLabel, $g_downloadFile)
	; The repository address is clickable and opens the repository page.
	_CreateRepoLink($g_softwareUrl, 56)
	$g_statusCompleteLabel = GUICtrlCreateLabel($g_tStatusCompleteLabel & $g_tColon, 8, 80, 110, 17)
	$g_statusCompleteValue = GUICtrlCreateLabel($g_netSegDirectResume ? $g_tResumingLabel : '0 %', 120, 80, 384, 17)
	$changelogLabel = GUICtrlCreateLabel($g_tStatusChangelogLabel & $g_tColon, 8, 104, 110, 17)
	$changelogEdit = GUICtrlCreateEdit($changelogText, 8, 128, 496, 328, BitOR($ES_MULTILINE, $ES_AUTOVSCROLL, $ES_AUTOHSCROLL, $ES_READONLY, $ES_WANTRETURN, $WS_HSCROLL, $WS_VSCROLL))
	_EnableEditLinks($changelogEdit)
	$g_statusOpenFolderButton = GUICtrlCreateButton($g_tOpenFolderButton, 294, 545, 130, 25, $WS_GROUP)
	$g_statusUpdateButton = GUICtrlCreateButton($g_tUpdateButton, 344, 545, 80, 25, $WS_GROUP)
	$g_statusCloseButton = GUICtrlCreateButton($g_tCancelButton, 432, 545, 80, 25, $WS_GROUP)
	$g_statusHintLabel = GUICtrlCreateLabel('', 8, 522, 496, 17)
	GUICtrlSetTip($g_statusOpenFolderButton, T('Open the folder', '打开文件夹'))
	GUICtrlSetTip($g_statusUpdateButton, T('Extract the downloaded archive into the install folder', '把下载的压缩包解压安装到程序目录'))
	GUICtrlSetColor($g_statusHintLabel, 0x0000AA)
	GUICtrlSetState($g_statusOpenFolderButton, $GUI_HIDE)
	GUICtrlSetState($g_statusUpdateButton, $GUI_HIDE)
	GUICtrlSetState($g_statusHintLabel, $GUI_HIDE)
	GUISetState(@SW_SHOW, $g_statusForm)
	WinActivate($g_statusForm)

	LogW('Downloading: ' & $assetUrl)
	LogW('Destination: ' & $g_downloadFile)

	; The completion label was already created with the resuming hint above
	; when a direct resume was detected; reset the one-shot flag.
	$g_netSegDirectResume = False

	; Probe the server for Range support once before the retry loop. When the
	; size is unknown (e.g. release-note links), the HEAD response also
	; provides the Content-Length so segmented download can still be used.
	; With acceleration enabled the probe goes through the first accelerator
	; (falling back to the direct URL), so the Range check matches the URL
	; that will actually be downloaded.
	Local $useSegmented = False
	If $g_downloadSegments > 1 Then
		; Let the status window's Cancel button (or X) stop the probe: the
		; hook sets $g_netAbort, which _NetHeadRequest's pump loop checks.
		$g_netAbort = False
		$g_pumpGuiHook = '_ProbePumpHook'
		Local $rangeOk = _AccelHeadRequest($assetUrl)
		$g_pumpGuiHook = ''
		If $g_downloadCanceled Then
			GUIDelete($g_statusForm)
			$g_statusForm = 0
			_ClearLinkRegistry()
			; Keep a resumed partial file (and its progress file) for a later
			; run; a fresh download has no file to clean up.
			If Not ($g_netSegDirectResume And FileExists($g_downloadFile)) Then CleanUpDownload(True)
			okExit()
			Return False
		EndIf
		If Not @error And $rangeOk Then
			If $remoteSize <= 0 And $g_netHeadSize > 0 Then
				$remoteSize = $g_netHeadSize
				LogW('File size from HEAD request: ' & $remoteSize & ' bytes')
				; Show the size learned from the HEAD probe.
				GUICtrlSetData($fileLabel, _FileLabelText($remoteSize))
			EndIf
			If $remoteSize > $g_segmentThreshold Then
				$useSegmented = True
				LogW('Using segmented download (' & $g_downloadSegments & ' segments)')
			EndIf
		Else
			LogW('Server does not support Range requests, using single connection')
		EndIf
	EndIf

	$maxAttempts = $g_downloadRetries + 1
	; Resume state: after a failed segmented attempt the partial file is kept
	; and the next attempt continues each segment from where it stopped.
	Local $segResume = False

	; Cross-process resume: Main() already scanned the install folder for an
	; interrupted download (via _NetSegProgressFind) and loaded its per-segment
	; progress into $g_netSegProgress. If that data is present and matches this
	; download, continue from it instead of starting over.
	If $useSegmented And $remoteSize > 0 Then
		If FileExists($g_downloadFile) And FileGetSize($g_downloadFile) = $remoteSize Then
			If IsArray($g_netSegProgress) And UBound($g_netSegProgress) = $g_downloadSegments Then
				$segResume = True
				LogW('Resuming a download interrupted by a previous run')
				; Show a resuming hint instead of a misleading "0 %" until the
				; first progress callback reports the real percentage.
				GUICtrlSetData($g_statusCompleteValue, $g_tResumingLabel)
			EndIf
		EndIf
	EndIf

	For $attempt = 1 To $maxAttempts
		If $attempt > 1 Then
			LogW('Retrying download (' & $attempt & '/' & $maxAttempts & ')')
			GUICtrlSetData($g_statusDescription, $g_tStatusDownloadLabel & StringFormat(T(' (retry %d): ', '（重试 %d）：'), $attempt - 1))
			If Not $segResume Then GUICtrlSetData($g_statusCompleteValue, '0 %')
			; Interruptible wait: pump GUI messages so Cancel works during the
			; retry pause (a plain Sleep would ignore clicks for 2 seconds).
			Local $waitEnd = TimerInit()
			While TimerDiff($waitEnd) < 2000
				$msg = GUIGetMsg()
				_HandleLinkClick($msg)
				If $msg = $GUI_EVENT_CLOSE Or $msg = $g_statusCloseButton Then
					LogW('Download canceled')
					$g_downloadCanceled = True
					ExitLoop
				EndIf
				Sleep(100)
			WEnd
			If $g_downloadCanceled Then ExitLoop
		EndIf

		; Only delete the partial file when not resuming from it.
		If Not $segResume Then
			If FileExists($g_downloadFile) Then
				FileSetAttrib($g_downloadFile, '-R')
				FileDelete($g_downloadFile)
			EndIf
		EndIf

		$g_downloadLastPercent = -1
		$g_downloadCanceled = False
		ResetDownloadSpeed()
		$downloadError = 0

		If $useSegmented Then
			$success = _AccelTryDownload($assetUrl, $g_downloadFile, $remoteSize, $g_downloadSegments, $segResume, 'DownloadProgress')
		Else
			$success = _AccelTryDownload($assetUrl, $g_downloadFile, $remoteSize, 1, $segResume, 'DownloadProgress')
		EndIf
		$downloadError = @error

		If $g_downloadCanceled Then
			GUIDelete($g_statusForm)
			$g_statusForm = 0
			_ClearLinkRegistry()
			; A canceled segmented download keeps its partial file and the
			; sidecar progress file so the next run can resume it.
			If $useSegmented Then
				LogW('Keeping the partial file for a later resume: ' & $g_downloadFile)
			Else
				CleanUpDownload(True)
			EndIf
			okExit()
			Return False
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
			If $success Then ExitLoop
		EndIf

		$success = False
		If $downloadError = 0 Then $downloadError = -2
		LogW('[ERROR] Download attempt ' & $attempt & ' failed, error=' & $downloadError)

		; Decide whether the next attempt can resume from the partial file.
		; The segmented downloader keeps per-segment progress in
		; $g_netSegProgress; the file must still exist at the full size.
		; (Same check as the accelerator-switch resume in accel.au3.)
		$segResume = _AccelCanResume($g_downloadFile, $remoteSize, $g_downloadSegments)
		If $segResume Then LogW('Next attempt will resume from the partial file')
	Next

	; Canceled during the retry pause (the wait loop above): leave the same
	; way as a cancel detected inside the transfer.
	If $g_downloadCanceled Then
		GUIDelete($g_statusForm)
		$g_statusForm = 0
		_ClearLinkRegistry()
		If $useSegmented Then
			LogW('Keeping the partial file for a later resume: ' & $g_downloadFile)
		Else
			CleanUpDownload(True)
		EndIf
		okExit()
		Return False
	EndIf

	If Not $success Then
		GUIDelete($g_statusForm)
		$g_statusForm = 0
		_ClearLinkRegistry()
		; A failed segmented download keeps its partial file and the sidecar
		; progress file so the next run can resume it.
		If $useSegmented Then
			LogW('Keeping the partial file for a later resume: ' & $g_downloadFile)
		Else
			CleanUpDownload(True)
		EndIf
		FatalError(T('Could not download the release asset:', '无法下载 Release 资源：') & @CRLF & $assetUrl & @CRLF & @CRLF & T('Error code: ', '错误代码：') & $downloadError & @CRLF & T('Attempts: ', '尝试次数：') & $maxAttempts)
		Return False
	EndIf

	GUICtrlSetData($g_statusDescription, $g_tStatusDownloadLabel & $g_tColon)
	GUICtrlSetData($g_statusCompleteValue, '100 %')
	GUICtrlSetState($g_statusOpenFolderButton, $GUI_SHOW)
	LogW('Download complete: ' & $g_downloadFile)
	Return True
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
