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

	; Update-check proxy (settings window).
	$g_checkProxyEnabled = StringLower(StringStripWS(IniRead($g_iniFile, 'Internet', 'CheckProxyEnabled', $g_checkProxyEnabled), 3))
	If $g_checkProxyEnabled <> 'yes' And $g_checkProxyEnabled <> 'no' Then $g_checkProxyEnabled = 'no'
	$g_checkProxyServer = StringStripWS(IniRead($g_iniFile, 'Internet', 'CheckProxyServer', $g_checkProxyServer), 3)

	; Download proxy (download window).
	$g_dlProxyEnabled = StringLower(StringStripWS(IniRead($g_iniFile, 'Internet', 'DownloadProxyEnabled', $g_dlProxyEnabled), 3))
	If $g_dlProxyEnabled <> 'yes' And $g_dlProxyEnabled <> 'no' Then $g_dlProxyEnabled = 'no'
	$g_dlProxyServer = StringStripWS(IniRead($g_iniFile, 'Internet', 'DownloadProxyServer', $g_dlProxyServer), 3)

	; Accelerated download links (built-in GitHub download accelerators).
	$g_dlAccelEnabled = StringLower(StringStripWS(IniRead($g_iniFile, 'Internet', 'DownloadAccelEnabled', $g_dlAccelEnabled), 3))
	If $g_dlAccelEnabled <> 'yes' And $g_dlAccelEnabled <> 'no' Then $g_dlAccelEnabled = 'no'
	$g_dlAccelSelected = StringStripWS(IniRead($g_iniFile, 'Internet', 'DownloadAccelSelected', $g_dlAccelSelected), 3)
	If Not _AccelIsKnown($g_dlAccelSelected) Then $g_dlAccelSelected = $g_accelDefaults[0]
	$g_dlAccelCustomEnabled = StringLower(StringStripWS(IniRead($g_iniFile, 'Internet', 'DownloadAccelCustomEnabled', $g_dlAccelCustomEnabled), 3))
	If $g_dlAccelCustomEnabled <> 'yes' And $g_dlAccelCustomEnabled <> 'no' Then $g_dlAccelCustomEnabled = 'no'
	$g_dlAccelCustom = StringStripWS(IniRead($g_iniFile, 'Internet', 'DownloadAccelCustom', $g_dlAccelCustom), 3)

	; Migration from the old single-proxy configuration: ProxyMode=manual
	; becomes the check proxy; the accelerator keys become the download
	; accelerator keys. Only applied when the new keys are absent.
	Local $oldMode = StringLower(StringStripWS(IniRead($g_iniFile, 'Internet', 'ProxyMode', ''), 3))
	Local $oldServer = StringStripWS(IniRead($g_iniFile, 'Internet', 'ProxyServer', ''), 3)
	If IniRead($g_iniFile, 'Internet', 'CheckProxyEnabled', '') = '' And $oldMode = 'manual' And $oldServer <> '' Then
		$g_checkProxyEnabled = 'yes'
		$g_checkProxyServer = $oldServer
	EndIf
	If IniRead($g_iniFile, 'Internet', 'DownloadAccelEnabled', '') = '' Then
		Local $oldAccel = StringLower(StringStripWS(IniRead($g_iniFile, 'Internet', 'AccelEnabled', ''), 3))
		If $oldAccel = 'yes' Or $oldAccel = 'no' Then $g_dlAccelEnabled = $oldAccel
		Local $oldAccelSel = StringStripWS(IniRead($g_iniFile, 'Internet', 'AccelSelected', ''), 3)
		If $oldAccelSel <> '' Then $g_dlAccelSelected = $oldAccelSel
		Local $oldAccelCustomEn = StringLower(StringStripWS(IniRead($g_iniFile, 'Internet', 'AccelCustomEnabled', ''), 3))
		If $oldAccelCustomEn = 'yes' Or $oldAccelCustomEn = 'no' Then $g_dlAccelCustomEnabled = $oldAccelCustomEn
		Local $oldAccelCustom = StringStripWS(IniRead($g_iniFile, 'Internet', 'AccelCustom', ''), 3)
		If $oldAccelCustom <> '' Then $g_dlAccelCustom = $oldAccelCustom
	EndIf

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
	IniWrite($g_iniFile, 'Internet', 'CheckProxyEnabled', $g_checkProxyEnabled)
	IniWrite($g_iniFile, 'Internet', 'CheckProxyServer', $g_checkProxyServer)
	IniWrite($g_iniFile, 'Internet', 'DownloadProxyEnabled', $g_dlProxyEnabled)
	IniWrite($g_iniFile, 'Internet', 'DownloadProxyServer', $g_dlProxyServer)
	IniWrite($g_iniFile, 'Internet', 'DownloadAccelEnabled', $g_dlAccelEnabled)
	IniWrite($g_iniFile, 'Internet', 'DownloadAccelSelected', $g_dlAccelSelected)
	IniWrite($g_iniFile, 'Internet', 'DownloadAccelCustomEnabled', $g_dlAccelCustomEnabled)
	IniWrite($g_iniFile, 'Internet', 'DownloadAccelCustom', $g_dlAccelCustom)

	IniWrite($g_iniFile, 'Extract', 'StripRootFolder', $g_stripRoot)
	IniWrite($g_iniFile, 'Extract', 'DeleteDownloadedFiles', $g_deleteDownloaded)
	IniWrite($g_iniFile, 'Extract', 'BinPath', $g_binPath)
	IniWrite($g_iniFile, 'Extract', 'ExtractExe', $g_extractExe)
	IniWrite($g_iniFile, 'Extract', 'ExeInnerName', $g_exeInnerName)
	IniWrite($g_iniFile, 'Extract', 'ExtractMode', $g_extractMode)

	IniWrite($g_iniFile, 'Meta', 'ConfigVersion', '1')
	LogW('Settings written to: ' & $g_iniFile)
EndFunc

; Delete the records of the last update (the runtime-state keys of [General]),
; so the next check treats the software as never updated and offers the latest
; release for download again. Used by the "Reset update" button of the check
; window. The user configuration ([Internet] / [Extract] / [Meta]) is kept.
Func ResetUpdateState()
	IniDelete($g_iniFile, 'General', 'LastUpdatedVersion')
	IniDelete($g_iniFile, 'General', 'LastUpdatedRepo')
	IniDelete($g_iniFile, 'General', 'LastReleaseUrl')
	IniDelete($g_iniFile, 'General', 'LastReleaseId')
	IniDelete($g_iniFile, 'General', 'LastReleasePublishedAt')
	LogW('Update state reset: last-update records deleted from ' & $g_iniFile)
EndFunc

; Persist only the download-window network configuration (download proxy +
; accelerators). Called when the user clicks Start/Pause in the download
; window, so the chosen combination survives a restart.
Func SaveDownloadSettings()
	IniWrite($g_iniFile, 'Internet', 'DownloadProxyEnabled', $g_dlProxyEnabled)
	IniWrite($g_iniFile, 'Internet', 'DownloadProxyServer', $g_dlProxyServer)
	IniWrite($g_iniFile, 'Internet', 'DownloadAccelEnabled', $g_dlAccelEnabled)
	IniWrite($g_iniFile, 'Internet', 'DownloadAccelSelected', $g_dlAccelSelected)
	IniWrite($g_iniFile, 'Internet', 'DownloadAccelCustomEnabled', $g_dlAccelCustomEnabled)
	IniWrite($g_iniFile, 'Internet', 'DownloadAccelCustom', $g_dlAccelCustom)
	LogW('Download settings written to: ' & $g_iniFile)
EndFunc

