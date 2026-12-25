#include-once
; ---------------------------------------------------------------------------
; Archive extraction and installation
; ---------------------------------------------------------------------------
#include <File.au3>
#include <ProgressConstants.au3>

Func GetArchiveKind($fileName)
	Local $s = StringLower($fileName)
	If StringRight($s, 4) = '.zip' Then Return 'zip'
	If StringRight($s, 3) = '.7z' Then Return '7z'
	If StringRight($s, 4) = '.rar' Then Return 'rar'
	If StringRight($s, 7) = '.tar.gz' Then Return 'tar'
	If StringRight($s, 8) = '.tar.bz2' Then Return 'tar'
	If StringRight($s, 8) = '.tar.zst' Then Return 'tar'
	If StringRight($s, 7) = '.tar.xz' Then Return 'tar'
	If StringRight($s, 4) = '.tar' Then Return 'tar'
	If StringRight($s, 4) = '.tgz' Then Return 'tar'
	If StringRight($s, 5) = '.tbz2' Then Return 'tar'
	If StringRight($s, 4) = '.tbz' Then Return 'tar'
	If StringRight($s, 4) = '.txz' Then Return 'tar'
	If StringRight($s, 4) = '.exe' And $g_extractExe = 'yes' Then Return 'exe'
	Return ''
EndFunc

; ---------------------------------------------------------------------------
; Embedded 7-Zip: extract 7z.exe + 7z.dll from the GitUpdater exe into
; %TEMP%\GitUpdater_7zip\ on first use, so the user does not need to install
; 7-Zip. Falls back to the system 7-Zip (Find7Zip) when extraction fails.
; ---------------------------------------------------------------------------
Global $g_7zipDir = ''          ; Resolved path to the embedded 7-Zip folder
Global $g_7zipReady = False     ; True once the embedded 7-Zip is extracted

; Ensure the embedded 7-Zip is available. Returns the path to 7z.exe, or ''
; when neither the embedded copy nor a system 7-Zip can be found.
Func Ensure7Zip()
	If $g_7zipReady Then Return $g_7zipDir & '\7z.exe'

	$g_7zipDir = @TempDir & '\GitUpdater_7zip'
	Local $exePath = $g_7zipDir & '\7z.exe'
	Local $dllPath = $g_7zipDir & '\7z.dll'

	; Already extracted?
	If FileExists($exePath) And FileExists($dllPath) Then
		$g_7zipReady = True
		Return $exePath
	EndIf

	; Create the folder and extract the embedded files.
	DirCreate($g_7zipDir)
	If Not FileExists($g_7zipDir) Then
		LogW('[WARN] Could not create 7-Zip folder: ' & $g_7zipDir)
		Return Find7Zip()
	EndIf

	FileInstall('lib\7zip\7z.exe', $exePath, 1)
	FileInstall('lib\7zip\7z.dll', $dllPath, 1)

	If FileExists($exePath) And FileExists($dllPath) Then
		$g_7zipReady = True
		LogW('Embedded 7-Zip extracted to: ' & $g_7zipDir)
		Return $exePath
	EndIf

	LogW('[WARN] Embedded 7-Zip extraction failed, falling back to system 7-Zip')
	Return Find7Zip()
EndFunc

; Probe whether a file is a supported archive/installer using 7-Zip.
; Returns True when 7z.exe can list the file as a real archive/installer
; (exit code 0 and at least one non-PE type), False otherwise.
;
; Note: 7-Zip's built-in PE handler lists ANY PE executable as an archive
; (Type = PE), but those entries are just raw PE sections (.text, .rdata,
; .rsrc, ...), not installer payloads. Extracting them would dump garbage
; into the install directory, so plain PE files are treated as
; non-extractable (download only).
Func ProbeArchive($filePath, $sevenZip)
	If $sevenZip = '' Then Return False
	If Not FileExists($filePath) Then Return False

	; Capture the -slt listing into a temp file. RunWait's @extended is the
	; reliable exit code (ProcessWaitClose's @extended is not). The whole
	; command is wrapped in an extra pair of quotes so cmd /c keeps the inner
	; quotes intact (otherwise the redirection would be mangled).
	Local $tmpOut = @TempDir & '\gitupdater_probe_' & Random(100000, 999999, 1) & '.txt'
	Local $cmd = '"' & $sevenZip & '" l -slt "' & $filePath & '" > "' & $tmpOut & '" 2>nul'
	RunWait(@ComSpec & ' /c "' & $cmd & '"', '', @SW_HIDE)
	Local $iRc = @extended

	Local $sOut = ''
	If FileExists($tmpOut) Then
		$sOut = FileRead($tmpOut)
		FileDelete($tmpOut)
	EndIf

	If $iRc <> 0 Then Return False

	; Parse the archive types reported by 7-Zip. If the output could not be
	; captured, fall back to the exit code only (previous behaviour).
	Local $aType = StringRegExp($sOut, '(?m)^Type\s*=\s*(.+?)\s*$', 3)
	If Not IsArray($aType) Then Return True

	; Nested containers report multiple Type lines (e.g. NSIS: PE + Nsis);
	; only reject when every type is PE (plain executable).
	Local $sTypes = ''
	Local $i = 0
	Local $bAllPE = True
	For $i = 0 To UBound($aType) - 1
		If $sTypes <> '' Then $sTypes &= ', '
		$sTypes &= $aType[$i]
		If StringUpper($aType[$i]) <> 'PE' Then $bAllPE = False
	Next
	If $bAllPE Then
		LogW('7-Zip reports plain PE executable (not an installer/archive), skip extraction; types: ' & $sTypes)
		Return False
	EndIf
	LogW('7-Zip probe detected archive type(s): ' & $sTypes)
	Return True
EndFunc

; Check whether a directory contains only PE section entries, i.e. the dump
; 7-Zip produces when it "extracts" a plain PE executable via its PE handler
; (.text, .rdata, .rsrc, CERTIFICATE, ...). Returns True when every top-level
; entry is a known PE section name, False otherwise (including an empty dir).
Func IsPeSectionDump($dir)
	Local $peNames = StringSplit('.text|.rdata|.data|.pdata|.tls|_rdata|.reloc|.rsrc|.didat|.srdata|certificate', '|', 2)
	Local $hFind = FileFindFirstFile($dir & '\*')
	Local $name = ''
	Local $count = 0
	Local $peCount = 0
	Local $i = 0
	If $hFind = -1 Then Return False

	While True
		$name = FileFindNextFile($hFind)
		If @error Then ExitLoop
		$count += 1
		For $i = 0 To UBound($peNames) - 1
			If StringCompare($name, $peNames[$i], 0) = 0 Then
				$peCount += 1
				ExitLoop
			EndIf
		Next
	WEnd
	FileClose($hFind)

	If $count = 0 Then Return False
	Return ($peCount = $count)
EndFunc

; Recursively find files matching a name pattern (supports * wildcard) inside
; a directory. Returns an array of full paths, or an empty array.
Func FindFilesRecursive($dir, $pattern)
	Local $results = ''
	Local $hFind = FileFindFirstFile($dir & '\*')
	Local $name = ''
	Local $fullPath = ''
	Local $isDir = 0

	If $hFind = -1 Then Return ''

	While True
		$name = FileFindNextFile($hFind)
		If @error Then ExitLoop
		$fullPath = $dir & '\' & $name
		$isDir = @extended

		If $isDir Then
			; Recurse into subdirectory
			Local $subResults = FindFilesRecursive($fullPath, $pattern)
			If $subResults <> '' Then
				If $results = '' Then
					$results = $subResults
				Else
					$results &= '|' & $subResults
				EndIf
			EndIf
		Else
			; Match against pattern (case-insensitive, supports *)
			; Convert wildcard pattern to regex: escape regex special chars first,
			; then replace * with .* (the wildcard we support)
			Local $regexPattern = StringRegExpReplace($pattern, '([.+\[\](){}^$|?\\])', '\\$1')
			$regexPattern = StringReplace($regexPattern, '*', '.*')
			If StringRegExp($name, '(?i)^' & $regexPattern & '$') Then
				If $results = '' Then
					$results = $fullPath
				Else
					$results &= '|' & $fullPath
				EndIf
			EndIf
		EndIf
	WEnd
	FileClose($hFind)
	Return $results
EndFunc

; Extract an exe installer: first layer (the exe itself), then any embedded
; archives found inside. Returns True on success.
; $exePath: the downloaded exe file
; $tmpDir: temporary extraction directory (already created)
; $sevenZip: path to 7z.exe
Func ExtractExeInstaller($exePath, $tmpDir, $sevenZip)
	Local $innerName = StringStripWS($g_exeInnerName, 3)
	Local $filesStr = ''
	Local $files = 0
	Local $i = 0
	Local $extracted = 0

	; First layer: extract the exe itself
	LogW('Extracting exe first layer: ' & $exePath)
	Local $cmd = '"' & $sevenZip & '" x -y -o"' & $tmpDir & '" "' & $exePath & '"'
	Local $rc = RunWait($cmd, '', @SW_HIDE)
	If $rc <> 0 Then
		LogW('[ERROR] Exe first layer extraction failed, exit code=' & $rc)
		Return False
	EndIf

	; Defensive check: if the first layer produced only PE section entries
	; (.text, .rdata, ...), the file is a plain PE executable that 7-Zip
	; merely "listed" via its PE handler. Abort so the caller treats it as
	; download-only instead of copying garbage into the install directory.
	If IsPeSectionDump($tmpDir) Then
		LogW('[ERROR] First layer contains only PE sections (plain executable), aborting')
		DirRemove($tmpDir, 1)
		Return False
	EndIf

	; Find embedded archives to extract (second layer)
	If $innerName <> '' Then
		; User specified a name pattern: search for it
		LogW('Searching for embedded archive: ' & $innerName)
		$filesStr = FindFilesRecursive($tmpDir, $innerName)
	Else
		; Auto-scan: find all known archive extensions
		LogW('Auto-scanning for embedded archives...')
		Local $exts = '.7z|.zip|.nupkg|.msi|.cab|.tar|.gz|.bz2|.xz|.tgz|.tbz2|.txz'
		$filesStr = FindFilesRecursive($tmpDir, '*')
		; Filter by extension
		Local $filtered = ''
		If $filesStr <> '' Then
			Local $allFiles = StringSplit($filesStr, '|', 2)
			For $i = 0 To UBound($allFiles) - 1
				Local $ext = StringLower(StringRegExpReplace($allFiles[$i], '^.*\.', '.'))
				If StringInStr($exts, $ext) > 0 Then
					If $filtered = '' Then
						$filtered = $allFiles[$i]
					Else
						$filtered &= '|' & $allFiles[$i]
					EndIf
				EndIf
			Next
		EndIf
		$filesStr = $filtered
	EndIf

	If $filesStr = '' Then
		LogW('No embedded archives found')
		Return True
	EndIf

	Local $fileList = StringSplit($filesStr, '|', 2)
	LogW('Found ' & UBound($fileList) & ' embedded archive(s)')

	; Extract each embedded archive into a subdirectory named after the file
	For $i = 0 To UBound($fileList) - 1
		Local $innerFile = $fileList[$i]
		Local $baseName = StringRegExpReplace($innerFile, '^.*[\\/]', '')
		Local $baseNameNoExt = StringRegExpReplace($baseName, '\.[^.]+$', '')
		Local $subDir = $tmpDir & '\' & $baseNameNoExt

		LogW('Extracting embedded archive: ' & $innerFile & ' -> ' & $subDir)
		DirCreate($subDir)
		$cmd = '"' & $sevenZip & '" x -y -o"' & $subDir & '" "' & $innerFile & '"'
		$rc = RunWait($cmd, '', @SW_HIDE)
		If $rc = 0 Then
			$extracted += 1
			; Delete the embedded archive after successful extraction
			FileDelete($innerFile)
			LogW('Deleted embedded archive: ' & $innerFile)
		Else
			LogW('[WARN] Embedded archive extraction failed (exit code=' & $rc & '): ' & $innerFile)
		EndIf
	Next

	If $extracted = 0 Then
		LogW('[ERROR] No embedded archives could be extracted')
		Return False
	EndIf

	Return True
EndFunc

Func ProcessDownload($archive, $destDir, $newTag)
	Local $tmpDir = $destDir & '.gitupdater_tmp'
	Local $kind = GetArchiveKind($archive)
	Local $cmd = ''
	Local $rc = 0
	Local $srcDir = ''
	Local $root = ''
	Local $copyOk = False
	Local $sevenZip = ''
	Local $binDir = ''
	Local $oldDirs = 0
	Local $ver = StringRegExpReplace($newTag, '^[vVMm]', '')

	$g_didProcess = False
	$g_exeProbeRejected = False

	If Not FileExists($archive) Then
		LogW('[ERROR] File not found: ' & $archive)
		Return False
	EndIf

	If $kind = '' Then
		LogW('Download only: unsupported archive format for ' & $archive)
		Return True
	EndIf

	; For exe files: probe first. If the probe fails, treat as download-only.
	If $kind = 'exe' Then
		$sevenZip = Ensure7Zip()
		If $sevenZip = '' Then
			LogW('[WARN] 7-Zip not available (embedded or system), exe probe skipped')
			Return True
		EndIf
		If Not ProbeArchive($archive, $sevenZip) Then
			LogW('Exe probe failed (not a supported archive/installer), download only: ' & $archive)
			$g_exeProbeRejected = True
			Return True
		EndIf
		LogW('Exe probe succeeded, will extract: ' & $archive)
	EndIf

	DirRemove($tmpDir, 1)
	If Not DirCreate($tmpDir) Then
		LogW('[ERROR] Could not create temp folder: ' & $tmpDir)
		Return False
	EndIf

	Switch $kind
		Case 'zip'
			$cmd = "powershell -NoProfile -ExecutionPolicy Bypass -Command ""Expand-Archive -LiteralPath '" & $archive & "' -DestinationPath '" & $tmpDir & "' -Force"""
		Case '7z', 'rar'
			$sevenZip = Find7Zip()
			If $sevenZip <> '' Then
				$cmd = '"' & $sevenZip & '" x -y -o"' & $tmpDir & '" "' & $archive & '"'
			Else
				LogW('[WARN] 7-Zip not found, trying tar for ' & $kind)
				$cmd = 'tar -xf "' & $archive & '" -C "' & $tmpDir & '"'
			EndIf
		Case 'exe'
			; Exe extraction is handled by ExtractExeInstaller (two layers)
			If Not ExtractExeInstaller($archive, $tmpDir, $sevenZip) Then
				LogW('[ERROR] Exe extraction failed: ' & $archive)
				DirRemove($tmpDir, 1)
				Return False
			EndIf
			; After exe extraction, the content is in subdirectories of tmpDir.
			; Skip the normal extraction step and go directly to copy logic.
			$srcDir = $tmpDir
			If $g_stripRoot = 'yes' Then
				$root = FindSingleRoot($tmpDir)
				If $root <> '' Then $srcDir = $root
			EndIf
			; For exe, we need to find the actual app directory (where the main exe is)
			; The embedded archives were extracted into subdirs like "app-64\"
			; We need to locate the directory containing the target executable
			Local $appDir = FindAppDir($tmpDir)
			If $appDir <> '' Then
				$srcDir = $appDir
				LogW('Found app directory: ' & $appDir)
			Else
				; No app directory found: remove NSIS shell files so they
				; don't get copied to the install directory.
				LogW('[WARN] App directory not found, cleaning shell files')
				CleanExeShellFiles($tmpDir)
			EndIf
		Case Else
			$cmd = 'tar -xf "' & $archive & '" -C "' & $tmpDir & '"'
	EndSwitch

	; Skip extraction for exe (already done by ExtractExeInstaller)
	If $kind <> 'exe' Then
		LogW('Extracting (' & $kind & '): ' & $cmd)
		$rc = RunWait($cmd, $destDir, @SW_HIDE)
		If @error <> 0 Or $rc <> 0 Then
			LogW('[ERROR] Extraction failed, @error=' & @error & ', exit code=' & $rc)
			DirRemove($tmpDir, 1)
			Return False
		EndIf
	EndIf

	; Locate the configured path inside the extracted archive.
	; For exe the source directory was already resolved above (FindAppDir),
	; so skip this block to avoid overwriting it.
	If $kind <> 'exe' Then
		If $g_binPath <> '' Then
			$binDir = FindPathInArchive($tmpDir, $g_binPath)
			If $binDir <> '' Then
				$srcDir = $binDir
				LogW('Using configured path: ' & $binDir)
			Else
				LogW('[WARN] Configured path not found in archive: ' & $g_binPath & ' (extracting all)')
			EndIf
		EndIf
		If $binDir = '' Then
			$srcDir = $tmpDir
			If $g_stripRoot = 'yes' Then
				$root = FindSingleRoot($tmpDir)
				If $root <> '' Then $srcDir = $root
			EndIf
		EndIf
	EndIf

	LogW('Copying extracted files: ' & $srcDir & ' -> ' & $destDir)
	$copyOk = CopyTree($srcDir, $destDir)
	If Not $copyOk Then
		LogW('[ERROR] Some files could not be copied. Temporary folder kept: ' & $tmpDir)
		DirRemove($tmpDir, 1)
		Return False
	EndIf

	; Remove old version directories (directories whose name starts with a version pattern)
	$oldDirs = RemoveOldVersionDirs($destDir, $ver)
	If $oldDirs > 0 Then
		LogW('Removed ' & $oldDirs & ' old version directory(ies)')
	EndIf

	DirRemove($tmpDir, 1)
	$g_didProcess = True
	Return True
EndFunc

; Run ProcessDownload in a child process so the status window keeps
; responding while a large archive is extracted and copied (the old
; synchronous call blocked the GUI thread and Windows marked the window
; "not responding"). The child writes its result to a result file; this
; function pumps the window's messages until the child exits, then restores
; the result globals ($g_didProcess / $g_exeProbeRejected) for the caller.
;
; Closing the window during the extraction hides it and exits the main
; process; the child keeps extracting and installing, so the update is not
; interrupted.
; Returns True on success (same meaning as ProcessDownload).
Func RunProcessDownload($archive, $destDir, $newTag)
	Local $resultFile = $destDir & '.gitupdater_result.ini'
	Local $msg = 0
	Local $closed = False
	Local $ok = False

	; The child loads the settings itself (same ini as the parent).
	; In a compiled exe @AutoItExe and @ScriptFullPath are the same file and
	; the exe does not take a script-path argument, so the path is passed
	; once; only in script mode (AutoIt3.exe) the script path is needed.
	Local $cmd = '"' & @AutoItExe & '"'
	If @AutoItExe <> @ScriptFullPath Then $cmd &= ' "' & @ScriptFullPath & '"'
	$cmd &= ' --extract-worker "' & $archive & '" "' & $destDir & '" "' & $newTag & '" "' & $resultFile & '"'
	LogW('Starting extract worker: ' & $cmd)
	Local $pid = Run($cmd, '', @SW_HIDE)
	If $pid = 0 Then
		LogW('[ERROR] Could not start the extract worker; falling back to in-process extraction')
		Return ProcessDownload($archive, $destDir, $newTag)
	EndIf

	; Marquee progress bar while the worker runs (UI_SPEC 8: long operations
	; must pump messages). The control is created here and destroyed before
	; returning, so the window layout is unchanged afterwards.
	Local $progress = 0
	If $g_statusForm <> 0 Then
		$progress = GUICtrlCreateProgress($g_margin, 220, $g_contentW, 18, $PBS_MARQUEE)
		GUICtrlSendMsg($progress, $PBM_SETMARQUEE, 1, 30)
	EndIf

	; Pump the window's messages until the worker exits. The Close button and
	; the window's X hide the window and exit the main process; the child
	; keeps running (its exit is not waited for any more).
	While ProcessExists($pid)
		$msg = GUIGetMsg()
		If $msg <> 0 Then
			If _HandleLinkClick($msg) Then ContinueLoop
			If $msg = $GUI_EVENT_CLOSE Or $msg = $g_statusCloseButton Then
				LogW('Window closed during extraction; the worker keeps running')
				$closed = True
				ExitLoop
			EndIf
			If $msg = $g_statusOpenFolderButton Then
				LogW('Opening install folder: ' & $g_installPath)
				ShellExecute($g_installPath)
			EndIf
		EndIf
		Sleep(50)
	WEnd

	If $progress <> 0 Then
		GUICtrlSendMsg($progress, $PBM_SETMARQUEE, 0, 0)
		GUICtrlDelete($progress)
	EndIf

	If $closed Then okExit()

	; Read the worker's result. A missing result file means the worker died
	; unexpectedly; treat it as a failure (the caller shows the error).
	If Not FileExists($resultFile) Then
		LogW('[ERROR] Extract worker produced no result file')
		Return False
	EndIf
	$ok = (IniRead($resultFile, 'Result', 'Success', '0') = '1')
	$g_didProcess = (IniRead($resultFile, 'Result', 'DidProcess', '0') = '1')
	$g_exeProbeRejected = (IniRead($resultFile, 'Result', 'ProbeRejected', '0') = '1')
	FileDelete($resultFile)
	LogW('Extract worker finished: Success=' & $ok & ', DidProcess=' & $g_didProcess & ', ProbeRejected=' & $g_exeProbeRejected)
	Return $ok
EndFunc

; Find the directory at the given path (case-insensitive) inside $dir.
; Supports single-level paths like "BIN" or nested paths like "foo/bar".
; Windows separators and leading/trailing slashes are accepted as well:
; "foo\bar\", "\foo/bar" and "/foo//bar/" all mean "foo/bar".
Func FindPathInArchive($dir, $path)
	Local $parts = 0
	Local $current = $dir
	Local $i = 0

	$path = NormalizeArchivePath($path)
	If $path = '' Then Return ''

	$parts = StringSplit($path, '/', 2)
	For $i = 0 To UBound($parts) - 1
		If $parts[$i] = '' Or $parts[$i] = '.' Then ContinueLoop
		$current = FindChildDir($current, $parts[$i])
		If $current = '' Then Return ''
	Next
	Return $current
EndFunc

; Normalize a user-supplied archive path: trim spaces, treat "\" as "/",
; collapse duplicate separators and drop leading/trailing ones.
Func NormalizeArchivePath($path)
	$path = StringStripWS($path, 3)
	$path = StringReplace($path, '\', '/')
	While StringInStr($path, '//') > 0
		$path = StringReplace($path, '//', '/')
	WEnd
	$path = StringRegExpReplace($path, '^/+', '')
	$path = StringRegExpReplace($path, '/+$', '')
	Return $path
EndFunc

; Find a child directory named $name (case-insensitive) under $parent.
Func FindChildDir($parent, $name)
	Local $hFind = FileFindFirstFile($parent & '\*')
	Local $item = ''
	Local $isDir = 0

	While True
		$item = FileFindNextFile($hFind)
		If @error Then ExitLoop
		$isDir = @extended
		If $isDir And StringCompare($item, $name, 0) = 0 Then
			FileClose($hFind)
			Return $parent & '\' & $item
		EndIf
	WEnd
	FileClose($hFind)
	Return ''
EndFunc

Func FindSingleRoot($dir)
	Local $hFind = FileFindFirstFile($dir & '\*')
	Local $name = ''
	Local $name2 = ''
	Local $isDir = 0
	Local $more = False
	If $hFind = -1 Then Return ''

	$name = FileFindNextFile($hFind)
	If @error Then
		FileClose($hFind)
		Return ''
	EndIf
	$isDir = @extended

	$name2 = FileFindNextFile($hFind)
	$more = Not @error
	FileClose($hFind)

	If $more Then Return ''
	If $isDir And $name <> '' Then Return $dir & '\' & $name
	Return ''
EndFunc

; Remove directories in $destDir whose name looks like a version number
; but is NOT the current version. A version directory matches patterns like
; "156.0.8078", "156.0.8078.80", "156.0.8078_80", etc.
Func RemoveOldVersionDirs($destDir, $currentVer)
	Local $count = 0
	Local $hFind = FileFindFirstFile($destDir & '\*')
	Local $name = ''
	Local $isDir = 0
	Local $verPattern = '^\d+\.\d+'

	While True
		$name = FileFindNextFile($hFind)
		If @error Then ExitLoop
		$isDir = @extended
		If Not $isDir Then ContinueLoop

		; Skip if it matches the current version
		If StringInStr($name, $currentVer) > 0 Then ContinueLoop

		; Check if the name looks like a version directory
		If StringRegExp($name, $verPattern) Then
			Local $fullPath = $destDir & '\' & $name
			LogW('Removing old version directory: ' & $fullPath)
			DirRemove($fullPath, 1)
			If @error Then
				LogW('[WARN] Could not remove: ' & $fullPath)
			Else
				$count += 1
			EndIf
		EndIf
	WEnd
	FileClose($hFind)
	Return $count
EndFunc

Func CopyTree($srcDir, $dstDir)
	Local $hFind = FileFindFirstFile($srcDir & '\*')
	Local $ok = True
	Local $name = ''
	Local $src = ''
	Local $dst = ''
	If $hFind = -1 Then Return True

	While True
		$name = FileFindNextFile($hFind)
		If @error Then ExitLoop
		$src = $srcDir & '\' & $name
		$dst = $dstDir & '\' & $name
		If @extended Then
			If Not DirCreate($dst) And Not FolderExists($dst) Then
				LogW('[WARN] Could not create folder: ' & $dst)
				$ok = False
			EndIf
			If Not CopyTree($src, $dst) Then $ok = False
		Else
			If FileExists($dst) Then FileSetAttrib($dst, '-R')
			If Not FileCopy($src, $dst, 9) Then
				LogW('[WARN] Could not copy file: ' & $src & ' -> ' & $dst)
				$ok = False
			EndIf
		EndIf
	WEnd
	FileClose($hFind)
	Return $ok
EndFunc

Func Find7Zip()
	Local $candidates[3]
	Local $i = 0
	Local $tmp = @TempDir & '\gitupdater_where7z.txt'
	Local $line = ''

	$candidates[0] = EnvGet('ProgramFiles') & '\7-Zip\7z.exe'
	$candidates[1] = EnvGet('ProgramFiles(x86)') & '\7-Zip\7z.exe'
	$candidates[2] = @ProgramFilesDir & '\7-Zip\7z.exe'
	For $i = 0 To UBound($candidates) - 1
		If $candidates[$i] <> '\7-Zip\7z.exe' And FileExists($candidates[$i]) Then Return $candidates[$i]
	Next

	FileDelete($tmp)
	RunWait(@ComSpec & ' /c where 7z.exe > "' & $tmp & '" 2>nul', '', @SW_HIDE)
	If FileExists($tmp) Then
		$line = FileReadLine($tmp, 1)
		FileDelete($tmp)
		If $line <> '' And FileExists($line) Then Return $line
	EndIf

	Return ''
EndFunc

; Find the application directory inside the extracted exe installer.
; Looks for a directory containing the main executable (matching the repo name
; or any .exe that is not an uninstaller). Returns the directory path, or ''
; if not found.
Func FindAppDir($tmpDir)
	Local $hFind = FileFindFirstFile($tmpDir & '\*')
	Local $name = ''
	Local $fullPath = ''
	Local $isDir = 0
	Local $bestDir = ''
	Local $bestScore = 0

	; Derive the expected exe name from the tag/repo
	Local $expectedExe = ''
	If $g_processName <> '' Then $expectedExe = StringLower($g_processName)

	While True
		$name = FileFindNextFile($hFind)
		If @error Then ExitLoop
		$fullPath = $tmpDir & '\' & $name
		$isDir = @extended

		If $isDir Then
			; Check if this directory contains a main exe
			Local $exeFound = FindMainExe($fullPath, $expectedExe)
			If $exeFound <> '' Then
				; Score: prefer directories that contain the expected exe
				Local $score = 1
				If $expectedExe <> '' And StringInStr(StringLower($exeFound), $expectedExe) > 0 Then
					$score = 10
				EndIf
				If $score > $bestScore Then
					$bestScore = $score
					$bestDir = $fullPath
				EndIf
			EndIf
		EndIf
	WEnd
	FileClose($hFind)

	Return $bestDir
EndFunc

; Find the main executable in a directory. Returns the full path, or ''.
; Skips uninstallers and helper exes.
Func FindMainExe($dir, $expectedExe)
	Local $hFind = FileFindFirstFile($dir & '\*.exe')
	Local $name = ''
	Local $fullPath = ''
	Local $best = ''
	Local $bestSize = 0

	If $hFind = -1 Then Return ''

	While True
		$name = FileFindNextFile($hFind)
		If @error Then ExitLoop
		$fullPath = $dir & '\' & $name

		; Skip uninstallers
		If StringInStr(StringLower($name), 'uninstall') > 0 Then ContinueLoop
		If StringInStr(StringLower($name), 'unins') > 0 Then ContinueLoop

		; Prefer the expected exe name
		If $expectedExe <> '' And StringLower($name) = $expectedExe Then
			FileClose($hFind)
			Return $fullPath
		EndIf

		; Otherwise prefer the largest exe (usually the main app)
		Local $size = FileGetSize($fullPath)
		If $size > $bestSize Then
			$bestSize = $size
			$best = $fullPath
		EndIf
	WEnd
	FileClose($hFind)

	Return $best
EndFunc

; Remove NSIS/Inno shell files from the temp directory after exe extraction.
; These are installer scaffolding ($R0 uninstaller, $PLUGINSDIR plugins,
; icons, etc.) that must not end up in the install directory.
Func CleanExeShellFiles($tmpDir)
	Local $shellDirs = StringSplit('$R0|$PLUGINSDIR', '|', 2)
	Local $shellFiles = StringSplit('uninstall.exe|unins000.exe|unins000.dat|unins000.exe.mui', '|', 2)
	Local $hFind = FileFindFirstFile($tmpDir & '\*')
	Local $name = ''
	Local $fullPath = ''
	Local $isDir = 0
	Local $i = 0
	If $hFind = -1 Then Return
	While True
		$name = FileFindNextFile($hFind)
		If @error Then ExitLoop
		$fullPath = $tmpDir & '\' & $name
		$isDir = @extended
		If $isDir Then
			For $i = 0 To UBound($shellDirs) - 1
				If $name = $shellDirs[$i] Then
					DirRemove($fullPath, 1)
					LogW('Removed shell directory: ' & $name)
					ExitLoop
				EndIf
			Next
		Else
			For $i = 0 To UBound($shellFiles) - 1
				If StringLower($name) = $shellFiles[$i] Then
					FileDelete($fullPath)
					LogW('Removed shell file: ' & $name)
					ExitLoop
				EndIf
			Next
			; Also remove unins* files (Inno Setup uninstaller remnants)
			If StringRegExp($name, '(?i)^unins') Then
				FileDelete($fullPath)
				LogW('Removed shell file: ' & $name)
			EndIf
			; Remove icon files that are installer remnants
			If StringRegExp($name, '(?i)\.ico$') Then
				FileDelete($fullPath)
				LogW('Removed shell file: ' & $name)
			EndIf
		EndIf
	WEnd
	FileClose($hFind)
EndFunc

