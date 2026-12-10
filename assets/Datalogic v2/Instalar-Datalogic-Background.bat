@echo off
setlocal
title Instalar Datalogic Matrix 120 en segundo plano
cd /d "%~dp0"

echo Instalando el puente Datalogic para COM3...
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-Datalogic-Background.ps1" -PortName COM3
if errorlevel 1 (
    echo.
    echo ERROR: No se pudo instalar o iniciar la tarea. Revise el mensaje anterior.
    pause
    exit /b 1
)

echo.
echo Instalacion solicitada. Revise el estado indicado arriba y siga las instrucciones de prueba del README.txt.
pause
exit /b 0
