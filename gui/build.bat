@echo off
rem Builds dist\RV32 Console.exe (single file, no console window) with the
rem cv1 conda environment (PySide6, numpy, Pillow, pyinstaller installed).
rem Override the environment:  set CONDA_ENV=C:\path\to\env  before running.
setlocal
cd /d "%~dp0"

if not defined CONDA_ENV set "CONDA_ENV=%USERPROFILE%\miniconda3\envs\cv1"
set "PY=%CONDA_ENV%\python.exe"
if not exist "%PY%" (
    echo Python not found at %PY%
    exit /b 1
)
rem What "conda activate" would do: lets PyInstaller find ffi-8.dll, liblzma.dll, ...
set "PATH=%CONDA_ENV%;%CONDA_ENV%\Library\bin;%CONDA_ENV%\Scripts;%PATH%"

"%PY%" -m PyInstaller --noconfirm --clean rv32_console.spec || goto :error

echo.
echo Built: %~dp0dist\RV32 Console.exe
exit /b 0

:error
echo Build failed.
exit /b 1
