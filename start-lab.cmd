@echo off
rem ============================================================
rem  PaaS Proxmox - ouvre tout le projet
rem  Double-clic : demarre la VM Proxmox, attend le noeud,
rem  lance le portail Flask et ouvre l'interface dans le navigateur.
rem ============================================================
setlocal
title PaaS Proxmox - laboratoire
cd /d "%~dp0"

set "BASH=C:\Program Files\Git\bin\bash.exe"
if not exist "%BASH%" set "BASH=C:\Program Files\Git\usr\bin\bash.exe"
if not exist "%BASH%" set "BASH=C:\Program Files\Git\git-bash.exe"

if not exist "%BASH%" (
  echo.
  echo ERREUR : Git Bash introuvable.
  echo Installer Git for Windows : https://git-scm.com/download/win
  echo.
  pause
  exit /b 1
)

echo Lancement depuis : %CD%
echo.
"%BASH%" -c "export PATH=\"/usr/bin:/bin:$PATH\"; bash ./start-lab.sh"
set "RC=%ERRORLEVEL%"

if not "%RC%"=="0" (
  echo.
  echo Le lancement s'est termine avec le code %RC%.
  echo Journal du portail : %CD%\data\run.out
)
echo.
pause
exit /b %RC%
