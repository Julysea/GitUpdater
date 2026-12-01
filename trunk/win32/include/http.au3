#include-once
; ---------------------------------------------------------------------------
; HTTP client
;
; Thin wrapper over net.au3 (libcurl). GitHub requests get the JSON Accept
; header and, when configured, the API token; other hosts never see the token.
; ---------------------------------------------------------------------------
Func HttpGet($url)
	Local $headers = 'Accept: application/json, */*'
	Local $text = ''
	Local $err = 0
	Local $status = 0

	; The API token is a GitHub token, so never send it to other hosts.
	If IsGithubHost(UrlHost($url)) Then
		$headers = 'Accept: application/vnd.github+json'
		If $g_apiToken <> '' Then $headers &= @CRLF & 'Authorization: Bearer ' & $g_apiToken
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

Func HttpGetWithSettings($url)
	Local $json = HttpGet($url)
	If @error Then
		; Return error code so caller can decide what to do
		Return SetError(@error, @extended, '')
	EndIf
	Return $json
EndFunc
