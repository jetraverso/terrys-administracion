# Ventas de Ágora → Terry's Administración

`subir-ventas.ps1` corre en la computadora del TPV (Windows, no hay que instalar nada) y cada noche le pide a la API de integración de Ágora las ventas del día y las sube a Supabase. La página las muestra en la solapa **Ventas**.

## Instalación (una sola vez, en la computadora del TPV)

1. Creá una carpeta, por ejemplo `C:\TerrysAdmin`, y copiá adentro `subir-ventas.ps1` y `config.ejemplo.json`.
2. Renombrá `config.ejemplo.json` a `config.json` y completalo:
   - `agoraExport`: la URL de la API de Ágora con `{dia}` donde va la fecha. Si la muestra la sacaste con otra URL (otro puerto u otro parámetro), poné esa.
   - `agoraToken`: el token de la API de Ágora (Administración → Servicios de integración).
   - `integracionToken`: el token que diste de alta en Supabase (ver abajo).
3. En Supabase → SQL Editor, dá de alta el token (elegí uno largo y al azar; el mismo va en `config.json`):
   ```sql
   insert into public.integraciones (nombre, token_hash)
   values ('agora', encode(extensions.digest('EL-TOKEN', 'sha256'), 'hex'))
   on conflict (nombre) do update set token_hash = excluded.token_hash;
   ```
4. Probalo a mano. En PowerShell, dentro de la carpeta:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\subir-ventas.ps1 -Dias 3
   ```
   Tiene que decir `OK 2026-09-21: 26 tickets`. Si dice ERROR, el mensaje explica qué falló (token, URL de Ágora, internet).
5. Carga inicial de lo que ya tenés en Ágora (por ejemplo desde julio):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\subir-ventas.ps1 -Desde 2026-07-01
   ```
6. Programalo para que corra solo todas las noches (4:00). En PowerShell **como administrador**:
   ```powershell
   schtasks /Create /TN "Terrys ventas a Supabase" /SC DAILY /ST 04:00 /RL HIGHEST /F /TR "powershell -ExecutionPolicy Bypass -WindowStyle Hidden -File C:\TerrysAdmin\subir-ventas.ps1"
   ```
   Si la computadora suele estar apagada a esa hora, abrí el Programador de tareas, buscá la tarea y en **Configuración** tildá "Ejecutar la tarea lo antes posible si se omite un inicio programado". Como cada corrida sube los últimos 3 días, si un día falla se rellena solo al día siguiente.

Cada corrida deja una línea en `subir-ventas.log`, en la misma carpeta.

## Qué se guarda

Cada día queda en la tabla `ventas_dias` tal cual lo devuelve Ágora (tickets, líneas, pagos, centro de venta, hora, quién cobró, precio de costo). La página arma un resumen compacto por día la primera vez que lo necesita, y con eso hace los reportes de la solapa Ventas.

Si un día se vuelve a subir (por ejemplo después de corregir algo en Ágora), reemplaza al anterior.

# Pedidos de la web → Ágora (`enviar-pedidos.ps1`)

Los pedidos take away de terrysburgers.com/pedido/ entran solos en Ágora (solapa de pedidos **Delivery**, serie **WEB**, número = 100 + nº del pedido web). Sin pago entran **Pendientes**: tocar **Preparar** en el TPV para que se imprima y salga en cocina. Los pagados online (parte 28) van **a la primera mesa libre del centro TAKE AWAY** (Take away, Take away 2, …; `takeAwayMesaLibre: true`). Con `takeAwayMesaLibre: false` irían a una «mesa» con nombre propio («PAGADO RETIRA 13:15 - Nombre #id»): sale bien en la pantalla de cocina, pero esa ubicación no existe en Ágora y el ticket no aparece en ninguna mesa del TPV (probado 2026-11-19). La «identificación» del ticket (Ticket.FriendlyName, la que pone «Identificar ticket» y sale tras la barra en cocina) no se puede mandar por la importación apenas se pagan (o X minutos antes de la hora de retiro con `takeAwayMinutosAntes` en `pedidos-agora.json`; 0 = enseguida), a nombre de «RETIRA HH:MM - Nombre - PAGADO WEB» y sin el pago: se imprime la comanda al entrar y se cobra en la mesa como tarjeta. Si con `takeAwayMesaLibre` están todas ocupadas, entran a Delivery con el pago adjunto (Ágora los pasa solo a En Preparación). Con `takeAwayPagadoAMesa: false` vuelven a ir siempre a Delivery. Los de **terraza** pagados online van a su mesa de TERRAZA igual que siempre, pero sin el pago (cliente «Mesa n - Nombre - PAGADO WEB 12.50 EUR»; `terrazaPagadoSinPago: false` vuelve a mandarlos con el pago adjunto) y con comprobante: se cobra ese importe en la mesa como tarjeta. Al entrar a la mesa se imprime además un **comprobante** (PAGADO ONLINE, RETIRA hora, cliente, productos, total) en la impresora de Windows `impresoraComprobante` (por defecto «Impresora Barra»; vacío = no imprime). La identificación del ticket («Identificar ticket») no se puede poner por la importación: Ágora ignora ese campo.

- `enviar-pedidos.ps1` corre en el TPV y cada 5 s en horario del local (12–16 y 19–23:30; 60 s fuera de horario, configurable en `pedidos-agora.json`) le pide a Supabase los pedidos nuevos (`agora_pendientes`, token `agora`, el mismo de las ventas), los arma con los datos de Ágora (productos, IVA, familias, preparación) y los manda a `/api/import/`. Después marca cada pedido en Supabase (`agora_marcar`): el admin muestra «En Ágora · WEB-n» o el error (con botón Reintentar).
- `pedidos-agora.json`: serie, cliente WEB (`clienteId`), TPV, local, usuario, centro de venta TAKE AWAY y tarifa. Sin secretos.
- Qué producto de Ágora es cada producto de la web: en el admin, solapa Pedidos → Productos → Editar (código Ágora, código doble y salsas `Barbacoa=2167, …`).
- Aviso al celular de cada pedido nuevo: lo manda este mismo programa a ntfy desde la conexión del local (parte 16 del schema: `tpv_avisos_pendientes` / `tpv_aviso_marcar`), porque ntfy.sh gratis limita por IP y la de Supabase es compartida. Solo con el TPV prendido; pedidos de las últimas 6 horas.
- Catálogo para la web (parte 18): al cargar los datos de Ágora (al arrancar y cada hora) sube a Supabase los productos con precio en la tarifa del centro TAKE AWAY y sus grupos de opciones (`agora_subir_catalogo`). La página de pedidos toma de ahí precios, extras, quitar, salsas y menús; cada opción elegida viaja a Ágora como `Addin` del producto.
- Registro: `enviar-pedidos.log` al lado del script.

Puesta en marcha (una vez):
1. Supabase → SQL Editor: correr la parte 14 de `schema.sql`.
2. En Ágora crear el cliente «WEB» y poner su número en `clienteId` de `pedidos-agora.json`.
3. Probar sin mandar nada: `powershell -ExecutionPolicy Bypass -File .\enviar-pedidos.ps1 -Simular` (deja `exploracion\simulado-pedido-N.json`).
4. Probar una vuelta de verdad: `... -File .\enviar-pedidos.ps1 -UnaVez`.
5. Que quede siempre corriendo: en el TPV, doble clic en `Instalar vigilancia.cmd` (carpeta del Drive) y aceptar el permiso. Hace dos tareas:
   - «Terrys pedidos web a Agora»: arranca al iniciar sesión, a las 11:45 y a las 18:45, **sin límite de tiempo** (creada con `schtasks` queda con el límite de 3 días de Windows, que la cortaba cada 72 h).
   - «Terrys vigilar pedidos»: cada 2 minutos `vigilar-pedidos.ps1` (copiado a `C:\Program Files\TerrysPedidos`, corre como SYSTEM y sin ventana) la vuelve a arrancar si se cortó, o si lleva 5 minutos sin dar señales. Registro en `C:\ProgramData\TerrysPedidos\vigilante.log` y líneas `VIGILANTE` en `enviar-pedidos.log`.

   Para frenar los pedidos hay que deshabilitar primero «Terrys vigilar pedidos». Si cambia `vigilar-pedidos.ps1`, volver a correr el instalador. Además Supabase avisa por ntfy si el TPV pasa 4 minutos sin consultar (parte 47).

Scripts de exploración que se usaron para armar esto (solo para diagnóstico): `explorar-api.ps1`, `buscar-pedidos.ps1`, `probar-import.ps1`, `estados-pedido.ps1`, `probar-pedido.ps1`.

## Página de camareros (parte 24, `admin.terrysburgers.com/pos/`)

- Cada camarero entra con su PIN (se cargan en el admin: Pedidos → Camareros), elige LOCAL, TERRAZA o TAKE AWAY (`posCentros` en `pedidos-agora.json`), ve las mesas y carga productos.
- `enviar-pedidos.ps1` lee la **base de Ágora** del TPV (`localhost\AGORA`, base `igtpos`, usuario de Windows, solo `SELECT`) porque la API no da las mesas abiertas:
  - carta de cada centro como en el iPad (`SaleCenter`, `SaleLocation`, `CategorySaleCenters`, `Category` con `ShowInPos`, `ProductCategory`) → `tpv_subir_carta`, al arrancar y cada hora;
  - mesas abiertas (`Ticket` con `FrozenDate` vacío, sus `TicketLine` no anuladas y `TicketLineAddin`) → `tpv_subir_mesas`, cuando cambian y cada 30 s.
- Los pedidos de la página se cargan con `Type = Table` en el centro y la mesa elegidos: si la mesa ya está abierta, Ágora los suma a esa cuenta (probado el 2026-11-15). Necesita la jornada abierta.
- Diagnóstico: `ver-mesas.ps1` lista las mesas abiertas (con `-Probar "MESA 1"` manda una Coca-Cola de prueba; ojo: `probar-mesa.ps1` primero manda un pedido anulado y con la mesa abierta también se suma), `explorar-mesas.ps1` y `explorar-carta.ps1` (cómo se encontraron las tablas).
