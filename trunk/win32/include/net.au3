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
Global $g_netReceived = 0     ; bytes written
Global $g_netTotal = 0        ; Content-Length, or the caller's fallback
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

Global Const $CURLINFO_RESPONSE_CODE = 0x200002
Global Const $CURL_GLOBAL_DEFAULT = 3
Global Const $CURLE_ABORTED_BY_CALLBACK = 42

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

; Read [Internet] ProxyMode/ProxyServer/ProxyBypass.
; Returns [proxyUrl, bypass]. An empty proxyUrl means a direct connection.
Func _NetProxyConfig()
	Local $r[2]
	Local $mode = StringLower(StringStripWS($g_proxyMode, 3))
	Local $reg = 'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
	Local $raw = ''

	$r[0] = ''
	$r[1] = ''

	If $mode = 'manual' Then
		$r[0] = _NetNormalizeProxy($g_proxyServer)
		$r[1] = _NetBypassList($g_proxyBypass)
		Return $r
	EndIf

	If $mode <> 'system' Then Return $r

	If Int(RegRead($reg, 'ProxyEnable')) <> 1 Then
		Local $pac = RegRead($reg, 'AutoConfigURL')
		If $pac <> '' Then LogW('PAC/auto-config proxy is not supported, connecting directly: ' & $pac)
		Return $r
	EndIf

	$raw = RegRead($reg, 'ProxyServer')
	If $raw = '' Then Return $r

	$r[0] = _NetNormalizeProxy(_NetPickSystemProxy($raw))
	$r[1] = _NetBypassList(RegRead($reg, 'ProxyOverride'))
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

Func _NetCreateFile($path)
	Local $a = DllCall('kernel32.dll', 'ptr', 'CreateFileW', 'wstr', $path, 'dword', 0x40000000, 'dword', 0, 'ptr', 0, 'dword', 2, 'dword', 0x80, 'ptr', 0)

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
; Returning non-zero aborts the transfer.
Func _NetCurlProgress($clientp, $dltotal, $dlnow, $ultotal, $ulnow)
	Local $total = $dltotal

	If $total <= 0 Then $total = $g_curlFallbackTotal
	$g_curlTotal = $total

	If $g_curlProgressFunc <> '' Then
		If Call($g_curlProgressFunc, $dlnow, $total) = False Then Return 1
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

; GET $url and write the body to $file. $callback($received, $total) may
; return False to cancel. Returns True/False with SetError(code, httpStatus):
;   1  libcurl is missing        2  transport/TLS/proxy error
;   7  cannot create the file    9  canceled by the callback
;   10 HTTP status is not 2xx
Func _NetTransfer($url, $headers, $file, $callback = '', $fallbackTotal = 0)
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

	$g_netStatus = 0
	$g_netReceived = 0
	$g_netTotal = 0
	$g_netLastError = ''
	$g_curlReceived = 0
	$g_curlTotal = 0

	If _NetCurlInit() = -1 Then Return SetError(1, 0, False)

	$g_curlFile = _NetCreateFile($file)
	If @error Or $g_curlFile = 0 Then Return SetError(7, 0, False)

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
		$proxyText = $proxy[0] & ' (' & $g_proxyMode & ')'
	ElseIf $g_proxyMode = 'system' Then
		$proxyText = 'none (no Windows proxy configured)'
	Else
		$proxyText = 'none (direct connection)'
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
		If $g_curlProgressFunc <> '' Then
			If Call($g_curlProgressFunc, $g_curlReceived, $g_curlTotal) = False Then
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

	$g_netStatus = $status
	$g_netReceived = $g_curlReceived
	$g_netTotal = $g_curlTotal

	If $canceled Or $rc = $CURLE_ABORTED_BY_CALLBACK Then Return SetError(9, $status, False)
	If $rc <> 0 Then
		$g_netLastError = DllStructGetData($tErr, 1)
		If $g_netLastError = '' Then $g_netLastError = 'libcurl error ' & $rc
		LogW('[ERROR] Network transfer failed: ' & $g_netLastError & ' (' & $url & ')')
		Return SetError(2, $status, False)
	EndIf
	If $status < 200 Or $status >= 300 Then Return SetError(10, $status, False)
	Return SetError(0, $status, True)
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

	If FileExists($tmp) Then FileDelete($tmp)

	$ok = _NetTransfer($url, $headers, $tmp)
	$err = @error
	$status = @extended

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
; False to cancel. Returns True/False with SetError.
Func NetDownload($url, $path, $callback = '', $fallbackTotal = 0)
	Local $ok = _NetTransfer($url, 'Accept: */*', $path, $callback, $fallbackTotal)
	Local $err = @error
	Local $status = @extended

	If $ok Then Return SetError(0, $status, True)
	Return SetError($err, $status, False)
EndFunc
