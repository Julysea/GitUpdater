#include-once
; ---------------------------------------------------------------------------
; Accelerated download links (built-in GitHub download accelerators)
;
; When enabled in the download window, GitHub release download URLs are
; prefixed with an accelerator address, e.g.
;   https://gh-proxy.org/https://github.com/owner/repo/releases/download/v1/file.zip
; The two options ("use built-in accelerators" and "custom accelerator") are
; independent: ticked built-in only -> the built-in accelerator selected in
; the download-window drop-down; ticked custom only -> just the custom one;
; both ticked -> the custom one first, then the selected built-in one. The
; accelerators are tried in order and the download falls back to the direct
; URL when every accelerator fails.
;
; This is independent of the download proxy (DownloadProxyEnabled /
; DownloadProxyServer): the accelerator only rewrites the URL, and the
; configured proxy is still used for the connection itself, so both can be
; active at the same time.
;
; The four built-in accelerators are fixed and read-only; the download window
; picks one of them with a drop-down, and the custom accelerator can be added
; by the user. The accelerators come from https://gh-proxy.com/ (shown as a
; clickable link in the download window).
; ---------------------------------------------------------------------------

; Website of the accelerator service (shown as a clickable link).
Global Const $ACCEL_SITE = 'https://gh-proxy.com/'

; The four built-in accelerators. Fixed and read-only: the settings window
; lists them in a drop-down and never modifies them.
Global $g_accelDefaults[4] = ['https://gh-proxy.org/', 'https://v4.gh-proxy.org/', 'https://v6.gh-proxy.org/', 'https://cdn.gh-proxy.org/']

; True when $addr is one of the four built-in accelerators.
Func _AccelIsKnown($addr)
	For $i = 0 To UBound($g_accelDefaults) - 1
		If $g_accelDefaults[$i] = $addr Then Return True
	Next
	Return False
EndFunc

; Join an array of accelerator addresses into the pipe-separated string
; GUICtrlSetData expects for a combo box.
Func _AccelJoinList($list)
	Local $s = ''
	For $i = 0 To UBound($list) - 1
		If $s <> '' Then $s &= '|'
		$s &= $list[$i]
	Next
	Return $s
EndFunc

; Normalize an accelerator address: trim, add a missing scheme, make sure it
; ends with a single '/'. Returns '' when the result is empty.
Func _AccelNormalize($p)
	Local $s = StringStripWS($p, 3)
	If $s = '' Then Return ''
	If Not StringRegExp($s, '(?i)^https?://') Then $s = 'https://' & $s
	$s = StringRegExpReplace($s, '/+$', '') & '/'
	Return $s
EndFunc

; True for github.com and its subdomains (the accelerators only proxy
; GitHub, so other hosts are downloaded directly).
Func _AccelIsGithubUrl($url)
	Local $host = UrlHost($url)
	Return IsGithubHost($host)
EndFunc

; Build the list of accelerators to try, in order. The two options are
; independent and have no parent/child relation: only "use built-in" ticked
; uses the built-in accelerator selected in the download-window drop-down;
; only "custom" ticked uses just the custom accelerator; both ticked uses
; the custom one first, then the selected built-in one. An empty list
; (neither ticked) means no acceleration.
Func _AccelBuildList()
	Local $list[0]
	If $g_dlAccelCustomEnabled = 'yes' Then
		Local $custom = _AccelNormalize($g_dlAccelCustom)
		If $custom <> '' Then
			ReDim $list[UBound($list) + 1]
			$list[UBound($list) - 1] = $custom
		EndIf
	EndIf
	If $g_dlAccelEnabled = 'yes' Then
		Local $sel = $g_dlAccelSelected
		If Not _AccelIsKnown($sel) Then $sel = $g_accelDefaults[0]
		ReDim $list[UBound($list) + 1]
		$list[UBound($list) - 1] = $sel
	EndIf
	Return $list
EndFunc

; Wrap $url with an accelerator prefix: "https://gh-proxy.org/" & $url.
Func _AccelWrapUrl($url, $prefix)
	Return $prefix & $url
EndFunc

; Download $url to $file, trying the accelerators in order and falling back
; to the direct URL. $url is the original (unwrapped) download URL.
; $size/$segments/$resume/$callback are passed to the download functions
; (see NetDownloadSegmented / NetDownload). Cancellation (error 9) stops
; immediately and is reported as-is; other failures move on to the next
; accelerator. Returns True/False with SetError(code, httpStatus) like the
; underlying download functions.
Func _AccelTryDownload($url, $file, $size, $segments, $resume, $callback)
	Local $list = 0
	Local $i = 0
	Local $ok = False
	Local $err = 0
	Local $status = 0
	Local $tryUrl = ''

	$list = _AccelBuildList()
	; Without acceleration (neither option ticked) or for non-GitHub URLs
	; this is exactly the old behaviour.
	If UBound($list) = 0 Or Not _AccelIsGithubUrl($url) Then
		$ok = _AccelRunDownload($url, $file, $size, $segments, $resume, $callback)
		$err = @error
		$status = @extended
		Return SetError($err, $status, $ok)
	EndIf

	For $i = 0 To UBound($list) - 1
		$tryUrl = _AccelWrapUrl($url, $list[$i])
		LogW('Accelerated download attempt ' & ($i + 1) & '/' & UBound($list) & ': ' & $tryUrl)
		$ok = _AccelRunDownload($tryUrl, $file, $size, $segments, $resume, $callback)
		$err = @error
		$status = @extended
		If $ok Then Return SetError(0, $status, True)
		; Canceled by the user: keep the partial file and stop, like before.
		If $err = 9 Then Return SetError(9, $status, False)
		LogW('[WARN] Accelerator failed (' & $list[$i] & '), error=' & $err)
		; Carry the resume state to the next accelerator: a failed segmented
		; attempt keeps its per-segment progress in $g_netSegProgress, so the
		; next attempt continues from it instead of starting over. Without
		; this the download would restart from 0 on every channel switch.
		; (NetDownloadSegmented falls back to a fresh start on its own when
		; the file is missing or has the wrong size.)
		$resume = _AccelCanResume($file, $size, $segments)
	Next

	; Every accelerator failed: fall back to the direct URL.
	LogW('All accelerators failed, falling back to the direct URL: ' & $url)
	$ok = _AccelRunDownload($url, $file, $size, $segments, $resume, $callback)
	$err = @error
	$status = @extended
	Return SetError($err, $status, $ok)
EndFunc

; True when a failed attempt left resumable progress:
; - Segmented ($segments > 1): the target file exists at the full
;   (preallocated) size and $g_netSegProgress holds one value per segment.
; - Single connection ($segments <= 1): the target file exists with some
;   bytes but not the full size; the next attempt continues from the current
;   file size via an open-ended Range request.
; Used to carry the resume state across accelerator switches inside one
; _AccelTryDownload run.
Func _AccelCanResume($file, $size, $segments)
	If $size <= 0 Or $segments < 1 Then Return False
	If Not FileExists($file) Then Return False
	Local $have = FileGetSize($file)
	If $segments > 1 Then
		If $have <> $size Then Return False
		If Not IsArray($g_netSegProgress) Then Return False
		If UBound($g_netSegProgress) <> $segments Then Return False
		Return True
	EndIf
	; Single connection: resumable while the partial file is smaller than the
	; total. A file at or above the total size is either complete or stale.
	Return $have > 0 And $have < $size
EndFunc

; Run one download attempt (segmented or single) and return its result.
; The error code and HTTP status of the download call are preserved for the
; caller: reading @error after "Return $ok" would yield 0, because the
; return statement itself clears it.
Func _AccelRunDownload($url, $file, $size, $segments, $resume, $callback)
	Local $ok = False
	Local $err = 0
	Local $status = 0
	If $segments > 1 And $size > 0 Then
		$ok = NetDownloadSegmented($url, $file, $size, $segments, $callback, $resume)
	Else
		; Single connection: when resuming, continue from the bytes already
		; on disk (the file size is the resume offset).
		Local $resumeFrom = 0
		If $resume And FileExists($file) Then $resumeFrom = FileGetSize($file)
		$ok = NetDownload($url, $file, $callback, $size, $resumeFrom)
	EndIf
	$err = @error
	$status = @extended
	Return SetError($err, $status, $ok)
EndFunc

; Probe Range support / Content-Length for $url through the first available
; accelerator, falling back to the direct URL. Sets $g_netHeadSize like
; _NetHeadRequest. Returns True when the probed URL supports Range requests.
Func _AccelHeadRequest($url)
	Local $list = 0
	Local $ok = False

	If _AccelIsGithubUrl($url) Then
		$list = _AccelBuildList()
		If UBound($list) > 0 Then
			$ok = _NetHeadRequest(_AccelWrapUrl($url, $list[0]))
			If Not @error And $ok Then Return True
			LogW('[WARN] Accelerator HEAD probe failed (' & $list[0] & '), probing the direct URL')
		EndIf
	EndIf
	Return _NetHeadRequest($url)
EndFunc
