; Hlas for Windows - NSIS installer
; Produces Hlas-setup.exe: a per-user install (no administrator rights) of the
; single hlas.exe, a Start menu shortcut and a normal Windows uninstaller. The
; Whisper model is downloaded by the app, so the installer stays tiny.

Unicode true
!define APPNAME "Hlas"
!define COMPANY "Gedeon Drapak"
!define DESCRIPTION "Ultra-minimal dictation"
!ifndef VERSION
  !define VERSION "0.8.0"
!endif
!ifndef BIN_DIR
  !define BIN_DIR "..\target\release"
!endif
!ifdef RUNTIME_DIR
  !define HAS_GNU_RUNTIME
!endif

Name "${APPNAME}"
OutFile "Hlas-setup.exe"
; Programs live apart from user data (%LOCALAPPDATA%\Hlas: config, history,
; model, log), so reinstalling or uninstalling never touches them by accident.
InstallDir "$LOCALAPPDATA\Programs\${APPNAME}"
RequestExecutionLevel user
SetCompressor /SOLID lzma
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "${APPNAME}"
VIAddVersionKey "FileDescription" "${APPNAME} installer"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "CompanyName" "${COMPANY}"
VIAddVersionKey "LegalCopyright" "MIT License"

!include "MUI2.nsh"
!define MUI_ICON "..\assets\hlas.ico"
!define MUI_UNICON "..\assets\hlas.ico"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\hlas.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Launch Hlas"
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "English"

!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APPNAME}"

!macro EnsureClosed
  ; A forced exit can lose a recording. The same per-session mutex guards the app.
  ; Ask a running Hlas to quit once its dictation is done: up to 2 minutes for a
  ; silent upgrade, 10 seconds before the interactive installer asks the user.
  System::Call 'user32::RegisterWindowMessageW(w "HlasForWindows.QuitWhenIdle") i .r1'
  System::Call 'user32::PostMessageW(p 0xffff, i r1, p 0, p 0)'
  StrCpy $2 20
  IfSilent 0 +2
    StrCpy $2 240
  waitQuit:
    System::Call 'kernel32::OpenMutexW(i 0x100000, i 0, w "Local\HlasForWindows.SingleInstance") p .r0'
    StrCmp $0 0 appClosed
    System::Call 'kernel32::CloseHandle(p r0)'
    IntOp $2 $2 - 1
    IntCmp $2 0 checkRunning
    Sleep 500
    Goto waitQuit
  checkRunning:
    System::Call 'kernel32::OpenMutexW(i 0x100000, i 0, w "Local\HlasForWindows.SingleInstance") p .r0'
    StrCmp $0 0 appClosed
    System::Call 'kernel32::CloseHandle(p r0)'
    MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "Finish your dictation and quit Hlas from the tray, then click Retry." /SD IDCANCEL IDRETRY checkRunning
    Abort
  appClosed:
!macroend

Section "Install"
  !insertmacro EnsureClosed

  ; 0.1.0 installed into the data folder. Remove its program files only;
  ; config, history and the model stay where they are.
  Delete "$LOCALAPPDATA\${APPNAME}\hlas.exe"
  Delete "$LOCALAPPDATA\${APPNAME}\hlas.ico"
  Delete "$LOCALAPPDATA\${APPNAME}\uninstall.exe"
  Delete "$LOCALAPPDATA\${APPNAME}\libstdc++-6.dll"
  Delete "$LOCALAPPDATA\${APPNAME}\libgcc_s_seh-1.dll"
  Delete "$LOCALAPPDATA\${APPNAME}\libwinpthread-1.dll"

  SetOutPath "$INSTDIR"
  File "${BIN_DIR}\hlas.exe"
  File "..\assets\hlas.ico"
  !ifdef HAS_GNU_RUNTIME
    ; Cross-compiled GNU builds need the complete runtime beside hlas.exe.
    File "${RUNTIME_DIR}\libstdc++-6.dll"
    File "${RUNTIME_DIR}\libgcc_s_seh-1.dll"
    File "${RUNTIME_DIR}\..\bin\libwinpthread-1.dll"
  !endif

  CreateShortCut "$SMPROGRAMS\${APPNAME}.lnk" "$INSTDIR\hlas.exe" "" "$INSTDIR\hlas.ico"

  ; Launch-at-login written by 0.1.0 points at the old location.
  ReadRegStr $0 HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "Hlas"
  StrCmp $0 "" +2
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "Hlas" '"$INSTDIR\hlas.exe"'

  WriteRegStr HKCU "Software\${APPNAME}" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayName" "${APPNAME} - ${DESCRIPTION}"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayIcon" "$INSTDIR\hlas.ico"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINST_KEY}" "Publisher" "${COMPANY}"
  WriteRegStr HKCU "${UNINST_KEY}" "URLInfoAbout" "https://github.com/GedeonDrapak/hlas"
  WriteRegStr HKCU "${UNINST_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  ; hlas://activate?key=... links from the Hlas Cloud welcome page
  WriteRegStr HKCU "Software\Classes\hlas" "" "URL:Hlas"
  WriteRegStr HKCU "Software\Classes\hlas" "URL Protocol" ""
  WriteRegStr HKCU "Software\Classes\hlas\DefaultIcon" "" "$INSTDIR\hlas.ico"
  WriteRegStr HKCU "Software\Classes\hlas\shell\open\command" "" '"$INSTDIR\hlas.exe" "%1"'
  WriteRegDWORD HKCU "${UNINST_KEY}" "EstimatedSize" 8000
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoRepair" 1

  WriteUninstaller "$INSTDIR\uninstall.exe"
SectionEnd

Section "Uninstall"
  !insertmacro EnsureClosed

  Delete "$INSTDIR\hlas.exe"
  Delete "$INSTDIR\hlas.ico"
  Delete "$INSTDIR\libstdc++-6.dll"
  Delete "$INSTDIR\libgcc_s_seh-1.dll"
  Delete "$INSTDIR\libwinpthread-1.dll"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"

  Delete "$SMPROGRAMS\${APPNAME}.lnk"
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "Hlas"
  DeleteRegKey HKCU "${UNINST_KEY}"
  DeleteRegKey HKCU "Software\${APPNAME}"
  DeleteRegKey HKCU "Software\Classes\hlas"

  MessageBox MB_YESNO|MB_ICONQUESTION "Also remove your Hlas settings, dictation history, saved API keys and downloaded models?" /SD IDNO IDNO keep_data
    RMDir /r "$LOCALAPPDATA\${APPNAME}"
    RMDir /r "$APPDATA\${APPNAME}"
    nsExec::Exec 'cmdkey /delete:groq-api-key.com.gedeon.hlas'
    nsExec::Exec 'cmdkey /delete:openai-api-key.com.gedeon.hlas'
    nsExec::Exec 'cmdkey /delete:gemini-api-key.com.gedeon.hlas'
    nsExec::Exec 'cmdkey /delete:hlascloud-license.com.gedeon.hlas'
  keep_data:
SectionEnd
