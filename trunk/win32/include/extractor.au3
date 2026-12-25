#include-once
; ---------------------------------------------------------------------------
; Extraction worker (child process)
;
; The main process runs the extraction in a child process (see
; RunProcessDownload in archive.au3) so the status window keeps responding
; while a large archive is extracted and copied. This module is the child's
; entry point: it is started with the --extract-worker command line, loads
; the settings, runs ProcessDownload and writes the result to a result file
; that the parent reads back.
;
; Command line:
;   GitUpdater.exe --extract-worker <archive> <destDir> <version> <tmpDir> <resultFile>
;
; Result file ([Result] section):
;   Success       1 = ProcessDownload succeeded, 0 = failed
;   DidProcess    1 = files were installed, 0 = download only
;   ProbeRejected 1 = the exe probe found a plain executable (download only)
; ---------------------------------------------------------------------------

Func RunExtractWorker()
	; Guard against a misaligned command line (e.g. a duplicated script path):
	; fail loudly in the log instead of extracting the wrong thing.
	If $CmdLine[0] < 5 Or StringLower($CmdLine[1]) <> '--extract-worker' Then
		LogW('[ERROR] Extract worker started with unexpected arguments: ' & $CmdLineRaw)
		Exit 1
	EndIf

	; $CmdLine[1] is the --extract-worker switch itself; the arguments follow.
	Local $archive = $CmdLine[2]
	Local $destDir = $CmdLine[3]
	Local $version = $CmdLine[4]
	Local $resultFile = $CmdLine[5]
	Local $rc = False
	Local $didProcess = False
	Local $probeRejected = False

	; The worker only extracts; it never shows a window and never exits the
	; process through the normal exit helpers (those would touch the ini and
	; the download cleanup, which belong to the parent).
	LoadSettings()
	SetLanguage()
	; FindAppDir prefers the expected exe name; the parent computes it during
	; the check, so the worker derives it from the configured URL as well.
	$g_processName = GetProcessName($g_softwareUrl)

	LogW('******** Extract worker starting ********')
	LogW('Archive: ' & $archive)
	LogW('Destination: ' & $destDir)
	LogW('Version: ' & $version)

	$rc = ProcessDownload($archive, $destDir, $version)
	$didProcess = $g_didProcess
	$probeRejected = $g_exeProbeRejected

	IniWrite($resultFile, 'Result', 'Success', $rc ? 1 : 0)
	IniWrite($resultFile, 'Result', 'DidProcess', $didProcess ? 1 : 0)
	IniWrite($resultFile, 'Result', 'ProbeRejected', $probeRejected ? 1 : 0)

	LogW('******** Extract worker finished (Success=' & $rc & ', DidProcess=' & $didProcess & ', ProbeRejected=' & $probeRejected & ') ********')
	Exit
EndFunc