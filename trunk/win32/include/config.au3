#include-once
; ---------------------------------------------------------------------------
; Configuration (gitupdater.ini) load and save
; ---------------------------------------------------------------------------
Func LoadSettings()
	$g_softwareUrl = IniRead($g_iniFile, 'Internet', 'SoftwareUrl', $g_softwareUrl)
	$g_assetFile = IniRead($g_iniFile, 'Internet', 'AssetFile', $g_assetFile)
	$g_userAgent = IniRead($g_iniFile, 'Internet', 'UserAgent', $g_userAgent)
	$g_downloadRetries = Int(IniRead($g_iniFile, 'Internet', 'DownloadRetries', $g_downloadRetries))
	If $g_downloadRetries < 0 Then $g_downloadRetries = 0
	$g_downloadSegments = Int(IniRead($g_iniFile, 'Internet', 'DownloadSegments', $g_downloadSegments))
	If $g_downloadSegments < 1 Then $g_downloadSegments = 1
	$g_segmentThreshold = Int(IniRead($g_iniFile, 'Internet', 'SegmentThreshold', $g_segmentThreshold))
	If $g_segmentThreshold < 0 Then $g_segmentThreshold = 0
	$g_proxyMode = StringLower(StringStripWS(IniRead($g_iniFile, 'Internet', 'ProxyMode', $g_proxyMode), 3))
	If $g_proxyMode <> 'manual' And $g_proxyMode <> 'none' Then $g_proxyMode = 'system'
	$g_proxyServer = StringStripWS(IniRead($g_iniFile, 'Internet', 'ProxyServer', $g_proxyServer), 3)
	$g_proxyBypass = StringStripWS(IniRead($g_iniFile, 'Internet', 'ProxyBypass', $g_proxyBypass), 3)

	; Accelerated download links (built-in GitHub download accelerators).
	$g_accelEnabled = StringLower(StringStripWS(IniRead($g_iniFile, 'Internet', 'AccelEnabled', $g_accelEnabled), 3))
	If $g_accelEnabled <> 'yes' And $g_accelEnabled <> 'no' Then $g_accelEnabled = 'no'
	$g_accelSelected = StringStripWS(IniRead($g_iniFile, 'Internet', 'AccelSelected', $g_accelSelected), 3)
	If Not _AccelIsKnown($g_accelSelected) Then $g_accelSelected = $g_accelDefaults[0]
	$g_accelCustomEnabled = StringLower(StringStripWS(IniRead($g_iniFile, 'Internet', 'AccelCustomEnabled', $g_accelCustomEnabled), 3))
	If $g_accelCustomEnabled <> 'yes' And $g_accelCustomEnabled <> 'no' Then $g_accelCustomEnabled = 'no'
	$g_accelCustom = StringStripWS(IniRead($g_iniFile, 'Internet', 'AccelCustom', $g_accelCustom), 3)

	$g_stripRoot = IniRead($g_iniFile, 'Extract', 'StripRootFolder', $g_stripRoot)
	$g_deleteDownloaded = IniRead($g_iniFile, 'Extract', 'DeleteDownloadedFiles', $g_deleteDownloaded)
	$g_binPath = IniRead($g_iniFile, 'Extract', 'BinPath', $g_binPath)
	$g_extractExe = StringLower(StringStripWS(IniRead($g_iniFile, 'Extract', 'ExtractExe', $g_extractExe), 3))
	If $g_extractExe <> 'yes' And $g_extractExe <> 'no' Then $g_extractExe = 'no'
	$g_exeInnerName = StringStripWS(IniRead($g_iniFile, 'Extract', 'ExeInnerName', $g_exeInnerName), 3)
	; ExtractMode: 'none' | 'archive' | 'exe'. Derived from the legacy keys
	; when the new key is absent, so old ini files keep working.
	$g_extractMode = StringLower(StringStripWS(IniRead($g_iniFile, 'Extract', 'ExtractMode', ''), 3))
	If $g_extractMode <> 'archive' And $g_extractMode <> 'exe' Then
		If $g_extractExe = 'yes' Then
			$g_extractMode = 'exe'
		ElseIf $g_binPath <> '' Then
			$g_extractMode = 'archive'
		Else
			$g_extractMode = 'none'
		EndIf
	EndIf
	$g_autoUpdate = StringLower(StringStripWS(IniRead($g_iniFile, 'General', 'AutoUpdate', $g_autoUpdate), 3))
	If $g_autoUpdate <> 'yes' And $g_autoUpdate <> 'no' Then $g_autoUpdate = 'yes'

	If $g_userAgent = '' Then $g_userAgent = 'GitUpdater/1.0'
	LogW('Settings loaded from: ' & $g_iniFile)
EndFunc

Func SaveSettings()
	IniWrite($g_iniFile, 'General', 'AutoUpdate', $g_autoUpdate)

	IniWrite($g_iniFile, 'Internet', 'SoftwareUrl', $g_softwareUrl)
	IniWrite($g_iniFile, 'Internet', 'AssetFile', $g_assetFile)
	IniWrite($g_iniFile, 'Internet', 'UserAgent', $g_userAgent)
	IniWrite($g_iniFile, 'Internet', 'DownloadRetries', $g_downloadRetries)
	IniWrite($g_iniFile, 'Internet', 'DownloadSegments', $g_downloadSegments)
	IniWrite($g_iniFile, 'Internet', 'SegmentThreshold', $g_segmentThreshold)
	IniWrite($g_iniFile, 'Internet', 'ProxyMode', $g_proxyMode)
	IniWrite($g_iniFile, 'Internet', 'ProxyServer', $g_proxyServer)
	IniWrite($g_iniFile, 'Internet', 'ProxyBypass', $g_proxyBypass)
	IniWrite($g_iniFile, 'Internet', 'AccelEnabled', $g_accelEnabled)
	IniWrite($g_iniFile, 'Internet', 'AccelSelected', $g_accelSelected)
	IniWrite($g_iniFile, 'Internet', 'AccelCustomEnabled', $g_accelCustomEnabled)
	IniWrite($g_iniFile, 'Internet', 'AccelCustom', $g_accelCustom)

	IniWrite($g_iniFile, 'Extract', 'StripRootFolder', $g_stripRoot)
	IniWrite($g_iniFile, 'Extract', 'DeleteDownloadedFiles', $g_deleteDownloaded)
	IniWrite($g_iniFile, 'Extract', 'BinPath', $g_binPath)
	IniWrite($g_iniFile, 'Extract', 'ExtractExe', $g_extractExe)
	IniWrite($g_iniFile, 'Extract', 'ExeInnerName', $g_exeInnerName)
	IniWrite($g_iniFile, 'Extract', 'ExtractMode', $g_extractMode)

	IniWrite($g_iniFile, 'Meta', 'ConfigVersion', '1')
	LogW('Settings written to: ' & $g_iniFile)
EndFunc

