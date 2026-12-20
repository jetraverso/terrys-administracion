# Terry's - VIGILANTE de enviar-pedidos.ps1 (corre cada 5 minutos con una tarea programada).
# enviar-pedidos.ps1 actualiza un "latido" (C:\ProgramData\TerrysPedidos\latido.txt) en cada vuelta.
# Si el latido tiene mas de 10 minutos (o no existe), el script esta cortado o colgado:
# lo cierra (si quedo colgado) y lo vuelve a arrancar. Deja una linea en enviar-pedidos.log.
#
#   Tarea (una sola vez, en Simbolo del sistema como administrador):
#   schtasks /Create /TN "Terrys vigilar pedidos" /SC MINUTE /MO 5 /RL HIGHEST /F /TR "powershell -ExecutionPolicy Bypass -WindowStyle Hidden -File \"G:\Mi unidad\Terry Admin AI\Sistema Pedidos\vigilar-pedidos.ps1\""

$ErrorActionPreference = 'Continue'
$carpeta = Split-Path -Parent $MyInvocation.MyCommand.Path
$script  = Join-Path $carpeta 'enviar-pedidos.ps1'
$log     = Join-Path $carpeta 'enviar-pedidos.log'
$dir     = Join-Path $env:ProgramData 'TerrysPedidos'
$latido  = Join-Path $dir 'latido.txt'
$ultimo  = Join-Path $dir 'ultimo-reinicio.txt'
$tarea   = 'Terrys pedidos web a Agora'
$minutos = 10
New-Item -ItemType Directory -Force -Path $dir | Out-Null
function Anotar($t) { try { Add-Content -Path $log -Value ('{0}  VIGILANTE: {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $t) -Encoding UTF8 } catch {} }

# latido reciente = anda bien
if ((Test-Path $latido) -and ((Get-Date) - (Get-Item $latido).LastWriteTime).TotalMinutes -lt $minutos) { exit 0 }
# recien reiniciado: darle tiempo a arrancar (y no reiniciarlo en bucle)
if ((Test-Path $ultimo) -and ((Get-Date) - (Get-Item $ultimo).LastWriteTime).TotalMinutes -lt $minutos) { exit 0 }

$desde = if (Test-Path $latido) { 'sin responder desde las ' + (Get-Item $latido).LastWriteTime.ToString('dd/MM HH:mm') } else { 'no estaba corriendo' }
$procs = @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
           Where-Object { $_.CommandLine -like '*enviar-pedidos.ps1*' })
foreach ($p in $procs) { try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch {} }
if ($procs.Count) { Start-Sleep -Seconds 3 }

Set-Content -Path $ultimo -Value (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -Encoding ASCII
& schtasks.exe /Run /TN $tarea 2>&1 | Out-Null
if ($LASTEXITCODE -eq 0) {
  Anotar "enviar-pedidos $desde$(if ($procs.Count) { ' (estaba colgado, se cerro)' }); se reinicio con la tarea."
} else {
  Start-Process powershell.exe -WindowStyle Hidden -ArgumentList @('-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$script`"")
  Anotar "enviar-pedidos $desde; no se encontro la tarea '$tarea', se arranco directo."
}
