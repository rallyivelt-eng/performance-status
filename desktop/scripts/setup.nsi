Unicode True
RequestExecutionLevel user
Name "Performance Status"
OutFile "..\dist\PerformanceStatus-0.1.0-Windows-x64-Setup.exe"
InstallDir "$LOCALAPPDATA\Programs\PerformanceStatus"
SetCompressor /SOLID lzma
Icon "..\apps\windows\assets\app.ico"
UninstallIcon "..\apps\windows\assets\app.ico"
!include "MUI2.nsh"
!include "x64.nsh"
!define REGKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\PerformanceStatus"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\PerformanceStatus.exe"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_OK "Windows x64 required."
    Abort
  ${EndIf}
  FindWindow $0 "PerformanceStatus.Win32.Shell.1"
  StrCmp $0 0 ready
    MessageBox MB_OK "请先右击托盘图标并选择完全退出。"
    Abort
  ready:
FunctionEnd
Section
  SetShellVarContext current
  SetOutPath "$INSTDIR"
  File "..\dist\PerformanceStatus\PerformanceStatus.exe"
  File "..\dist\PerformanceStatus\THIRD-PARTY.txt"
  File "..\dist\PerformanceStatus\README.txt"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$SMPROGRAMS\Performance Status.lnk" "$INSTDIR\PerformanceStatus.exe"
  WriteRegStr HKCU "${REGKEY}" "DisplayName" "Performance Status"
  WriteRegStr HKCU "${REGKEY}" "DisplayVersion" "0.1.0"
  WriteRegStr HKCU "${REGKEY}" "DisplayIcon" "$INSTDIR\PerformanceStatus.exe"
  WriteRegStr HKCU "${REGKEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
SectionEnd

Section "Uninstall"
  SetShellVarContext current
  FindWindow $0 "PerformanceStatus.Win32.Shell.1"
  StrCmp $0 0 ready
    MessageBox MB_OK "请先右击托盘图标并选择完全退出。"
    Abort
  ready:
  Delete "$SMPROGRAMS\Performance Status.lnk"
  Delete "$INSTDIR\PerformanceStatus.exe"
  Delete "$INSTDIR\THIRD-PARTY.txt"
  Delete "$INSTDIR\README.txt"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  DeleteRegKey HKCU "${REGKEY}"
SectionEnd
