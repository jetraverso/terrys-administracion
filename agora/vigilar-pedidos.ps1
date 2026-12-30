# Terry's - VIGILANTE de enviar-pedidos.ps1 (corre cada 2 minutos, sin ventana, como SYSTEM).
# Lo instala "Instalar vigilancia.cmd", que lo copia a C:\Program Files\TerrysPedidos.
#   - si enviar-pedidos.ps1 no esta corriendo, arranca su tarea enseguida;
#   - si esta corriendo pero hace mas de 5 minutos que no da senales (latido.txt), lo cierra y lo arranca.
# Lo que hace queda en C:\ProgramData\TerrysPedidos\vigilante.log y, cuando enviar-pedidos
# arranca, tambien en enviar-pedidos.log (lineas VIGILANTE).

$ErrorActionPreference = 'Continue'
$tarea   = 'Terrys pedidos web a Agora'
$dir     = Join-Path $env:ProgramData 'TerrysPedidos'
$latido  = Join-Path $dir 'latido.txt'
$caido   = Join-Path $dir 'caido.txt'          # existe mientras dura una caida: se anota una sola vez
$log     = Join-Path $dir 'vigilante.log'
$notas   = Join-Path $dir 'vigilante-notas.txt'
$minutos = 5
New-Item -ItemType Directory -Force -Path $dir | Out-Null

function Anotar($t) {
  $l = '{0}  VIGILANTE: {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $t
  try {
    if ((Test-Path $log) -and (Get-Item $log).Length -gt 500KB) { Move-Item $log ($log + '.anterior') -Force }
    Add-Content -Path $log -Value $l -Encoding UTF8
    Add-Content -Path $notas -Value $l -Encoding UTF8
  } catch {}
}

try {
  $procs = @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction Stop |
             Where-Object { $_.CommandLine -like '*enviar-pedidos.ps1*' })
} catch { Anotar "no se pudieron ver los programas abiertos: $($_.Exception.Message)"; exit 1 }

$motivo = $null
if (-not $procs.Count) {
  $motivo = 'no estaba corriendo'
} else {
  # senal = la ultima vuelta, o el arranque si todavia no dio ninguna
  $senal = ($procs | Sort-Object CreationDate -Descending | Select-Object -First 1).CreationDate
  if ((Test-Path $latido) -and (Get-Item $latido).LastWriteTime -gt $senal) { $senal = (Get-Item $latido).LastWriteTime }
  if (((Get-Date) - $senal).TotalMinutes -ge $minutos) { $motivo = 'estaba colgado desde las ' + $senal.ToString('dd/MM HH:mm') }
}
if (-not $motivo) { if (Test-Path $caido) { Remove-Item $caido -Force -ErrorAction SilentlyContinue }; exit 0 }

if ($procs.Count) {
  foreach ($p in $procs) { try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch {} }
  Start-Sleep -Seconds 3
}
& schtasks.exe /End /TN $tarea 2>&1 | Out-Null
$sal = (& schtasks.exe /Run /TN $tarea 2>&1 | Out-String).Trim() -replace '\s+', ' '
$bien = ($LASTEXITCODE -eq 0)

if (-not (Test-Path $caido)) {
  Set-Content -Path $caido -Value (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -Encoding ASCII
  $sesion = (Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue).UserName
  if (-not $bien) { Anotar "enviar-pedidos $motivo y NO se pudo arrancar la tarea: $sal" }
  elseif (-not $sesion) { Anotar "enviar-pedidos $motivo y no hay nadie con la sesion iniciada en Windows: arranca al iniciarla." }
  else { Anotar "enviar-pedidos $motivo; se volvio a arrancar." }
}
