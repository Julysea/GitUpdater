#include-once
; ---------------------------------------------------------------------------
; Network layer (libcurl via DllCall)
;
; One path for the release API and the asset download. HTTP, HTTPS, SOCKS5
; and SOCKS5h proxies are all handled by libcurl; TLS verification, redirects
; and streaming progress come from the library as well.
;
; libcurl-x64.dll is embedded at build time (FileInstall) and unpacked to
; %TEMP% on first use, so users install nothing. A copy next to the program
; (lib\libcurl-x64.dll) takes precedence, which also makes it work when
; running from source.
; ---------------------------------------------------------------------------

; Result of the last transfer.
Global $g_netStatus = 0       ; HTTP status code (0 when no response)
Global $g_netLastError = ''   ; libcurl error text

; libcurl state.
Global $g_curlDll = 0
Global $g_curlGlobalInit = False
Global $g_curlWriteCb = 0
Global $g_curlProgressCb = 0
Global $g_curlFile = 0
Global $g_curlProgressFunc = ''
Global $g_curlFallbackTotal = 0
Global $g_curlReceived = 0
Global $g_curlTotal = 0
Global $g_curlResumeOffset = 0 ; bytes already on disk when a resumed transfer
                                ; started; added to the progress counters so the
                                ; percentage stays continuous across the resume
Global $g_curlPumpGui = False   ; pump GUI messages inside the transfer loop
Global $g_pumpGuiHook = ''      ; optional Call($hook, $msg) while pumping
Global $g_netAbort = False      ; set by the hook to stop the running transfer
Global $g_netPause = False      ; set by the download window's Pause button;
                                ; the transfer loop exits with error 11 (paused)
                                ; and the partial file + progress are kept

Global Const $NET_CURL_DLL = 'libcurl-x64.dll'
Global Const $NET_CURL_TMP = 'GitUpdater_libcurl_8.23.0.dll'

; curl_easy_setopt options
Global Const $CURLOPT_WRITEDATA = 10001
Global Const $CURLOPT_URL = 10002
Global Const $CURLOPT_PROXY = 10004
Global Const $CURLOPT_ERRORBUFFER = 10010
Global Const $CURLOPT_USERAGENT = 10018
Global Const $CURLOPT_HTTPHEADER = 10023
Global Const $CURLOPT_LOW_SPEED_LIMIT = 19
Global Const $CURLOPT_LOW_SPEED_TIME = 20
Global Const $CURLOPT_NOPROGRESS = 43
Global Const $CURLOPT_FOLLOWLOCATION = 52
Global Const $CURLOPT_MAXREDIRS = 68
Global Const $CURLOPT_CONNECTTIMEOUT = 78
Global Const $CURLOPT_SSL_VERIFYPEER = 64
Global Const $CURLOPT_SSL_VERIFYHOST = 81
Global Const $CURLOPT_NOSIGNAL = 99
Global Const $CURLOPT_ACCEPT_ENCODING = 10102
Global Const $CURLOPT_NOPROXY = 10177
Global Const $CURLOPT_PROTOCOLS_STR = 10318
Global Const $CURLOPT_REDIR_PROTOCOLS_STR = 10319
Global Const $CURLOPT_WRITEFUNCTION = 20011
Global Const $CURLOPT_XFERINFOFUNCTION = 20219
Global Const $CURLOPT_XFERINFODATA = 10057
Global Const $CURLOPT_RANGE = 10007
Global Const $CURLOPT_NOBODY = 44
Global Const $CURLOPT_HEADERFUNCTION = 20079
Global Const $CURLOPT_HEADERDATA = 10029

Global Const $CURLINFO_RESPONSE_CODE = 0x200002
Global Const $CURLINFO_CONTENT_LENGTH_DOWNLOAD = 0x200007
Global Const $CURL_GLOBAL_DEFAULT = 3
Global Const $CURLE_ABORTED_BY_CALLBACK = 42

; Segmented (parallel range) download state.
Global $g_segFileHandle = 0
Global $g_segCallback = ''
Global $g_segTotal = 0
Global $g_segReceived = 0    ; array: bytes received per segment
Global $g_segContexts = 0    ; array: DllStruct pointers kept alive for callbacks
Global $g_segWriteCb = 0     ; registered write callback for segments
Global $g_netSegProgress = 0 ; array: bytes received per segment after the last
                             ; attempt (kept for resume; 0 = no resume data)
; Display metadata stored in the sidecar progress file so an interrupted
; download can resume directly without re-checking the repository.
Global $g_netSegMetaTag = ''  ; version label written into the progress file
Global $g_netSegMetaBody = '' ; release notes written into the progress file
Global $g_netSegMetaVersion = '' ; effective version written into the progress file
Global $g_netSegMetaId = ''    ; release id written into the progress file
Global $g_netSegMetaPub = ''   ; release publish time written into the progress file
Global $g_netSegMetaUrl = ''   ; release page URL written into the progress file
Global $g_netSegResumeUrl = ''  ; target file of the last _NetSegProgressFind
Global $g_netSegResumeSize = 0
Global $g_netSegResumeTag = ''
Global $g_netSegResumeBody = ''
Global $g_netSegResumeVersion = ''
Global $g_netSegResumeId = ''  ; release id of the last _NetSegProgressFind
Global $g_netSegResumePub = '' ; release publish time of the last _NetSegProgressFind
Global $g_netSegResumeReleaseUrl = '' ; release page URL of the last _NetSegProgressFind
Global $g_netSegDirectResume = False ; True when Main() found an interrupted download
Global $g_curlHeaderCb = 0   ; registered header capture callback
Global $g_curlHeaderBuf = 0  ; DllStruct buffer for captured headers
Global $g_curlHeaderLen = 0  ; current length of captured headers
Global $g_netHeadSize = -1   ; Content-Length from the last HEAD request (-1 = unknown)

; ---------------------------------------------------------------------------
; libcurl loading
; ---------------------------------------------------------------------------

; Return the DllOpen handle of libcurl, or -1. The DLL is unpacked once.
Func _NetCurlInit()
	Local $tmp = @TempDir & '\' & $NET_CURL_TMP
	Local $names[4]
	Local $i = 0
	Local $h = -1

	If $g_curlDll <> 0 Then Return $g_curlDll

	; A copy next to the program wins, so the DLL can be updated by hand.
	$names[0] = @ScriptDir & '\lib\' & $NET_CURL_DLL
	$names[1] = @ScriptDir & '\' & $NET_CURL_DLL

	If @Compiled Then
		If Not FileExists($tmp) Then FileInstall('lib\libcurl-x64.dll', $tmp, 1)
		$names[2] = $tmp
	Else
		$names[2] = @ScriptDir & '\lib\' & $NET_CURL_DLL
	EndIf

	; Last resort: a system-wide copy (Git for Windows, MSYS2, ...).
	$names[3] = $NET_CURL_DLL

	For $i = 0 To UBound($names) - 1
		If $names[$i] = '' Then ContinueLoop
		If StringInStr($names[$i], '\') And Not FileExists($names[$i]) Then ContinueLoop
		$h = DllOpen($names[$i])
		If $h <> -1 Then
			$g_curlDll = $h
			If Not $g_curlGlobalInit Then
				DllCall($h, 'int', 'curl_global_init', 'long', $CURL_GLOBAL_DEFAULT)
				$g_curlGlobalInit = True
			EndIf
			Return $h
		EndIf
	Next

	LogW('[ERROR] libcurl not found (' & $NET_CURL_DLL & ')')
	Return -1
EndFunc

; ---------------------------------------------------------------------------
; Proxy settings
; ---------------------------------------------------------------------------

; curl wants a URL with a scheme; a bare "host:port" means an HTTP proxy.
Func _NetNormalizeProxy($proxy)
	Local $p = StringStripWS($proxy, 3)

	If $p = '' Then Return ''
	If StringRegExp($p, '(?i)^(https?|socks4a?|socks5h?)://') Then Return $p
	Return 'http://' & $p
EndFunc

; Resolve the proxy for the current network scope.
; Scope 'check'    -> the update-check proxy (settings window): a small API
;                     request where only connectivity matters.
; Scope 'download' -> the download proxy (download window): the download
;                     needs both connectivity and speed.
; Returns [proxyUrl, bypass]. An empty proxyUrl means a direct connection.
Func _NetProxyConfig($scope = '')
	Local $r[2]

	$r[0] = ''
	$r[1] = ''

	If $scope = '' Then $scope = $g_netScope

	If $scope = 'check' Then
		If $g_checkProxyEnabled = 'yes' Then
			$r[0] = _NetNormalizeProxy($g_checkProxyServer)
		EndIf
		Return $r
	EndIf

	; 'download' scope
	If $g_dlProxyEnabled = 'yes' Then
		$r[0] = _NetNormalizeProxy($g_dlProxyServer)
	EndIf
	Return $r
EndFunc

; Windows stores "127.0.0.1:7890" or "http=...;https=...;socks=...".
; Prefer an HTTP entry; fall back to SOCKS5 when that is all there is.
Func _NetPickSystemProxy($raw)
	Local $m = 0
	Local $i = 0
	Local $kv = 0
	Local $http = ''
	Local $https = ''
	Local $socks = ''

	If Not StringInStr($raw, '=') Then Return $raw

	$m = StringSplit($raw, ';', 2)
	For $i = 0 To UBound($m) - 1
		$kv = StringSplit($m[$i], '=', 2)
		If UBound($kv) < 2 Then ContinueLoop
		Switch StringLower(StringStripWS($kv[0], 3))
			Case 'http'
				$http = StringStripWS($kv[1], 3)
			Case 'https'
				$https = StringStripWS($kv[1], 3)
			Case 'socks', 'socks5', 'socks5h'
				$socks = StringStripWS($kv[1], 3)
		EndSwitch
	Next
	If $http <> '' Then Return 'http://' & $http
	If $https <> '' Then Return 'http://' & $https
	If $socks <> '' Then Return 'socks5h://' & $socks
	Return ''
EndFunc

; Windows uses ';' and the "<local>" token; curl uses ',' and does not know
; "<local>", so drop it (localhost is direct in practice).
Func _NetBypassList($bypass)
	Local $items = 0
	Local $out = ''
	Local $i = 0
	Local $item = ''

	If StringStripWS($bypass, 3) = '' Then Return ''
	$items = StringSplit(StringReplace($bypass, ';', ','), ',', 2)
	For $i = 0 To UBound($items) - 1
		$item = StringStripWS($items[$i], 3)
		If $item = '' Or StringLower($item) = '<local>' Then ContinueLoop
		If $out <> '' Then $out &= ','
		$out &= $item
	Next
	Return $out
EndFunc

; ---------------------------------------------------------------------------
; libcurl helpers
; ---------------------------------------------------------------------------

Func _NetCurlSetOpt($h, $opt, $type, $value)
	Switch $type
		Case 'str'
			Return DllCall($g_curlDll, 'int', 'curl_easy_setopt', 'ptr', $h, 'int', $opt, 'str', $value)
		Case 'ptr'
			Return DllCall($g_curlDll, 'int', 'curl_easy_setopt', 'ptr', $h, 'int', $opt, 'ptr', $value)
		Case Else
			Return DllCall($g_curlDll, 'int', 'curl_easy_setopt', 'ptr', $h, 'int', $opt, 'long', $value)
	EndSwitch
EndFunc

; Open $path for writing. $append = True opens an existing file without
; truncating it (OPEN_EXISTING), so a partial download can be resumed;
; $append = False (default) creates or truncates the file (CREATE_ALWAYS).
Func _NetCreateFile($path, $append = False)
	Local $disp = $append ? 3 : 2
	Local $a = DllCall('kernel32.dll', 'ptr', 'CreateFileW', 'wstr', $path, 'dword', 0x40000000, 'dword', 0, 'ptr', 0, 'dword', $disp, 'dword', 0x80, 'ptr', 0)

	If @error Or Not IsArray($a) Then Return SetError(1, @error, 0)
	If $a[0] = 0 Or $a[0] = -1 Then Return SetError(2, 0, 0)
	Return $a[0]
EndFunc

; Write callback: append the received bytes to the output file.
Func _NetCurlWrite($ptr, $size, $nmemb, $userdata)
	Local $len = $size * $nmemb
	Local $tWritten = DllStructCreate('dword')
	Local $a = 0

	If $len <= 0 Then Return 0

	$a = DllCall('kernel32.dll', 'bool', 'WriteFile', 'ptr', $g_curlFile, 'ptr', $ptr, 'dword', $len, 'ptr', DllStructGetPtr($tWritten), 'ptr', 0)
	If @error Or Not IsArray($a) Or $a[0] = 0 Then Return 0

	$g_curlReceived += DllStructGetData($tWritten, 1)
	Return $len
EndFunc

; Progress callback: forward the counters to the caller's progress function.
; Returning non-zero aborts the transfer. On a resumed transfer $dlnow counts
; only the bytes of this attempt and $dltotal is the remaining size, so the
; resume offset is added to the received count and the full size (passed as
; $fallbackTotal by the caller) is used as the total, keeping the reported
; percentage relative to the whole file.
Func _NetCurlProgress($clientp, $dltotal, $dlnow, $ultotal, $ulnow)
	Local $total = $dltotal

	If $total <= 0 Then $total = $g_curlFallbackTotal
	If $g_curlResumeOffset > 0 And $g_curlFallbackTotal > 0 Then $total = $g_curlFallbackTotal
	$g_curlTotal = $total

	If $g_curlProgressFunc <> '' Then
		If Call($g_curlProgressFunc, $g_curlResumeOffset + $dlnow, $total) = False Then Return 1
	EndIf
	Return 0
EndFunc

Func _NetCurlCallbacks()
	If $g_curlWriteCb = 0 Then
		$g_curlWriteCb = DllCallbackRegister('_NetCurlWrite', 'uint64', 'ptr;uint64;uint64;ptr')
	EndIf
	If $g_curlProgressCb = 0 Then
		$g_curlProgressCb = DllCallbackRegister('_NetCurlProgress', 'int', 'ptr;int64;int64;int64;int64')
	EndIf
EndFunc

; ---------------------------------------------------------------------------
; Transfer
; ---------------------------------------------------------------------------

; Pump GUI messages while a transfer is in flight. GUIGetMsg consumes the
; message; the optional hook sees it and may set $g_netAbort to stop the
; transfer (used by the check window for its Close button and deadline).
Func _NetPumpGui()
	Local $msg = GUIGetMsg()

	If $g_pumpGuiHook <> '' Then Call($g_pumpGuiHook, $msg)
EndFunc

; GET $url and write the body to $file. $callback($received, $total) may
; return False to cancel. With $resumeFrom > 0 the file already holds the
; first $resumeFrom bytes of an earlier attempt: it is opened without
; truncating and curl continues from that offset (Range: bytes=N-). When the
; server ignores the Range request and sends the whole file again (HTTP 200
; instead of 206), the file is truncated and the download restarts from 0.
; Returns True/False with SetError(code, httpStatus):
;   1  libcurl is missing        2  transport/TLS/proxy error
;   7  cannot create the file    9  canceled by the callback
;   10 HTTP status is not 2xx
Func _NetTransfer($url, $headers, $file, $callback = '', $fallbackTotal = 0, $resumeFrom = 0)
	Local $hCurl = 0
	Local $slist = 0
	Local $tErr = DllStructCreate('char[512]')
	Local $tCode = DllStructCreate('int')
	Local $a = 0
	Local $rc = 0
	Local $status = 0
	Local $lines = 0
	Local $i = 0
	Local $proxy = 0
	Local $proxyText = ''
	Local $multi = 0
	Local $hMulti = 0
	Local $canceled = False
	Local $paused = False
	Local $resumed = False
	Local $restart = False

	$g_netStatus = 0
	$g_netLastError = ''
	$g_curlReceived = 0
	$g_curlTotal = 0
	$g_curlResumeOffset = 0

	If _NetCurlInit() = -1 Then Return SetError(1, 0, False)

	; Validate the resume request: the partial file must exist at exactly the
	; requested offset. Anything else means the data is stale; start over.
	If $resumeFrom > 0 Then
		If FileExists($file) And FileGetSize($file) = $resumeFrom Then
			$resumed = True
		Else
			LogW('[WARN] Resume requested but the partial file is missing or has the wrong size; starting over')
			$resumeFrom = 0
		EndIf
	EndIf

	; One attempt per loop pass. The only reason to loop again is the 200
	; fallback at the bottom (the server ignored the Range request): the file
	; is truncated and the attempt restarts from 0.
	While True
		$g_curlFile = _NetCreateFile($file, $resumed)
		If @error Or $g_curlFile = 0 Then Return SetError(7, 0, False)

		; On resume the write callback appends at the current file pointer, and
		; CreateFile starts it at 0. Move it to the end of the existing partial
		; data so the response body (bytes $resumeFrom..end) lands at the right
		; offsets instead of overwriting the beginning.
		If $resumed Then
			Local $tNewPos = DllStructCreate('int64')
			Local $r = DllCall('kernel32.dll', 'bool', 'SetFilePointerEx', 'ptr', $g_curlFile, 'int64', 0, 'ptr', DllStructGetPtr($tNewPos), 'dword', 2)
			If @error Or Not IsArray($r) Or $r[0] = 0 Then
				DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $g_curlFile)
				$g_curlFile = 0
				Return SetError(7, 0, False)
			EndIf
		EndIf

		_NetCurlCallbacks()
		If $g_curlWriteCb = 0 Or $g_curlProgressCb = 0 Then
			DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $g_curlFile)
			$g_curlFile = 0
			Return SetError(2, 0, False)
		EndIf

		$a = DllCall($g_curlDll, 'ptr', 'curl_easy_init')
		If @error Or Not IsArray($a) Or $a[0] = 0 Then
			DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $g_curlFile)
			$g_curlFile = 0
			Return SetError(2, 0, False)
		EndIf
		$hCurl = $a[0]

		_NetCurlSetOpt($hCurl, $CURLOPT_URL, 'str', $url)
		_NetCurlSetOpt($hCurl, $CURLOPT_USERAGENT, 'str', $g_userAgent)
		_NetCurlSetOpt($hCurl, $CURLOPT_ERRORBUFFER, 'ptr', DllStructGetPtr($tErr))
		_NetCurlSetOpt($hCurl, $CURLOPT_WRITEFUNCTION, 'ptr', DllCallbackGetPtr($g_curlWriteCb))
		_NetCurlSetOpt($hCurl, $CURLOPT_WRITEDATA, 'ptr', 0)
		_NetCurlSetOpt($hCurl, $CURLOPT_XFERINFOFUNCTION, 'ptr', DllCallbackGetPtr($g_curlProgressCb))
		_NetCurlSetOpt($hCurl, $CURLOPT_XFERINFODATA, 'ptr', 0)
		_NetCurlSetOpt($hCurl, $CURLOPT_NOPROGRESS, 'long', 0)
		_NetCurlSetOpt($hCurl, $CURLOPT_FOLLOWLOCATION, 'long', 1)
		_NetCurlSetOpt($hCurl, $CURLOPT_MAXREDIRS, 'long', 10)
		_NetCurlSetOpt($hCurl, $CURLOPT_NOSIGNAL, 'long', 1)
		_NetCurlSetOpt($hCurl, $CURLOPT_CONNECTTIMEOUT, 'long', 30)
		_NetCurlSetOpt($hCurl, $CURLOPT_LOW_SPEED_LIMIT, 'long', 1)
		_NetCurlSetOpt($hCurl, $CURLOPT_LOW_SPEED_TIME, 'long', 60)
		_NetCurlSetOpt($hCurl, $CURLOPT_SSL_VERIFYPEER, 'long', 1)
		_NetCurlSetOpt($hCurl, $CURLOPT_SSL_VERIFYHOST, 'long', 2)
		_NetCurlSetOpt($hCurl, $CURLOPT_PROTOCOLS_STR, 'str', 'http,https')
		_NetCurlSetOpt($hCurl, $CURLOPT_REDIR_PROTOCOLS_STR, 'str', 'http,https')
		; identity keeps the byte counters equal to Content-Length.
		_NetCurlSetOpt($hCurl, $CURLOPT_ACCEPT_ENCODING, 'str', 'identity')

		If $resumed Then
			; Continue from the bytes already on disk. An explicit open-ended
			; Range header ("bytes=$resumeFrom-") is used instead of
			; CURLOPT_RESUME_FROM_LARGE: the segmented path already proves this
			; works with the embedded libcurl, and it makes the request identical
			; to what curl -r sends. The progress counters start at the resume
			; offset so the displayed percentage stays continuous.
			_NetCurlSetOpt($hCurl, $CURLOPT_RANGE, 'str', $resumeFrom & '-')
			$g_curlResumeOffset = $resumeFrom
			LogW('Resuming single-connection download from byte ' & $resumeFrom)
		EndIf

		If $headers <> '' Then
			$lines = StringSplit($headers, @CRLF, 1)
			For $i = 1 To $lines[0]
				If StringStripWS($lines[$i], 3) = '' Then ContinueLoop
				$a = DllCall($g_curlDll, 'ptr', 'curl_slist_append', 'ptr', $slist, 'str', $lines[$i])
				If IsArray($a) Then $slist = $a[0]
			Next
			If $slist <> 0 Then _NetCurlSetOpt($hCurl, $CURLOPT_HTTPHEADER, 'ptr', $slist)
		EndIf

		$proxy = _NetProxyConfig()
		If $proxy[0] <> '' Then
			_NetCurlSetOpt($hCurl, $CURLOPT_PROXY, 'str', $proxy[0])
			If $proxy[1] <> '' Then _NetCurlSetOpt($hCurl, $CURLOPT_NOPROXY, 'str', $proxy[1])
			$proxyText = $proxy[0] & ' (scope=' & $g_netScope & ')'
		Else
			$proxyText = 'none (direct connection, scope=' & $g_netScope & ')'
		EndIf
		LogW('Using proxy: ' & $proxyText)

		$g_curlProgressFunc = $callback
		$g_curlFallbackTotal = $fallbackTotal
		$g_curlTotal = $fallbackTotal

		; Drive the transfer with the multi interface so the caller's window keeps
		; pumping messages (and Cancel works) even while connecting or waiting.
		$multi = DllCall($g_curlDll, 'ptr', 'curl_multi_init')
		If @error Or Not IsArray($multi) Or $multi[0] = 0 Then
			If $slist <> 0 Then DllCall($g_curlDll, 'none', 'curl_slist_free_all', 'ptr', $slist)
			DllCall($g_curlDll, 'none', 'curl_easy_cleanup', 'ptr', $hCurl)
			DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $g_curlFile)
			$g_curlFile = 0
			$g_curlProgressFunc = ''
			Return SetError(2, 0, False)
		EndIf
		$hMulti = $multi[0]

		DllCall($g_curlDll, 'int', 'curl_multi_add_handle', 'ptr', $hMulti, 'ptr', $hCurl)

		Local $tRunning = DllStructCreate('int')
		Local $tQueued = DllStructCreate('int')
		Local $pMsg = 0
		Local $offEasy = 4
		Local $offData = 8
		Local $tRes = 0

		If @AutoItX64 Then
			$offEasy = 8
			$offData = 16
		EndIf

		DllStructSetData($tRunning, 1, 1)
		While DllStructGetData($tRunning, 1) <> 0
			DllCall($g_curlDll, 'int', 'curl_multi_perform', 'ptr', $hMulti, 'ptr', DllStructGetPtr($tRunning))
			If DllStructGetData($tRunning, 1) = 0 Then ExitLoop
			DllCall($g_curlDll, 'int', 'curl_multi_poll', 'ptr', $hMulti, 'ptr', 0, 'uint', 0, 'int', 100, 'ptr', 0)
			; Keep the GUI responsive while waiting (settings re-check, ...).
			If $g_curlPumpGui Then _NetPumpGui()
			If $g_netAbort Then
				$canceled = True
				ExitLoop
			EndIf
			If $g_netPause Then
				$paused = True
				ExitLoop
			EndIf
			If $g_curlProgressFunc <> '' Then
				; Include the resume offset so the percentage stays continuous
				; across a resume (same as the XFERINFO callback).
				If Call($g_curlProgressFunc, $g_curlResumeOffset + $g_curlReceived, $g_curlTotal) = False Then
					$canceled = True
					ExitLoop
				EndIf
			EndIf
		WEnd

		; Read the per-handle result (CURLMsg: msg, easy_handle, union{ result }).
		DllStructSetData($tQueued, 1, 0)
		$a = DllCall($g_curlDll, 'ptr', 'curl_multi_info_read', 'ptr', $hMulti, 'ptr', DllStructGetPtr($tQueued))
		If IsArray($a) Then $pMsg = $a[0]
		If $pMsg <> 0 Then
			$tRes = DllStructCreate('int', $pMsg + $offData)
			$rc = DllStructGetData($tRes, 1)
		EndIf

		DllCall($g_curlDll, 'int', 'curl_multi_remove_handle', 'ptr', $hMulti, 'ptr', $hCurl)
		DllCall($g_curlDll, 'int', 'curl_multi_cleanup', 'ptr', $hMulti)

		DllStructSetData($tCode, 1, 0)
		DllCall($g_curlDll, 'int', 'curl_easy_getinfo', 'ptr', $hCurl, 'int', $CURLINFO_RESPONSE_CODE, 'ptr', DllStructGetPtr($tCode))
		$status = DllStructGetData($tCode, 1)

		If $slist <> 0 Then DllCall($g_curlDll, 'none', 'curl_slist_free_all', 'ptr', $slist)
		DllCall($g_curlDll, 'none', 'curl_easy_cleanup', 'ptr', $hCurl)
		DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $g_curlFile)
		$g_curlFile = 0
		$g_curlProgressFunc = ''
		$g_curlResumeOffset = 0

		$g_netStatus = $status

		If $paused Then Return SetError(11, $status, False)
		If $canceled Or $rc = $CURLE_ABORTED_BY_CALLBACK Then Return SetError(9, $status, False)
		If $rc <> 0 Then
			$g_netLastError = DllStructGetData($tErr, 1)
			If $g_netLastError = '' Then $g_netLastError = 'libcurl error ' & $rc
			LogW('[ERROR] Network transfer failed: ' & $g_netLastError & ' (' & $url & ')')
			Return SetError(2, $status, False)
		EndIf
		If $status < 200 Or $status >= 300 Then Return SetError(10, $status, False)

		; A resumed transfer must come back as 206 (Partial Content). A 200 means
		; the server ignored the Range request and sent the whole file again, so
		; the file now holds the old partial bytes followed by a full copy.
		; Truncate it and restart the attempt from 0 (loop back, no recursion).
		If $resumed And $status = 200 Then
			LogW('[WARN] Server ignored the Range request (HTTP 200); restarting the download from the beginning')
			Local $hTrunc = _NetCreateFile($file, False)
			If @error Or $hTrunc = 0 Then Return SetError(7, 0, False)
			DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $hTrunc)
			; Reset the per-attempt state for a fresh start.
			$resumed = False
			$resumeFrom = 0
			$canceled = False
			$paused = False
			$rc = 0
			$status = 0
			$slist = 0
			$hCurl = 0
			$hMulti = 0
			$multi = 0
			$g_curlReceived = 0
			$g_curlTotal = 0
			$g_curlResumeOffset = 0
			ContinueLoop
		EndIf

		Return SetError(0, $status, True)
	WEnd
EndFunc

; GET an API/JSON response. Returns the UTF-8 body, or '' with SetError on
; failure (the body is still returned on HTTP errors so the caller can log it).
Func NetGet($url, $headers = '')
	Local $tmp = @TempDir & '\gitupdater_http_' & @AutoItPID & '.tmp'
	Local $h = -1
	Local $text = ''
	Local $ok = False
	Local $err = 0
	Local $status = 0
	Local $prevPump = $g_curlPumpGui

	If FileExists($tmp) Then FileDelete($tmp)

	; API calls are short; keep any visible window responsive while waiting.
	$g_curlPumpGui = True
	$ok = _NetTransfer($url, $headers, $tmp)
	$err = @error
	$status = @extended
	$g_curlPumpGui = $prevPump

	If FileExists($tmp) Then
		$h = FileOpen($tmp, 16)
		If $h <> -1 Then
			$text = BinaryToString(FileRead($h), 4)
			FileClose($h)
		EndIf
		FileDelete($tmp)
	EndIf

	If StringLeft($text, 1) = ChrW(0xFEFF) Then $text = StringTrimLeft($text, 1)

	If $ok Then Return SetError(0, $status, $text)
	Return SetError($err, $status, $text)
EndFunc

; GET a file and write it to $path. $callback($received, $total) may return
; False to cancel. With $resumeFrom > 0 the file already holds the first
; $resumeFrom bytes and the download continues from there (see _NetTransfer).
; Returns True/False with SetError.
Func NetDownload($url, $path, $callback = '', $fallbackTotal = 0, $resumeFrom = 0)
	Local $ok = _NetTransfer($url, 'Accept: */*', $path, $callback, $fallbackTotal, $resumeFrom)
	Local $err = @error
	Local $status = @extended

	If $ok Then Return SetError(0, $status, True)
	Return SetError($err, $status, False)
EndFunc

; ---------------------------------------------------------------------------
; Segmented (parallel range) download
;
; Splits a known-size file into N byte ranges and downloads them in parallel
; with N curl easy handles on one curl_multi. All handles write to the same
; preallocated file at their own offsets. Falls back to a single connection
; when the server does not support Range requests.
; ---------------------------------------------------------------------------

; Preallocate $path to $size bytes (CREATE_ALWAYS + SetFilePointerEx +
; SetEndOfFile). SetEndOfFile takes only the handle and truncates/extends to
; the current file-pointer position, so the pointer must be moved first.
; Returns the file handle, or 0 with SetError.
Func _NetPreallocateFile($path, $size)
	; Share mode 3 (read+write) so the per-segment handles can open the same
	; file while this preallocation handle is still open.
	Local $a = DllCall('kernel32.dll', 'ptr', 'CreateFileW', 'wstr', $path, 'dword', 0x40000000, 'dword', 3, 'ptr', 0, 'dword', 2, 'dword', 0x80, 'ptr', 0)
	If @error Or Not IsArray($a) Then Return SetError(1, @error, 0)
	If $a[0] = 0 Or $a[0] = -1 Then Return SetError(2, 0, 0)
	Local $hFile = $a[0]

	; Move the file pointer to the desired end position. LARGE_INTEGER is
	; passed by value (not by pointer) on x64, so pass the int64 directly.
	Local $tNew = DllStructCreate('int64')
	Local $r = DllCall('kernel32.dll', 'bool', 'SetFilePointerEx', 'ptr', $hFile, 'int64', $size, 'ptr', DllStructGetPtr($tNew), 'dword', 0)
	If @error Or Not IsArray($r) Or $r[0] = 0 Then
		DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $hFile)
		Return SetError(3, 0, 0)
	EndIf

	; Extend the file to the current pointer position.
	$r = DllCall('kernel32.dll', 'bool', 'SetEndOfFile', 'ptr', $hFile)
	If @error Or Not IsArray($r) Or $r[0] = 0 Then
		DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $hFile)
		Return SetError(4, 0, 0)
	EndIf
	Return $hFile
EndFunc

; Write callback for segmented transfers. $userdata points to a per-segment
; context DllStruct (ptr fileHandle; int64 offset; int64 received; int index).
; Seeks to the segment's current offset, writes the bytes, and advances the
; offset and received counters in the context.
Func _NetCurlSegmentWrite($ptr, $size, $nmemb, $userdata)
	Local $len = $size * $nmemb
	If $len <= 0 Then Return 0
	If $userdata = 0 Then Return 0

	Local $ctx = DllStructCreate('ptr;int64;int64;int', $userdata)
	Local $hFile = DllStructGetData($ctx, 1)
	Local $offset = DllStructGetData($ctx, 2)
	Local $idx = DllStructGetData($ctx, 4)

	; Seek to the current write offset (FILE_BEGIN = 0). LARGE_INTEGER is
	; passed by value (not by pointer) on x64, so pass the int64 directly.
	Local $tNew = DllStructCreate('int64')
	Local $a = DllCall('kernel32.dll', 'bool', 'SetFilePointerEx', 'ptr', $hFile, 'int64', $offset, 'ptr', DllStructGetPtr($tNew), 'dword', 0)
	If @error Or Not IsArray($a) Or $a[0] = 0 Then Return 0

	; Write the bytes.
	Local $tWritten = DllStructCreate('dword')
	$a = DllCall('kernel32.dll', 'bool', 'WriteFile', 'ptr', $hFile, 'ptr', $ptr, 'dword', $len, 'ptr', DllStructGetPtr($tWritten), 'ptr', 0)
	If @error Or Not IsArray($a) Or $a[0] = 0 Then Return 0

	Local $written = DllStructGetData($tWritten, 1)

	; Advance the offset and received counters in the context.
	DllStructSetData($ctx, 2, $offset + $written)
	DllStructSetData($ctx, 3, DllStructGetData($ctx, 3) + $written)

	; Sync the received count to the global array.
	If IsArray($g_segReceived) And $idx >= 0 And $idx < UBound($g_segReceived) Then
		$g_segReceived[$idx] = DllStructGetData($ctx, 3)
	EndIf

	Return $written
EndFunc

; Register the segmented write callback once.
Func _NetCurlSegmentCallbacks()
	If $g_segWriteCb = 0 Then
		$g_segWriteCb = DllCallbackRegister('_NetCurlSegmentWrite', 'uint64', 'ptr;uint64;uint64;ptr')
	EndIf
	Return $g_segWriteCb
EndFunc

; HEAD request: check whether the server supports Range requests and fetch
; the Content-Length. On success $g_netHeadSize holds the size in bytes
; (-1 when the server did not send Content-Length).
; Returns True when the response has "Accept-Ranges: bytes".
; Returns False with SetError on transport failure.
Func _NetHeadRequest($url)
	Local $hCurl = 0
	Local $hMulti = 0
	Local $tErr = DllStructCreate('char[512]')
	Local $tCode = DllStructCreate('int')
	Local $a = 0
	Local $rc = 0
	Local $status = 0
	Local $proxy = 0
	Local $headerText = ''
	Local $tRunning = DllStructCreate('int')
	Local $tQueued = DllStructCreate('int')
	Local $pMsg = 0
	Local $offEasy = 4
	Local $offData = 8
	Local $tRes = 0

	If _NetCurlInit() = -1 Then Return SetError(1, 0, False)

	; Allocate the header buffer and reset the length.
	$g_curlHeaderBuf = DllStructCreate('byte[8192]')
	$g_curlHeaderLen = 0

	$a = DllCall($g_curlDll, 'ptr', 'curl_easy_init')
	If @error Or Not IsArray($a) Or $a[0] = 0 Then Return SetError(2, 0, False)
	$hCurl = $a[0]

	_NetCurlSetOpt($hCurl, $CURLOPT_URL, 'str', $url)
	_NetCurlSetOpt($hCurl, $CURLOPT_USERAGENT, 'str', $g_userAgent)
	_NetCurlSetOpt($hCurl, $CURLOPT_ERRORBUFFER, 'ptr', DllStructGetPtr($tErr))
	_NetCurlSetOpt($hCurl, $CURLOPT_NOBODY, 'long', 1)
	_NetCurlSetOpt($hCurl, $CURLOPT_FOLLOWLOCATION, 'long', 1)
	_NetCurlSetOpt($hCurl, $CURLOPT_MAXREDIRS, 'long', 10)
	_NetCurlSetOpt($hCurl, $CURLOPT_NOSIGNAL, 'long', 1)
	_NetCurlSetOpt($hCurl, $CURLOPT_CONNECTTIMEOUT, 'long', 30)
	_NetCurlSetOpt($hCurl, $CURLOPT_SSL_VERIFYPEER, 'long', 1)
	_NetCurlSetOpt($hCurl, $CURLOPT_SSL_VERIFYHOST, 'long', 2)
	_NetCurlSetOpt($hCurl, $CURLOPT_PROTOCOLS_STR, 'str', 'http,https')
	_NetCurlSetOpt($hCurl, $CURLOPT_REDIR_PROTOCOLS_STR, 'str', 'http,https')
	_NetCurlSetOpt($hCurl, $CURLOPT_ACCEPT_ENCODING, 'str', 'identity')

	; Capture response headers to check for Accept-Ranges.
	_NetCurlSetOpt($hCurl, $CURLOPT_HEADERFUNCTION, 'ptr', DllCallbackGetPtr(_NetCurlHeaderCb()))
	_NetCurlSetOpt($hCurl, $CURLOPT_HEADERDATA, 'ptr', 0)

	$proxy = _NetProxyConfig()
	If $proxy[0] <> '' Then
		_NetCurlSetOpt($hCurl, $CURLOPT_PROXY, 'str', $proxy[0])
		If $proxy[1] <> '' Then _NetCurlSetOpt($hCurl, $CURLOPT_NOPROXY, 'str', $proxy[1])
	EndIf

	; Drive the transfer with the multi interface and pump GUI messages while
	; waiting, so the status window stays responsive even if the probe is slow
	; (a blocking curl_easy_perform would freeze the window).
	$a = DllCall($g_curlDll, 'ptr', 'curl_multi_init')
	If @error Or Not IsArray($a) Or $a[0] = 0 Then
		DllCall($g_curlDll, 'none', 'curl_easy_cleanup', 'ptr', $hCurl)
		Return SetError(2, 0, False)
	EndIf
	$hMulti = $a[0]
	DllCall($g_curlDll, 'int', 'curl_multi_add_handle', 'ptr', $hMulti, 'ptr', $hCurl)

	If @AutoItX64 Then
		$offEasy = 8
		$offData = 16
	EndIf

	DllStructSetData($tRunning, 1, 1)
	While DllStructGetData($tRunning, 1) <> 0
		DllCall($g_curlDll, 'int', 'curl_multi_perform', 'ptr', $hMulti, 'ptr', DllStructGetPtr($tRunning))
		If DllStructGetData($tRunning, 1) = 0 Then ExitLoop
		DllCall($g_curlDll, 'int', 'curl_multi_poll', 'ptr', $hMulti, 'ptr', 0, 'uint', 0, 'int', 100, 'ptr', 0)
		_NetPumpGui()
		; The status window's Cancel button (or X) must also stop the probe,
		; otherwise clicks during the probe are consumed and ignored.
		If $g_netAbort Then ExitLoop
	WEnd

	; Read the per-handle result.
	DllStructSetData($tQueued, 1, 0)
	$a = DllCall($g_curlDll, 'ptr', 'curl_multi_info_read', 'ptr', $hMulti, 'ptr', DllStructGetPtr($tQueued))
	If IsArray($a) Then $pMsg = $a[0]
	If $pMsg <> 0 Then
		$tRes = DllStructCreate('int', $pMsg + $offData)
		$rc = DllStructGetData($tRes, 1)
	EndIf

	DllCall($g_curlDll, 'int', 'curl_multi_remove_handle', 'ptr', $hMulti, 'ptr', $hCurl)
	DllCall($g_curlDll, 'none', 'curl_multi_cleanup', 'ptr', $hMulti)

	DllStructSetData($tCode, 1, 0)
	DllCall($g_curlDll, 'int', 'curl_easy_getinfo', 'ptr', $hCurl, 'int', $CURLINFO_RESPONSE_CODE, 'ptr', DllStructGetPtr($tCode))
	$status = DllStructGetData($tCode, 1)

	DllCall($g_curlDll, 'none', 'curl_easy_cleanup', 'ptr', $hCurl)

	; Canceled by the user (Cancel button / X during the probe): report it as
	; a cancellation so the caller stops instead of falling back to a download.
	If $g_netAbort Then Return SetError(9, $status, False)

	If $rc <> 0 Then
		$g_netLastError = DllStructGetData($tErr, 1)
		If $g_netLastError = '' Then $g_netLastError = 'libcurl error ' & $rc
		Return SetError(2, $status, False)
	EndIf

	; Read the captured headers. DllStructGetData on a byte array returns a
	; hex string, so re-view the same memory as a char array to get the text.
	$g_netHeadSize = -1
	If $g_curlHeaderLen > 0 Then
		$headerText = DllStructGetData(DllStructCreate('char[' & $g_curlHeaderLen & ']', DllStructGetPtr($g_curlHeaderBuf)), 1)

		; Parse Content-Length from the headers. With redirects there are
		; several responses; the last one is the final target.
		Local $m = StringRegExp($headerText, '(?i)Content-Length:\s*(\d+)', 3)
		If IsArray($m) And UBound($m) > 0 Then $g_netHeadSize = Int($m[UBound($m) - 1])

		; Check for Accept-Ranges: bytes.
		If StringInStr($headerText, 'Accept-Ranges:', 2) And StringInStr($headerText, 'bytes', 2) Then
			Return SetError(0, $status, True)
		EndIf
	EndIf
	Return SetError(0, $status, False)
EndFunc

; Header capture callback for HEAD requests. Appends header bytes to the
; global buffer at the current length position.
Func _NetCurlHeaderWrite($ptr, $size, $nmemb, $userdata)
	Local $len = $size * $nmemb
	If $len <= 0 Then Return 0
	If $g_curlHeaderBuf = 0 Then Return 0

	Local $max = 8192
	Local $cur = $g_curlHeaderLen
	Local $src = DllStructCreate('byte[' & $len & ']', $ptr)
	Local $i = 0
	Local $written = 0
	For $i = 1 To $len
		If $cur + $i >= $max Then ExitLoop
		DllStructSetData($g_curlHeaderBuf, 1, DllStructGetData($src, 1, $i), $cur + $i)
		$written += 1
	Next
	$g_curlHeaderLen = $cur + $written
	Return $len
EndFunc

; Register the header capture callback once.
Func _NetCurlHeaderCb()
	If $g_curlHeaderCb = 0 Then
		$g_curlHeaderCb = DllCallbackRegister('_NetCurlHeaderWrite', 'uint64', 'ptr;uint64;uint64;ptr')
	EndIf
	Return $g_curlHeaderCb
EndFunc

; Encode a multi-line string so it fits on a single INI value line. Newlines
; become \r / \n escape sequences and a literal backslash is doubled, so the
; result contains no line breaks and decodes back exactly. Used only for the
; sidecar progress file (the release notes are arbitrary markdown).
Func _NetSegEncodeNotes($s)
	$s = StringReplace($s, "\", "\\")
	$s = StringReplace($s, @CRLF, "\n")
	$s = StringReplace($s, @LF, "\n")
	$s = StringReplace($s, @CR, "\r")
	Return $s
EndFunc

; Decode a string produced by _NetSegEncodeNotes back to its original text.
Func _NetSegDecodeNotes($s)
	Local $out = ''
	Local $i = 1
	Local $len = StringLen($s)
	Local $c = ''
	While $i <= $len
		$c = StringMid($s, $i, 1)
		If $c = '\' And $i < $len Then
			$c = StringMid($s, $i + 1, 1)
			Switch $c
				Case 'n'
					$out &= @LF
				Case 'r'
					$out &= @CR
				Case '\'
					$out &= '\'
				Case Else
					$out &= '\' & $c
			EndSwitch
			$i += 2
		Else
			$out &= $c
			$i += 1
		EndIf
	WEnd
	Return $out
EndFunc

; Path of the sidecar progress file for $file, e.g. "foo.zip.gitupdater".
; It stores the per-segment byte counts so a later process can resume a
; download that was interrupted (cancel, crash, reboot).
Func _NetSegProgressFile($file)
	Return $file & '.gitupdater'
EndFunc

; Persist the per-segment progress of the last attempt to the sidecar file.
; $g_segReceived must hold the current per-segment byte counts. The URL,
; total size, segment count and display metadata (tag, release notes) are
; stored too, so a later run can resume the download directly without
; re-checking the repository. $quiet suppresses the log line (used by the
; periodic save inside the transfer loop).
Func _NetSegProgressSave($file, $url, $totalSize, $segments, $quiet = False)
	Local $pf = _NetSegProgressFile($file)
	Local $i = 0

	; Start from a clean file so stale keys cannot survive.
	If FileExists($pf) Then FileDelete($pf)

	IniWrite($pf, 'Progress', 'Url', $url)
	IniWrite($pf, 'Progress', 'Size', $totalSize)
	IniWrite($pf, 'Progress', 'Segments', $segments)
	IniWrite($pf, 'Progress', 'Tag', $g_netSegMetaTag)
	; The release notes are multi-line markdown; INI values are single-line, so
	; encode newlines (and any line that would look like a section/key) before
	; storing. Decoded again in _NetSegProgressRead.
	IniWrite($pf, 'Progress', 'ReleaseBody', _NetSegEncodeNotes($g_netSegMetaBody))
	IniWrite($pf, 'Progress', 'EffectiveVersion', $g_netSegMetaVersion)
	; Release identity: a resumed update must be able to write the same
	; LastReleaseId/LastReleasePublishedAt/LastReleaseUrl to the ini as a
	; normally checked update, otherwise the next check would treat the
	; just-installed release as "republished" and prompt again.
	IniWrite($pf, 'Progress', 'ReleaseId', $g_netSegMetaId)
	IniWrite($pf, 'Progress', 'PublishedAt', $g_netSegMetaPub)
	IniWrite($pf, 'Progress', 'ReleaseUrl', $g_netSegMetaUrl)
	For $i = 0 To $segments - 1
		IniWrite($pf, 'Progress', 'Seg' & $i, $g_segReceived[$i])
	Next
	If Not $quiet Then LogW('Saved download progress: ' & $pf)
EndFunc

; Read the per-segment progress from a sidecar progress file into
; $g_netSegProgress and the display metadata into $g_netSegResume*. The
; target file must already exist at $totalSize bytes. Returns True when the
; progress data is valid; otherwise $g_netSegProgress is reset to 0 and
; False is returned. $segments is the segment count the caller expects (the
; current config); a progress file stored with a different count is stale.
Func _NetSegProgressRead($pf, $totalSize, $segments)
	Local $i = 0
	Local $have = 0

	$g_netSegProgress = 0
	Local $savedSegs = Number(IniRead($pf, 'Progress', 'Segments', '0'))
	If $savedSegs <> $segments Or $savedSegs <> $g_downloadSegments Then
		LogW('[WARN] Progress file segment count does not match; ignoring it')
		Return False
	EndIf

	Global $g_netSegProgress[$segments]
	For $i = 0 To $segments - 1
		$g_netSegProgress[$i] = Number(IniRead($pf, 'Progress', 'Seg' & $i, '0'))
		$have += $g_netSegProgress[$i]
	Next

	; A progress value outside the total range means a corrupt file.
	For $i = 0 To $segments - 1
		If $g_netSegProgress[$i] < 0 Or $g_netSegProgress[$i] > $totalSize Then
			LogW('[WARN] Progress file contains invalid values; ignoring it')
			$g_netSegProgress = 0
			Return False
		EndIf
	Next

	$g_netSegResumeUrl = IniRead($pf, 'Progress', 'Url', '')
	$g_netSegResumeSize = Number(IniRead($pf, 'Progress', 'Size', '0'))
	$g_netSegResumeTag = IniRead($pf, 'Progress', 'Tag', '')
	$g_netSegResumeBody = _NetSegDecodeNotes(IniRead($pf, 'Progress', 'ReleaseBody', ''))
	$g_netSegResumeVersion = IniRead($pf, 'Progress', 'EffectiveVersion', '')
	; Release identity (empty in progress files written by older versions).
	$g_netSegResumeId = IniRead($pf, 'Progress', 'ReleaseId', '')
	$g_netSegResumePub = IniRead($pf, 'Progress', 'PublishedAt', '')
	$g_netSegResumeReleaseUrl = IniRead($pf, 'Progress', 'ReleaseUrl', '')
	LogW('Loaded download progress: ' & $have & ' of ' & $totalSize & ' bytes')
	Return True
EndFunc

; Find an interrupted download in $dir and make it resumable. Scans for
; sidecar progress files; for each one whose target file still exists at the
; recorded size and whose progress data is valid, the per-segment progress is
; loaded into $g_netSegProgress and the download metadata into $g_netSegResume*.
; Returns the target file path on success, or '' when nothing is resumable
; (stale progress files are removed along the way).
Func _NetSegProgressFind($dir)
	Local $search = FileFindFirstFile($dir & '*.gitupdater')
	Local $pf = ''
	Local $target = ''
	Local $size = 0

	If $search = -1 Then Return ''

	While 1
		$pf = FileFindNextFile($search)
		If @error Then ExitLoop
		; FileFindNextFile returns the bare name; build full paths. $dir already
		; ends with a backslash, so do not add another one.
		$pf = $dir & $pf
		; The target file is the progress file without its suffix.
		$target = StringTrimRight($pf, StringLen('.gitupdater'))
		$size = Number(IniRead($pf, 'Progress', 'Size', '0'))
		If $size > 0 And FileExists($target) And FileGetSize($target) = $size Then
			If _NetSegProgressRead($pf, $size, $g_downloadSegments) Then
				FileClose($search)
				Return $target
			EndIf
		EndIf
		; Not resumable: drop the stale progress file so it is not retried.
		FileDelete($pf)
	WEnd
	FileClose($search)
	Return ''
EndFunc

; Remove the sidecar progress file (download finished or abandoned).
Func _NetSegProgressDelete($file)
	Local $pf = _NetSegProgressFile($file)
	If FileExists($pf) Then FileDelete($pf)
EndFunc

; Download $url to $file in $segments parallel ranges. $totalSize is the
; known file size. $callback($received, $total) may return False to cancel.
; With $resume = True the file already exists at $totalSize bytes (preallocated
; by an earlier attempt) and each segment continues from where it stopped.
; On failure the per-segment progress is kept in $g_netSegProgress so the
; caller can retry with $resume = True.
; Returns True/False with SetError(code, httpStatus):
;   1  libcurl is missing        2  transport/TLS/proxy error
;   7  cannot create the file    9  canceled by the callback
;   10 HTTP status is not 2xx
Func NetDownloadSegmented($url, $file, $totalSize, $segments, $callback, $resume = False)
	Local $hMulti = 0
	Local $hCurl = 0
	Local $tErr = DllStructCreate('char[512]')
	Local $a = 0
	Local $rc = 0
	Local $i = 0
	Local $tStart = TimerInit()
	Local $segSize = 0
	Local $segStart = 0
	Local $segEnd = 0
	Local $rangeStr = ''
	Local $proxy = 0
	Local $canceled = False
	Local $paused = False
	Local $anyError = False
	Local $totalReceived = 0
	Local $writeCb = 0
	Local $tRunning = DllStructCreate('int')
	Local $tQueued = DllStructCreate('int')
	Local $pMsg = 0
	Local $offEasy = 4
	Local $offData = 8
	Local $tRes = 0
	Local $msgEasy = 0
	Local $segIdx = -1
	Local $firstErrSeg = -1

	; Reset segmented state. ($g_segReceived / $g_segContexts are declared
	; as arrays further below; ReDim cannot convert a scalar into an array.)
	$g_segFileHandle = 0
	$g_segCallback = ''
	$g_segTotal = 0

	If $totalSize <= 0 Or $segments < 1 Then Return SetError(2, 0, False)

	If _NetCurlInit() = -1 Then Return SetError(1, 0, False)

	; Compute segment ranges.
	$segSize = Int($totalSize / $segments)
	$g_segTotal = $totalSize
	$g_segCallback = $callback

	; Allocate the received array and context array. ReDim cannot turn a
	; scalar into an array, so declare them with Global instead.
	Global $g_segReceived[$segments]
	Global $g_segContexts[$segments]
	For $i = 0 To $segments - 1
		$g_segReceived[$i] = 0
	Next

	If $resume Then
		; Resume: the file already exists at $totalSize bytes (preallocated by
		; an earlier attempt) and $g_netSegProgress holds how much of each
		; segment was received before the failure. Validate both.
		If Not FileExists($file) Or FileGetSize($file) <> $totalSize Then
			LogW('[WARN] Resume requested but the partial file is missing or has the wrong size; starting over')
			$resume = False
		ElseIf Not IsArray($g_netSegProgress) Or UBound($g_netSegProgress) <> $segments Then
			LogW('[WARN] Resume requested but no valid progress data; starting over')
			$resume = False
		Else
			Local $have = 0
			For $i = 0 To $segments - 1
				$g_segReceived[$i] = $g_netSegProgress[$i]
				$have += $g_segReceived[$i]
			Next
			LogW('Resuming segmented download: ' & $have & ' of ' & $totalSize & ' bytes already received')
		EndIf
	EndIf

	If Not $resume Then
		LogW('Segmented download: ' & $segments & ' segments, ' & $totalSize & ' bytes total')
		; Preallocate the file.
		$g_segFileHandle = _NetPreallocateFile($file, $totalSize)
		If @error Or $g_segFileHandle = 0 Then
			$g_segFileHandle = 0
			Return SetError(7, 0, False)
		EndIf
	Else
		LogW('Segmented download: ' & $segments & ' segments, ' & $totalSize & ' bytes total (resume)')
		; Open the existing file for the preallocation handle slot (closed in
		; cleanup like the preallocated handle).
		$a = DllCall('kernel32.dll', 'ptr', 'CreateFileW', 'wstr', $file, 'dword', 0x40000000, 'dword', 3, 'ptr', 0, 'dword', 3, 'dword', 0x80, 'ptr', 0)
		If @error Or Not IsArray($a) Or $a[0] = 0 Or $a[0] = -1 Then Return SetError(7, 0, False)
		$g_segFileHandle = $a[0]
	EndIf

	; Register the write callback.
	$writeCb = _NetCurlSegmentCallbacks()
	If $writeCb = 0 Then
		DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $g_segFileHandle)
		$g_segFileHandle = 0
		Return SetError(2, 0, False)
	EndIf

	; Create the multi handle.
	$a = DllCall($g_curlDll, 'ptr', 'curl_multi_init')
	If @error Or Not IsArray($a) Or $a[0] = 0 Then
		DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $g_segFileHandle)
		$g_segFileHandle = 0
		Return SetError(2, 0, False)
	EndIf
	$hMulti = $a[0]

	$proxy = _NetProxyConfig()

	; Create one easy handle per segment. Each handle gets its own error
	; buffer so the failure text of one segment is not overwritten by another.
	; Each segment also gets its own file handle: SetFilePointerEx + WriteFile
	; on a shared handle is not atomic, so concurrent segments would overwrite
	; each other's data at the wrong offsets.
	Local $hHandles[0]
	ReDim $hHandles[$segments]
	Local $hFileHandles[0]
	ReDim $hFileHandles[$segments]
	Local $tErrs[$segments]
	For $i = 0 To $segments - 1
		$tErrs[$i] = DllStructCreate('char[512]')
	Next
	For $i = 0 To $segments - 1
		$segStart = $i * $segSize
		If $i = $segments - 1 Then
			$segEnd = $totalSize - 1
		Else
			$segEnd = ($i + 1) * $segSize - 1
		EndIf

		; On resume, continue this segment from where it stopped. A segment
		; that is already complete is skipped (no handle created).
		Local $resumeStart = $segStart
		If $resume Then
			$resumeStart = $segStart + $g_segReceived[$i]
			If $resumeStart > $segEnd Then
				LogW('Segment ' & $i & ' already complete, skipping')
				ContinueLoop
			EndIf
		EndIf
		$rangeStr = $resumeStart & '-' & $segEnd

		; Open a private handle to the preallocated file. Share mode must
		; allow read/write so the other segments can open it too.
		$a = DllCall('kernel32.dll', 'ptr', 'CreateFileW', 'wstr', $file, 'dword', 0x40000000, 'dword', 3, 'ptr', 0, 'dword', 3, 'dword', 0x80, 'ptr', 0)
		If @error Or Not IsArray($a) Or $a[0] = 0 Or $a[0] = -1 Then
			For $j = 0 To $i - 1
				If $hFileHandles[$j] <> 0 Then DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $hFileHandles[$j])
			Next
			DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $g_segFileHandle)
			$g_segFileHandle = 0
			Return SetError(7, 0, False)
		EndIf
		$hFileHandles[$i] = $a[0]

		$a = DllCall($g_curlDll, 'ptr', 'curl_easy_init')
		If @error Or Not IsArray($a) Or $a[0] = 0 Then
			; Clean up handles created so far.
			For $j = 0 To $i - 1
				If $hFileHandles[$j] <> 0 Then DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $hFileHandles[$j])
			Next
			If $hFileHandles[$i] <> 0 Then DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $hFileHandles[$i])
			For $j = 0 To UBound($hHandles) - 1
				If $hHandles[$j] <> 0 Then DllCall($g_curlDll, 'none', 'curl_easy_cleanup', 'ptr', $hHandles[$j])
			Next
			DllCall($g_curlDll, 'none', 'curl_multi_cleanup', 'ptr', $hMulti)
			DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $g_segFileHandle)
			$g_segFileHandle = 0
			Return SetError(2, 0, False)
		EndIf
		$hCurl = $a[0]
		$hHandles[$i] = $hCurl

		; Create the segment context DllStruct. The write offset starts at the
		; resume point; the received counter starts at the bytes already on
		; disk so the progress total stays correct.
		Local $ctx = DllStructCreate('ptr;int64;int64;int')
		DllStructSetData($ctx, 1, $hFileHandles[$i])
		DllStructSetData($ctx, 2, $resumeStart)
		DllStructSetData($ctx, 3, $g_segReceived[$i])
		DllStructSetData($ctx, 4, $i)
		$g_segContexts[$i] = $ctx

		_NetCurlSetOpt($hCurl, $CURLOPT_URL, 'str', $url)
		_NetCurlSetOpt($hCurl, $CURLOPT_USERAGENT, 'str', $g_userAgent)
		_NetCurlSetOpt($hCurl, $CURLOPT_ERRORBUFFER, 'ptr', DllStructGetPtr($tErrs[$i]))
		_NetCurlSetOpt($hCurl, $CURLOPT_WRITEFUNCTION, 'ptr', DllCallbackGetPtr($writeCb))
		_NetCurlSetOpt($hCurl, $CURLOPT_WRITEDATA, 'ptr', DllStructGetPtr($ctx))
		_NetCurlSetOpt($hCurl, $CURLOPT_NOPROGRESS, 'long', 1)
		_NetCurlSetOpt($hCurl, $CURLOPT_RANGE, 'str', $rangeStr)
		_NetCurlSetOpt($hCurl, $CURLOPT_FOLLOWLOCATION, 'long', 1)
		_NetCurlSetOpt($hCurl, $CURLOPT_MAXREDIRS, 'long', 10)
		_NetCurlSetOpt($hCurl, $CURLOPT_NOSIGNAL, 'long', 1)
		_NetCurlSetOpt($hCurl, $CURLOPT_CONNECTTIMEOUT, 'long', 30)
		_NetCurlSetOpt($hCurl, $CURLOPT_LOW_SPEED_LIMIT, 'long', 1)
		_NetCurlSetOpt($hCurl, $CURLOPT_LOW_SPEED_TIME, 'long', 60)
		_NetCurlSetOpt($hCurl, $CURLOPT_SSL_VERIFYPEER, 'long', 1)
		_NetCurlSetOpt($hCurl, $CURLOPT_SSL_VERIFYHOST, 'long', 2)
		_NetCurlSetOpt($hCurl, $CURLOPT_PROTOCOLS_STR, 'str', 'http,https')
		_NetCurlSetOpt($hCurl, $CURLOPT_REDIR_PROTOCOLS_STR, 'str', 'http,https')
		_NetCurlSetOpt($hCurl, $CURLOPT_ACCEPT_ENCODING, 'str', 'identity')

		If $proxy[0] <> '' Then
			_NetCurlSetOpt($hCurl, $CURLOPT_PROXY, 'str', $proxy[0])
			If $proxy[1] <> '' Then _NetCurlSetOpt($hCurl, $CURLOPT_NOPROXY, 'str', $proxy[1])
		EndIf

		DllCall($g_curlDll, 'int', 'curl_multi_add_handle', 'ptr', $hMulti, 'ptr', $hCurl)
		LogW('Segment ' & $i & ': ' & $rangeStr)
	Next

	; Transfer loop.
	If @AutoItX64 Then
		$offEasy = 8
		$offData = 16
	EndIf

	DllStructSetData($tRunning, 1, 1)
	Local $tProgressSave = TimerInit()
	While DllStructGetData($tRunning, 1) <> 0
		DllCall($g_curlDll, 'int', 'curl_multi_perform', 'ptr', $hMulti, 'ptr', DllStructGetPtr($tRunning))
		If DllStructGetData($tRunning, 1) = 0 Then ExitLoop
		DllCall($g_curlDll, 'int', 'curl_multi_poll', 'ptr', $hMulti, 'ptr', 0, 'uint', 0, 'int', 100, 'ptr', 0)

		; Sum received bytes and call the progress callback.
		$totalReceived = 0
		For $i = 0 To $segments - 1
			$totalReceived += $g_segReceived[$i]
		Next

		; Periodically persist the per-segment progress so a hard crash
		; (which never reaches the failure/cancel paths below) can still be
		; resumed by a later run. Every 5 seconds is cheap and plenty.
		If TimerDiff($tProgressSave) >= 5000 Then
			_NetSegProgressSave($file, $url, $totalSize, $segments, True)
			$tProgressSave = TimerInit()
		EndIf

		If $g_netPause Then
			$paused = True
			ExitLoop
		EndIf

		If $g_segCallback <> '' Then
			If Call($g_segCallback, $totalReceived, $g_segTotal) = False Then
				$canceled = True
				ExitLoop
			EndIf
		EndIf
	WEnd

	; Read per-handle results.
	DllStructSetData($tQueued, 1, 0)
	While True
		$a = DllCall($g_curlDll, 'ptr', 'curl_multi_info_read', 'ptr', $hMulti, 'ptr', DllStructGetPtr($tQueued))
		If Not IsArray($a) Or $a[0] = 0 Then ExitLoop
		$pMsg = $a[0]

		; CURLMsg: msg(int) @+0, easy(ptr) @+8, result(int) @+16 (x64).
		$tRes = DllStructCreate('int', $pMsg + $offData)
		$rc = DllStructGetData($tRes, 1)

		; Find which segment this handle belongs to.
		$msgEasy = DllStructGetData(DllStructCreate('ptr', $pMsg + $offEasy), 1)
		$segIdx = -1
		For $i = 0 To $segments - 1
			If $hHandles[$i] = $msgEasy Then
				$segIdx = $i
				ExitLoop
			EndIf
		Next

		If $rc <> 0 Then
			$anyError = True
			If $firstErrSeg = -1 Then $firstErrSeg = $segIdx
			If $segIdx >= 0 Then
				LogW('[ERROR] Segment ' & $segIdx & ' failed: ' & DllStructGetData($tErrs[$segIdx], 1) & ' (rc=' & $rc & ')')
			Else
				LogW('[ERROR] Segment failed: ' & DllStructGetData($tErr, 1) & ' (rc=' & $rc & ')')
			EndIf
		EndIf
	WEnd

	; Cleanup: remove all handles, clean up multi, close files.
	For $i = 0 To $segments - 1
		If $hHandles[$i] <> 0 Then
			DllCall($g_curlDll, 'int', 'curl_multi_remove_handle', 'ptr', $hMulti, 'ptr', $hHandles[$i])
			DllCall($g_curlDll, 'none', 'curl_easy_cleanup', 'ptr', $hHandles[$i])
		EndIf
		If $hFileHandles[$i] <> 0 Then
			DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $hFileHandles[$i])
		EndIf
	Next
	DllCall($g_curlDll, 'none', 'curl_multi_cleanup', 'ptr', $hMulti)
	DllCall('kernel32.dll', 'bool', 'CloseHandle', 'ptr', $g_segFileHandle)
	$g_segFileHandle = 0

	; Clear the context array (DllStructs can be released now).
	$g_segContexts = 0
	$g_segCallback = ''
	$g_segTotal = 0

	Local $elapsed = Round(TimerDiff($tStart) / 1000, 2)

	If $paused Then
		LogW('Segmented download paused after ' & $elapsed & 's')
		; Keep the progress in memory and on disk so the download can be
		; continued (possibly through a different proxy combination).
		Global $g_netSegProgress[$segments]
		For $i = 0 To $segments - 1
			$g_netSegProgress[$i] = $g_segReceived[$i]
		Next
		_NetSegProgressSave($file, $url, $totalSize, $segments)
		Return SetError(11, 0, False)
	EndIf
	If $canceled Then
		LogW('Segmented download canceled after ' & $elapsed & 's')
		; Keep the progress in memory and on disk so a later run can resume.
		Global $g_netSegProgress[$segments]
		For $i = 0 To $segments - 1
			$g_netSegProgress[$i] = $g_segReceived[$i]
		Next
		_NetSegProgressSave($file, $url, $totalSize, $segments)
		Return SetError(9, 0, False)
	EndIf
	If $anyError Then
		; Keep the per-segment progress so the caller can retry with resume.
		Global $g_netSegProgress[$segments]
		For $i = 0 To $segments - 1
			$g_netSegProgress[$i] = $g_segReceived[$i]
		Next
		; Also persist it so a later process can resume after a crash.
		_NetSegProgressSave($file, $url, $totalSize, $segments)
		If $firstErrSeg >= 0 Then
			$g_netLastError = DllStructGetData($tErrs[$firstErrSeg], 1)
		Else
			$g_netLastError = DllStructGetData($tErr, 1)
		EndIf
		If $g_netLastError = '' Then $g_netLastError = 'libcurl error'
		LogW('[ERROR] Segmented download failed after ' & $elapsed & 's: ' & $g_netLastError)
		Return SetError(2, 0, False)
	EndIf
	; Success: no resume data needed anymore.
	$g_netSegProgress = 0
	_NetSegProgressDelete($file)
	LogW('Segmented download complete: ' & $totalSize & ' bytes in ' & $elapsed & 's')
	Return SetError(0, 0, True)
EndFunc
