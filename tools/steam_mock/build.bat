@echo off
rem Builds steam_mock.dll (x64) next to this file. Needs Visual Studio 2022 with the C++ workload.
setlocal
call "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
cd /d "%~dp0"
cl /nologo /O2 /W3 /LD /Fe:steam_mock.dll steam_mock.c /link ws2_32.lib kernel32.lib || exit /b 1
del /q steam_mock.obj steam_mock.exp steam_mock.lib 2>nul
