@echo off
title Blackout - The Underground Table
cd /d "%~dp0"

set PY=
where py >nul 2>nul && set PY=py -3
if "%PY%"=="" (
  where python >nul 2>nul && set PY=python
)
if "%PY%"=="" (
  echo.
  echo Python was not found on this computer.
  echo Please install Python from https://www.python.org/downloads/
  echo and tick the box "Add python.exe to PATH" during installation.
  echo.
  pause
  exit /b 1
)

%PY% -c "import pygame" >nul 2>nul
if errorlevel 1 (
  echo First launch: installing the game's graphics library. This happens only once...
  %PY% -m pip install -r requirements.txt
)

%PY% main.py
if errorlevel 1 (
  echo.
  echo Something went wrong. Please copy the text above and send it to me.
  pause
)
