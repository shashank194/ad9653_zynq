@echo off
setlocal EnableExtensions DisableDelayedExpansion
pushd "%~dp0" || exit /b 1
rem Vivado release discovery is local to this launcher. No system settings are changed.
set "VV1="
set "VV2="
set "VV3="
set "AD9653_RELEASE="
set "AD9653_ACTION="
for %%F in (scripts\gui_launch.tcl scripts\release.tcl scripts\create_project.tcl scripts\create_zynq_bd.tcl rtl\ad9653_axis_top.v sim\tb_ad9653_axis.v constraints\ad9653.xdc constraints\zynq_system.xdc) do if not exist "%%F" goto :incomplete
if defined AD9653_VIVADO_2023_1 if exist "%AD9653_VIVADO_2023_1%\bin\vivado.bat" set "VV1=%AD9653_VIVADO_2023_1%\bin\vivado.bat"
if defined AD9653_VIVADO_2023_2 if exist "%AD9653_VIVADO_2023_2%\bin\vivado.bat" set "VV2=%AD9653_VIVADO_2023_2%\bin\vivado.bat"
if defined AD9653_VIVADO_2026_1 if exist "%AD9653_VIVADO_2026_1%\bin\vivado.bat" set "VV3=%AD9653_VIVADO_2026_1%\bin\vivado.bat"
if defined XILINX_VIVADO call :candidate "%XILINX_VIVADO%\bin\vivado.bat"
for /f "delims=" %%F in ('where.exe vivado.bat 2^>nul') do call :candidate "%%F"
rem Standard AMD/Xilinx layouts and installations directly under a drive root.
for %%D in (C D E F G H I J K L M N O P Q R S T U V W X Y Z) do (
    if not defined VV3 if exist "%%D:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat" set "VV3=%%D:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat"
    for %%R in (Xilinx\Vivado AMD\Vivado Vivado) do (
        if not defined VV1 if exist "%%D:\%%R\2023.1\bin\vivado.bat" set "VV1=%%D:\%%R\2023.1\bin\vivado.bat"
        if not defined VV2 if exist "%%D:\%%R\2023.2\bin\vivado.bat" set "VV2=%%D:\%%R\2023.2\bin\vivado.bat"
    )
)
if not defined VV1 if not defined VV2 if not defined VV3 goto :missing
if defined VV1 echo Vivado 2023.1: "%VV1%"
if defined VV2 echo Vivado 2023.2: "%VV2%"
if defined VV3 echo Vivado 2026.1: "%VV3%"
if /i "%~1"=="check" goto :check
if not "%~3"=="" goto :usage
if "%~2"=="2023.1" goto :one
if "%~2"=="2023.2" goto :two
if "%~2"=="2026.1" goto :three
if not "%~2"=="" goto :usage
set "RELEASES=Q"
set "NOTE="
if defined VV1 set "RELEASES=%RELEASES%1"
if defined VV1 set "NOTE=%NOTE% 1 = 2023.1,"
if defined VV2 set "RELEASES=%RELEASES%2"
if defined VV2 set "NOTE=%NOTE% 2 = 2023.2,"
if defined VV3 set "RELEASES=%RELEASES%3"
if defined VV3 set "NOTE=%NOTE% 3 = 2026.1,"
if "%RELEASES%"=="Q1" goto :one
if "%RELEASES%"=="Q2" goto :two
if "%RELEASES%"=="Q3" goto :three
echo.
choice /c %RELEASES% /n /m "Select Vivado:%NOTE% Q = quit: "
if errorlevel 5 goto :quit
if errorlevel 4 goto :three
if errorlevel 3 (
    if defined VV3 goto :three
    goto :two
)
if not errorlevel 2 goto :quit
if defined VV1 goto :one
if defined VV2 goto :two
goto :three
:one
if not defined VV1 goto :missing
set "VV=%VV1%"
set "AD9653_RELEASE=2023.1"
goto :action
:two
if not defined VV2 goto :missing
set "VV=%VV2%"
set "AD9653_RELEASE=2023.2"
goto :action
:three
if not defined VV3 goto :missing
set "VV=%VV3%"
set "AD9653_RELEASE=2026.1"
:action
if "%~1"=="" goto :menu
for %%M in (sim design full inspect) do if /i "%~1"=="%%M" (
    set "AD9653_ACTION=%%M"
    goto :start
)
goto :usage
:menu
echo.
echo   AD9653   /   Zynq-7000   /   Vivado %AD9653_RELEASE%
echo   Close other copies of these projects first.
echo.
echo   1   Run ADC to FIFO simulation and keep waves open  [default after 8 seconds]
echo   2   Inspect the Zynq block design
echo   3   Full run: simulation, then update synthesis and implementation
echo   4   Manual mode: inspect RTL, testbenches and FIFO IP - no run
echo   Q   Quit
echo.
choice /c 1234Q /n /t 8 /d 1 /m "Choose 1, 2, 3, 4 or Q: "
if errorlevel 5 goto :quit
if errorlevel 4 goto :inspect
if errorlevel 3 goto :full
if errorlevel 2 goto :design
if not errorlevel 1 goto :quit
set "AD9653_ACTION=sim"
goto :start
:design
set "AD9653_ACTION=design"
goto :start
:full
set "AD9653_ACTION=full"
goto :start
:inspect
set "AD9653_ACTION=inspect"
:start
if not exist "build\gui" mkdir "build\gui"
if not exist "build\gui" goto :incomplete
if "%AD9653_ACTION%"=="inspect" echo Opening sources only. Start any runs manually in Vivado.
set "AD9653_ROOT=%CD%"
set "JOB=gui_%AD9653_RELEASE%_%AD9653_ACTION%_%RANDOM%_%RANDOM%"
cd /d "%AD9653_ROOT%\build\gui" || goto :incomplete
for %%B in ("%VV%") do set "VV_BIN=%%~dpB"
for %%D in ("%VV_BIN%..") do set "XILINX_VIVADO=%%~fD"
set "PATH=%VV_BIN%;%PATH%"
echo See the Vivado Tcl Console for AD9653 status. No bitstream will be written.
call "%VV%" -mode gui -log "%JOB%.log" -journal "%JOB%.jou" -source "%AD9653_ROOT%\scripts\gui_launch.tcl"
if errorlevel 1 goto :failed
goto :quit
:candidate
if not exist "%~1" exit /b 0
for %%V in ("%~dp1..") do (
    if /i "%%~nxV"=="Vivado" for %%R in ("%%~fV\..") do if /i "%%~nxR"=="2026.1" if not defined VV3 set "VV3=%~f1"
    if /i "%%~nxV"=="2026.1" if not defined VV3 set "VV3=%~f1"
    if /i "%%~nxV"=="2023.1" if not defined VV1 set "VV1=%~f1"
    if /i "%%~nxV"=="2023.2" if not defined VV2 set "VV2=%~f1"
)
exit /b 0
:check
echo Required launcher files and at least one candidate present. No Vivado or IP check run.
goto :quit
:missing
echo Requested Vivado release not found. Set AD9653_VIVADO_2023_1, AD9653_VIVADO_2023_2 or AD9653_VIVADO_2026_1 to its installation folder above bin.
goto :failed
:incomplete
echo Project files or write permissions missing. Extract the complete project first.
goto :failed
:usage
echo Usage: %~nx0 [inspect ^| design ^| sim ^| full ^| check] [2023.1 ^| 2023.2 ^| 2026.1]
:failed
if "%~1"=="" pause
popd
exit /b 1
:quit
popd
exit /b 0
