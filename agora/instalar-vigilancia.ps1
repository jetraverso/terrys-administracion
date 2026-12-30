# Terry's - deja enviar-pedidos.ps1 siempre corriendo. Se corre con "Instalar vigilancia.cmd"
# (una sola vez, y otra vez si cambia vigilar-pedidos.ps1). Necesita permisos de administrador.
#   1. Tarea "Terrys pedidos web a Agora": le saca el limite de 3 dias que Windows pone por defecto
#      (era lo que la cortaba) y la arranca al iniciar sesion y todos los dias a las 11:45 y 18:45
#      (si ya esta corriendo, Windows no abre otra).
#   2. Tarea "Terrys vigilar pedidos": cada 2 minutos mira que siga viva y si no la arranca.
param([string]$Usuario, [string]$Carpeta)
$ErrorActionPreference = 'Stop'
$tarea    = 'Terrys pedidos web a Agora'
$vigia    = 'Terrys vigilar pedidos'
$aca      = Split-Path -Parent $MyInvocation.MyCommand.Path
$destino  = Join-Path $env:ProgramFiles 'TerrysPedidos'
$dir      = Join-Path $env:ProgramData 'TerrysPedidos'
$informe  = Join-Path $dir 'instalacion.txt'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Set-Content -Path $informe -Value ("Instalacion {0}  usuario {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Usuario) -Encoding UTF8
function Decir($t) { Write-Host $t; Add-Content -Path $informe -Value $t -Encoding UTF8 }

try {
  $yo = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
  if (-not $yo.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Hace falta abrirlo como administrador.' }

  # ---- 1. la tarea de los pedidos ----
  $ajustes = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -MultipleInstances IgnoreNew -RestartCount 10 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit (New-TimeSpan -Seconds 0)
  $sesion = New-ScheduledTaskTrigger -AtLogOn -User $Usuario
  $sesion.Delay = 'PT1M'      # tiempo para que Google Drive monte la unidad G:
  $cuando = @($sesion, (New-ScheduledTaskTrigger -Daily -At '11:45'), (New-ScheduledTaskTrigger -Daily -At '18:45'))
  $vieja = Get-ScheduledTask -TaskName $tarea -ErrorAction SilentlyContinue
  if ($vieja) {
    Decir "Limite de tiempo que tenia la tarea: $($vieja.Settings.ExecutionTimeLimit)  (PT72H = 3 dias)"
    Set-ScheduledTask -TaskName $tarea -Trigger $cuando -Settings $ajustes | Out-Null
  } else {
    Decir 'La tarea de los pedidos no existia: se crea.'
    $accion = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $Carpeta 'enviar-pedidos.ps1'))
    $quien = New-ScheduledTaskPrincipal -UserId $Usuario -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $tarea -Action $accion -Trigger $cuando -Settings $ajustes -Principal $quien | Out-Null
  }
  $t = Get-ScheduledTask -TaskName $tarea
  $limite = [string]$t.Settings.ExecutionTimeLimit
  if ($limite -and $limite -ne 'PT0S') { throw "El limite de tiempo sigue en $limite." }
  Decir "OK  '$tarea': sin limite de tiempo; arranca al iniciar sesion, 11:45 y 18:45."

  # ---- 2. el vigilante (copia local: anda aunque Google Drive no este abierto) ----
  New-Item -ItemType Directory -Force -Path $destino | Out-Null
  Copy-Item (Join-Path $aca 'vigilar-pedidos.ps1') (Join-Path $destino 'vigilar-pedidos.ps1') -Force
  $accionV = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $destino 'vigilar-pedidos.ps1'))
  $quienV = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
  $ajustesV = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
  $cada2 = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes 2) -RepetitionDuration (New-TimeSpan -Days 3650)
  Register-ScheduledTask -TaskName $vigia -Action $accionV -Trigger $cada2 -Settings $ajustesV -Principal $quienV -Force | Out-Null
  Decir "OK  '$vigia': cada 2 minutos."

  # ---- 3. reiniciar los pedidos con los ajustes nuevos ----
  Remove-Item (Join-Path $dir 'latido.txt') -Force -ErrorAction SilentlyContinue
  Stop-ScheduledTask -TaskName $tarea -ErrorAction SilentlyContinue
  Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*enviar-pedidos.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 3
  Start-ScheduledTask -TaskName $tarea
  Decir 'Arrancando los pedidos, puede tardar un minuto...'
  $anda = $false
  for ($i = 0; $i -lt 45 -and -not $anda; $i++) { Start-Sleep -Seconds 2; $anda = Test-Path (Join-Path $dir 'latido.txt') }
  if (-not $anda) { throw 'La tarea se arranco pero enviar-pedidos todavia no dio senales. Mirar enviar-pedidos.log.' }
  Start-ScheduledTask -TaskName $vigia
  Start-Sleep -Seconds 8
  $rv = (Get-ScheduledTaskInfo -TaskName $vigia).LastTaskResult
  Decir "Resultado del vigilante: $rv  (0 = bien)"
  if ($rv -ne 0 -and $rv -ne 267009) { throw 'El vigilante dio error.' }
  Decir ''
  Decir 'TODO LISTO: los pedidos estan corriendo y vigilados.'
} catch {
  Decir ''
  Decir "ERROR: $($_.Exception.Message)"
  Decir 'Queda anotado en instalacion.txt; los pedidos siguen con la tarea de antes.'
}
