#include-once
; ---------------------------------------------------------------------------
; HTTP client
;
; Thin wrapper over net.au3 (libcurl). GitHub requests get the JSON Accept
; header; access is anonymous (no token).
; ---------------------------------------------------------------------------
Func HttpGet($url)
	Local $headers = 'Accept: application/json, */*'
	Local $text = ''
	Local $err = 0
	Local $status = 0

	If IsGithubHost(UrlHost($url)) Then
		$headers = 'Accept: application/vnd.github+json'
	EndIf

	$text = NetGet($url, $headers)
	$err = @error
	$status = @extended

	$g_lastHttpStatus = $status
	If $err Then
		If $err = 10 Then
			LogW('[ERROR] HTTP ' & $status & ': ' & $url)
			If $text <> '' Then LogW('HTTP response: ' & StringLeft($text, 1000))
		Else
			; Transport/TLS/proxy failure; net.au3 already logged the detail.
			LogW('[ERROR] Network request failed (' & $err & '): ' & $url)
		EndIf
		Return SetError($err, $status, '')
	EndIf
	Return $text
EndFunc
