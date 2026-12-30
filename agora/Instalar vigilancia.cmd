@echo off
rem Terry's - deja los pedidos de la web siempre corriendo en el TPV. Doble clic y aceptar el permiso.
title Terry's - vigilancia de los pedidos
set "TRAB=%ProgramData%\TerrysPedidos\instalar"
if not exist "%TRAB%" mkdir "%TRAB%"
copy /y "%~dp0instalar-vigilancia.ps1" "%TRAB%\" >nul || goto falla
copy /y "%~dp0vigilar-pedidos.ps1" "%TRAB%\" >nul || goto falla
del "%ProgramData%\TerrysPedidos\instalacion.txt" 2>nul
set "TERRYS_CARPETA=%~dp0."
echo Windows va a pedir permiso: tocar SI.
powershell -NoProfile -ExecutionPolicy Bypass -Command "$q=[char]34; $a='-NoProfile -ExecutionPolicy Bypass -File '+$q+$env:TRAB+'\instalar-vigilancia.ps1'+$q+' -Usuario '+$q+$env:USERDOMAIN+'\'+$env:USERNAME+$q+' -Carpeta '+$q+$env:TERRYS_CARPETA+$q; Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList $a"
echo.
if not exist "%ProgramData%\TerrysPedidos\instalacion.txt" goto falla
type "%ProgramData%\TerrysPedidos\instalacion.txt"
copy /y "%ProgramData%\TerrysPedidos\instalacion.txt" "%~dp0instalacion.txt" >nul
echo.
pause
exit /b 0
:falla
echo No se pudo instalar (no se acepto el permiso o faltan archivos en la carpeta).
pause
exit /b 1
