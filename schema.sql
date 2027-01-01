-- Terry's Administración — tablas y seguridad para Supabase
-- Pegá TODO este archivo en Supabase → SQL Editor → Run.
-- Se puede correr las veces que haga falta: no borra datos.

-- ---------------------------------------------------------------
-- 1. Quién puede entrar
-- ---------------------------------------------------------------
-- Además de tener usuario y contraseña (Supabase → Authentication),
-- el email tiene que estar en esta lista. Si no está, no ve ni toca nada.
create table if not exists public.admin_usuarios (
  email  text primary key,
  nombre text not null default '',
  creado timestamptz not null default now()
);

-- La lista no se carga desde este archivo (el repositorio es público):
-- después de correrlo, agregá tu email a mano en el SQL Editor:
--   insert into public.admin_usuarios (email, nombre) values ('tu@mail.com', 'Tu nombre');
--
-- Para darle acceso a otra persona más adelante:
--   1) Authentication → Users → Add user (email + contraseña)
--   2) insert into public.admin_usuarios (email, nombre) values ('persona@mail.com', 'Nombre');
-- Para quitárselo:
--   delete from public.admin_usuarios where email = 'persona@mail.com';

-- en_lista(): el email de la sesión está en admin_usuarios. La página lo usa
-- apenas se pone la contraseña, para rechazar a quien no está en la lista.
create or replace function public.en_lista()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.admin_usuarios u
    where lower(u.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;

-- es_admin(): está en la lista Y pasó la verificación en dos pasos (sesión aal2).
-- Es la que usan todas las políticas: con la contraseña sola, sin el código
-- del celular, no se lee ni se escribe nada.
create or replace function public.es_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select public.en_lista() and coalesce(auth.jwt() ->> 'aal', '') = 'aal2';
$$;

revoke all on function public.en_lista() from public, anon;
grant execute on function public.en_lista() to authenticated;
revoke all on function public.es_admin() from public, anon;
grant execute on function public.es_admin() to authenticated;

alter table public.admin_usuarios enable row level security;
revoke all on public.admin_usuarios from anon, authenticated;
grant select on public.admin_usuarios to authenticated;

drop policy if exists admin_usuarios_ver on public.admin_usuarios;
create policy admin_usuarios_ver on public.admin_usuarios
  for select to authenticated
  using (public.es_admin());

-- ---------------------------------------------------------------
-- 2. Movimientos (ingresos, egresos, facturas a proveedores)
-- ---------------------------------------------------------------
-- "empresa" identifica la solapa. Hoy hay una sola: terrys-burgers-sl.
create table if not exists public.movimientos (
  id              bigint generated always as identity primary key,
  empresa         text not null default 'terrys-burgers-sl',
  fecha           date not null,
  ingreso         numeric(12,2),
  egreso          numeric(12,2),
  detalle         text not null default '',
  tipo            text not null default '',
  desde           text not null default '',
  hacia           text not null default '',
  estado          text not null default '',
  informacion     text not null default '',
  factura         text not null default '',
  pagado          boolean not null default false,
  clara           boolean not null default false,
  comentarios     text not null default '',
  creado          timestamptz not null default now(),
  creado_por      text default (auth.jwt() ->> 'email'),
  actualizado     timestamptz not null default now(),
  actualizado_por text
);

create index if not exists movimientos_empresa_fecha on public.movimientos (empresa, fecha, id);

alter table public.movimientos enable row level security;
revoke all on public.movimientos from anon, authenticated;
grant select, insert, update, delete on public.movimientos to authenticated;

-- (las políticas de acceso están en la sección 5)

-- ---------------------------------------------------------------
-- 3. Registro de cambios (red de seguridad)
-- ---------------------------------------------------------------
-- Cada alta, edición o borrado queda guardado con el antes y el después.
-- Si se borra algo por error se puede recuperar desde acá (Table Editor).
create table if not exists public.movimientos_log (
  id      bigint generated always as identity primary key,
  mov_id  bigint,
  accion  text not null,
  quien   text,
  cuando  timestamptz not null default now(),
  antes   jsonb,
  despues jsonb
);

alter table public.movimientos_log enable row level security;
revoke all on public.movimientos_log from anon, authenticated;
grant select on public.movimientos_log to authenticated;

drop policy if exists movimientos_log_ver on public.movimientos_log;
create policy movimientos_log_ver on public.movimientos_log
  for select to authenticated
  using (public.es_admin());

create or replace function public.movimientos_auditar()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  quien text := auth.jwt() ->> 'email';
begin
  if tg_op = 'UPDATE' then
    new.actualizado := now();
    new.actualizado_por := coalesce(quien, new.actualizado_por);
    insert into public.movimientos_log (mov_id, accion, quien, antes, despues)
    values (old.id, 'editar', new.actualizado_por, to_jsonb(old), to_jsonb(new));
    return new;
  elsif tg_op = 'DELETE' then
    insert into public.movimientos_log (mov_id, accion, quien, antes)
    values (old.id, 'borrar', quien, to_jsonb(old));
    return old;
  end if;
  return new;
end;
$$;

create or replace function public.movimientos_auditar_alta()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.movimientos_log (mov_id, accion, quien, despues)
  values (new.id, 'crear', coalesce(auth.jwt() ->> 'email', new.creado_por), to_jsonb(new));
  return new;
end;
$$;

drop trigger if exists movimientos_auditar_tg on public.movimientos;
create trigger movimientos_auditar_tg
  before update or delete on public.movimientos
  for each row execute function public.movimientos_auditar();

drop trigger if exists movimientos_auditar_alta_tg on public.movimientos;
create trigger movimientos_auditar_alta_tg
  after insert on public.movimientos
  for each row execute function public.movimientos_auditar_alta();

-- ---------------------------------------------------------------
-- 4. Ventas diarias (Ágora POS)
-- ---------------------------------------------------------------
-- Un script en la computadora del TPV (agora/subir-ventas.ps1) le pide a Ágora
-- las ventas de cada día y las manda acá con la función subir_ventas(), que se
-- autentica con un token propio (tabla integraciones), sin usuario ni 2FA.
-- Se guarda el JSON tal cual lo devuelve Ágora ("bruto"); la página arma sola
-- un resumen compacto ("resumen") la primera vez que lo necesita.
create extension if not exists pgcrypto with schema extensions;

create table if not exists public.integraciones (
  nombre      text primary key,
  token_hash  text not null,
  creado      timestamptz not null default now(),
  ultimo_uso  timestamptz
);
alter table public.integraciones enable row level security;
revoke all on public.integraciones from anon, authenticated;
-- (nadie la lee desde la página; solo la usa subir_ventas)

-- Para dar de alta el token del script (elegí uno largo y al azar; el mismo va en agora/config.json):
--   insert into public.integraciones (nombre, token_hash)
--   values ('agora', encode(extensions.digest('EL-TOKEN', 'sha256'), 'hex'))
--   on conflict (nombre) do update set token_hash = excluded.token_hash;

create table if not exists public.ventas_dias (
  id         bigint generated always as identity primary key,
  empresa    text not null default 'terrys-burgers-sl',
  dia        date not null,
  origen     text not null default 'agora',
  bruto      jsonb not null,
  resumen    jsonb,
  resumen_v  int not null default 0,
  subido     timestamptz not null default now(),
  unique (empresa, dia, origen)
);
alter table public.ventas_dias enable row level security;
revoke all on public.ventas_dias from anon, authenticated;
grant select, update on public.ventas_dias to authenticated;

drop policy if exists ventas_dias_ver on public.ventas_dias;
create policy ventas_dias_ver on public.ventas_dias
  for select to authenticated using (public.es_admin());
drop policy if exists ventas_dias_resumir on public.ventas_dias;
create policy ventas_dias_resumir on public.ventas_dias
  for update to authenticated using (public.es_admin()) with check (public.es_admin());

create or replace function public.subir_ventas(p_token text, p_dia date, p_datos jsonb, p_empresa text default 'terrys-burgers-sl', p_origen text default 'agora')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  ok boolean;
begin
  select true into ok from public.integraciones
   where nombre = p_origen and token_hash = encode(extensions.digest(coalesce(p_token,''), 'sha256'), 'hex');
  if not coalesce(ok, false) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  if p_datos is null or jsonb_typeof(p_datos) <> 'object' then
    raise exception 'datos inválidos: se esperaba el JSON de Ágora' using errcode = '22023';
  end if;
  insert into public.ventas_dias (empresa, dia, origen, bruto, resumen, resumen_v, subido)
  values (p_empresa, p_dia, p_origen, p_datos, null, 0, now())
  on conflict (empresa, dia, origen) do update
    set bruto = excluded.bruto, resumen = null, resumen_v = 0, subido = now();
  update public.integraciones set ultimo_uso = now() where nombre = p_origen;
  return jsonb_build_object('ok', true, 'dia', p_dia, 'tickets', coalesce(jsonb_array_length(p_datos -> 'Invoices'), 0));
end;
$$;
revoke all on function public.subir_ventas(text, date, jsonb, text, text) from public;
grant execute on function public.subir_ventas(text, date, jsonb, text, text) to anon, authenticated;

-- ---------------------------------------------------------------
-- 5. Ventas del día en Compras
-- ---------------------------------------------------------------
-- Cada día que sube el script de Ágora se convierte también en una fila de
-- ingresos en la planilla de Compras (una por día, total cobrado con IVA, y en
-- Detalle la cantidad de tickets y el desglose por forma de pago). Esas filas llevan origen='agora'
-- y desde la página no se editan ni se borran: se actualizan solas si el día
-- se vuelve a subir.
alter table public.movimientos add column if not exists origen text;
alter table public.movimientos add column if not exists ref text;
create unique index if not exists movimientos_origen_ref on public.movimientos (empresa, origen, ref) where origen is not null;

create or replace function public.sincronizar_venta_compra(p_empresa text, p_dia date, p_datos jsonb)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  total   numeric(12,2);
  tickets int;
  desglose text;
begin
  select coalesce(sum((i -> 'Totals' ->> 'GrossAmount')::numeric), 0),
         count(*) filter (where (i -> 'Totals' ->> 'GrossAmount')::numeric > 0)
    into total, tickets
    from jsonb_array_elements(coalesce(p_datos -> 'Invoices', '[]'::jsonb)) i;

  if total <= 0 then
    delete from public.movimientos where empresa = p_empresa and origen = 'agora' and ref = p_dia::text;
    return;
  end if;

  select string_agg(m || ' ' || replace(to_char(s, 'FM999999990.00'), '.', ','), ' · ' order by s desc)
    into desglose
    from (
      select regexp_replace(coalesce(p ->> 'MethodName', '—'), ' de (crédito|débito)$', '', 'i') m, sum((p ->> 'Amount')::numeric) s
        from jsonb_array_elements(coalesce(p_datos -> 'Invoices', '[]'::jsonb)) i,
             jsonb_array_elements(coalesce(i -> 'Payments', '[]'::jsonb)) p
       group by 1
    ) x;

  insert into public.movimientos (empresa, fecha, ingreso, egreso, detalle, tipo, desde, hacia, estado, informacion, factura, pagado, clara, comentarios, origen, ref, creado_por)
  values (p_empresa, p_dia, total, null, 'Ventas del día: ' || tickets || ' tickets · ' || coalesce(desglose, ''), 'Ventas', 'Ágora', 'Terrys', 'Terminado',
          '', '', true, false, '', 'agora', p_dia::text, 'agora')
  on conflict (empresa, origen, ref) where origen is not null do update
    set fecha = excluded.fecha, ingreso = excluded.ingreso, detalle = excluded.detalle, informacion = excluded.informacion, actualizado_por = 'agora';
end;
$$;
revoke all on function public.sincronizar_venta_compra(text, date, jsonb) from public, anon, authenticated;

-- subir_ventas() ahora también crea/actualiza la fila de Compras
create or replace function public.subir_ventas(p_token text, p_dia date, p_datos jsonb, p_empresa text default 'terrys-burgers-sl', p_origen text default 'agora')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  ok boolean;
begin
  select true into ok from public.integraciones
   where nombre = p_origen and token_hash = encode(extensions.digest(coalesce(p_token,''), 'sha256'), 'hex');
  if not coalesce(ok, false) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  if p_datos is null or jsonb_typeof(p_datos) <> 'object' then
    raise exception 'datos inválidos: se esperaba el JSON de Ágora' using errcode = '22023';
  end if;
  insert into public.ventas_dias (empresa, dia, origen, bruto, resumen, resumen_v, subido)
  values (p_empresa, p_dia, p_origen, p_datos, null, 0, now())
  on conflict (empresa, dia, origen) do update
    set bruto = excluded.bruto, resumen = null, resumen_v = 0, subido = now();
  update public.integraciones set ultimo_uso = now() where nombre = p_origen;
  if p_origen = 'agora' then perform public.sincronizar_venta_compra(p_empresa, p_dia, p_datos); end if;
  return jsonb_build_object('ok', true, 'dia', p_dia, 'tickets', coalesce(jsonb_array_length(p_datos -> 'Invoices'), 0));
end;
$$;

-- Las filas automáticas no se tocan desde la página (solo se leen).
drop policy if exists movimientos_admin on public.movimientos;
drop policy if exists movimientos_ver on public.movimientos;
drop policy if exists movimientos_crear on public.movimientos;
drop policy if exists movimientos_editar on public.movimientos;
drop policy if exists movimientos_borrar on public.movimientos;
create policy movimientos_ver on public.movimientos for select to authenticated using (public.es_admin());
create policy movimientos_crear on public.movimientos for insert to authenticated with check (public.es_admin() and origen is null);
create policy movimientos_editar on public.movimientos for update to authenticated using (public.es_admin() and origen is null) with check (public.es_admin() and origen is null);
create policy movimientos_borrar on public.movimientos for delete to authenticated using (public.es_admin() and origen is null);

-- Los días que ya estaban subidos se pasan a Compras ahora (se puede repetir sin problema).
select public.sincronizar_venta_compra(empresa, dia, bruto) from public.ventas_dias where origen = 'agora';

-- ---------------------------------------------------------------
-- 6. Facturas leídas desde Drive (bandeja "por revisar")
-- ---------------------------------------------------------------
-- Claude lee las facturas de la carpeta de Drive y las manda con subir_factura()
-- (token propio 'facturas' en integraciones). Cada archivo se identifica por su
-- id de Drive ("archivo") y entra una sola vez:
--   · si ya hay una fila cargada a mano con el mismo importe y fecha cercana,
--     se VINCULA a esa fila (se le pone el link y se tilda Facturas);
--   · si no, se crea una fila nueva marcada "revisar", editable como cualquier
--     otra, que se aprueba desde la página.
alter table public.movimientos add column if not exists archivo text;
alter table public.movimientos add column if not exists revisar boolean not null default false;
create unique index if not exists movimientos_archivo on public.movimientos (empresa, archivo) where archivo is not null;

-- Alta del token (el mismo va en facturas/config.json, que no se sube al repositorio):
--   insert into public.integraciones (nombre, token_hash)
--   values ('facturas', encode(extensions.digest('EL-TOKEN', 'sha256'), 'hex'))
--   on conflict (nombre) do update set token_hash = excluded.token_hash;

create or replace function public._token_valido(p_nombre text, p_token text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.integraciones
                  where nombre = p_nombre and token_hash = encode(extensions.digest(coalesce(p_token,''), 'sha256'), 'hex'));
$$;
revoke all on function public._token_valido(text, text) from public, anon, authenticated;

-- ¿Cuáles de estos archivos ya están cargados?  → {"idDeDrive": {id, fecha, egreso, detalle, revisar} | null, ...}
create or replace function public.facturas_estado(p_token text, p_archivos text[], p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._token_valido('facturas', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  return coalesce((
    select jsonb_object_agg(a, coalesce(
             (select jsonb_build_object('id', m.id, 'fecha', m.fecha, 'egreso', m.egreso, 'ingreso', m.ingreso, 'detalle', m.detalle, 'revisar', m.revisar)
                from public.movimientos m where m.empresa = p_empresa and m.archivo = a),
             (select jsonb_build_object('descartada', true, 'cuando', max(l.cuando))
                from public.movimientos_log l where l.accion = 'borrar' and l.antes ->> 'archivo' = a having count(*) > 0)))
      from unnest(p_archivos) a), '{}'::jsonb);
end;
$$;
revoke all on function public.facturas_estado(text, text[], text) from public;
grant execute on function public.facturas_estado(text, text[], text) to anon, authenticated;

create or replace function public._sin_acentos(t text)
returns text language sql immutable as $$
  select translate(lower(coalesce(t, '')), 'áàäâéèëêíìïîóòöôúùüûñç', 'aaaaeeeeiiiioooouuuunc');
$$;

-- p_datos: {archivo, link, fecha, total, proveedor, detalle, nota}  y opcionales:
--   ingreso: true      el documento es plata que entra (abono, liquidación): va a Ingresos
--   tipo, desde, hacia para fijarlos en vez de copiarlos de la última fila del proveedor
--   reemplazar: true   corrige una fila que subió Claude y que todavía nadie aprobó
--   forzar: true       vuelve a subir un archivo cuya fila alguien borró (si no, se respeta el borrado)
create or replace function public.subir_factura(p_token text, p_datos jsonb, p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_archivo text := nullif(btrim(p_datos ->> 'archivo'), '');
  v_link    text := nullif(btrim(p_datos ->> 'link'), '');
  v_fecha   date := (p_datos ->> 'fecha')::date;
  v_total   numeric(12,2) := (p_datos ->> 'total')::numeric;
  v_prov    text := btrim(coalesce(p_datos ->> 'proveedor', ''));
  v_det     text := btrim(coalesce(p_datos ->> 'detalle', ''));
  v_nota    text := btrim(coalesce(p_datos ->> 'nota', ''));
  v_ing     boolean := coalesce((p_datos ->> 'ingreso')::boolean, false);
  v_reemp   boolean := coalesce((p_datos ->> 'reemplazar')::boolean, false);
  v_tipo    text := nullif(btrim(p_datos ->> 'tipo'), '');
  v_desde   text := nullif(btrim(p_datos ->> 'desde'), '');
  v_hacia   text := nullif(btrim(p_datos ->> 'hacia'), '');
  v_pal     text := public._sin_acentos(split_part(v_prov, ' ', 1));
  v_id      bigint;
  v_n       int;
  r         public.movimientos%rowtype;
  ex        public.movimientos%rowtype;
begin
  if not public._token_valido('facturas', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  if v_archivo is null or v_fecha is null or v_total is null or v_total <= 0 or v_link is null or v_link !~ '^https://' then
    raise exception 'datos inválidos: hacen falta archivo, link, fecha y total' using errcode = '22023';
  end if;

  -- Tipo, Desde y Hacia: los que vengan indicados; si no, para un egreso se copian de la
  -- última fila del mismo proveedor (sin distinguir acentos), y para un ingreso van
  -- Tipo "Ingreso", Desde el proveedor y Hacia "CAIXA".
  if v_ing then
    v_tipo := coalesce(v_tipo, 'Ingreso'); v_desde := coalesce(v_desde, v_prov); v_hacia := coalesce(v_hacia, 'CAIXA');
  else
    select * into r from public.movimientos
     where empresa = p_empresa and origen is null and coalesce(egreso, 0) > 0 and v_pal <> '' and not revisar
       and (public._sin_acentos(hacia) = public._sin_acentos(v_prov) or public._sin_acentos(hacia) like v_pal || '%')
     order by (public._sin_acentos(hacia) = public._sin_acentos(v_prov)) desc, fecha desc, id desc
     limit 1;
    v_tipo := coalesce(v_tipo, r.tipo, ''); v_desde := coalesce(v_desde, r.desde, ''); v_hacia := coalesce(v_hacia, nullif(r.hacia, ''), v_prov);
  end if;

  -- 1) ¿ese archivo ya está?
  select * into ex from public.movimientos where empresa = p_empresa and archivo = v_archivo;
  if ex.id is not null then
    if v_reemp and ex.revisar and ex.creado_por = 'claude' then
      update public.movimientos
         set fecha = v_fecha,
             ingreso = case when v_ing then v_total else null end,
             egreso  = case when v_ing then null else v_total end,
             detalle = coalesce(nullif(v_det, ''), detalle),
             tipo = v_tipo, desde = v_desde, hacia = v_hacia,
             comentarios = coalesce(nullif(v_nota, ''), comentarios),
             actualizado_por = 'claude'
       where id = ex.id;
      return jsonb_build_object('estado', 'corregida', 'id', ex.id, 'tipo', v_tipo, 'desde', v_desde, 'hacia', v_hacia);
    end if;
    return jsonb_build_object('estado', 'ya_cargada', 'id', ex.id, 'revisar', ex.revisar);
  end if;

  -- 1b) si alguien borró la fila de este archivo (por duplicada o porque no corresponde), no se vuelve a crear
  if not coalesce((p_datos ->> 'forzar')::boolean, false)
     and exists (select 1 from public.movimientos_log l where l.accion = 'borrar' and l.antes ->> 'archivo' = v_archivo) then
    return jsonb_build_object('estado', 'descartada');
  end if;

  -- 2) ¿hay una fila cargada a mano que sea este documento? (mismo importe, fecha a ±5 días, sin archivo)
  select count(*) into v_n from public.movimientos
   where empresa = p_empresa and origen is null and archivo is null
     and (case when v_ing then ingreso else egreso end) = v_total and fecha between v_fecha - 5 and v_fecha + 5;
  if v_n >= 1 then
    select * into r from public.movimientos
     where empresa = p_empresa and origen is null and archivo is null
       and (case when v_ing then ingreso else egreso end) = v_total and fecha between v_fecha - 5 and v_fecha + 5
     order by (v_pal <> '' and public._sin_acentos(case when v_ing then desde else hacia end) like v_pal || '%') desc, abs(fecha - v_fecha), id
     limit 1;
    if v_n = 1 or (v_pal <> '' and public._sin_acentos(case when v_ing then r.desde else r.hacia end) like v_pal || '%') then
      update public.movimientos
         set archivo = v_archivo,
             factura = 'Sí',
             informacion = case
               when informacion ~ '^\[[^\]]*\]\(https?://' or informacion ~ '^https?://' then informacion        -- ya tenía link: no se toca
               else '[' || coalesce(nullif(replace(replace(btrim(informacion), '[', ''), ']', ''), ''), 'Factura') || '](' || v_link || ')'
             end,
             actualizado_por = 'claude'
       where id = r.id;
      return jsonb_build_object('estado', 'vinculada', 'id', r.id, 'fecha', r.fecha, 'detalle', r.detalle, 'hacia', r.hacia, 'desde', r.desde);
    end if;
  end if;

  -- 3) fila nueva "por revisar"
  insert into public.movimientos (empresa, fecha, ingreso, egreso, detalle, tipo, desde, hacia, estado, informacion, factura, pagado, clara, comentarios, archivo, revisar, creado_por)
  values (p_empresa, v_fecha, case when v_ing then v_total end, case when v_ing then null else v_total end, v_det, v_tipo, v_desde, v_hacia, 'Pendiente',
          '[Factura](' || v_link || ')', 'Sí', false, false, v_nota, v_archivo, true, 'claude')
  returning id into v_id;
  return jsonb_build_object('estado', 'nueva', 'id', v_id, 'tipo', v_tipo, 'desde', v_desde, 'hacia', v_hacia, 'posible_duplicado', v_n > 0);
end;
$$;
revoke all on function public.subir_factura(text, jsonb, text) from public;
grant execute on function public.subir_factura(text, jsonb, text) to anon, authenticated;

-- ---------------------------------------------------------------
-- 7. Pedidos de actualización de facturas (botón "Actualizar facturas")
-- ---------------------------------------------------------------
-- El botón de Finanzas deja un pedido ("revisá la carpeta de octubre"). Una
-- tarea programada en la Mac de Juan lo atiende: lee las facturas nuevas de
-- Drive, las sube con subir_factura() y marca el pedido como listo.
create table if not exists public.pedidos (
  id          bigint generated always as identity primary key,
  empresa     text not null default 'terrys-burgers-sl',
  tipo        text not null default 'facturas',
  periodo     text not null,                       -- '2026-10' (un mes) o '2026' (todo el año)
  estado      text not null default 'pendiente',   -- pendiente · en curso · listo · error
  resultado   jsonb,
  pedido_por  text default (auth.jwt() ->> 'email'),
  creado      timestamptz not null default now(),
  actualizado timestamptz not null default now()
);
alter table public.pedidos enable row level security;
revoke all on public.pedidos from anon, authenticated;
grant select, insert on public.pedidos to authenticated;
drop policy if exists pedidos_ver on public.pedidos;
create policy pedidos_ver on public.pedidos for select to authenticated using (public.es_admin());
drop policy if exists pedidos_crear on public.pedidos;
create policy pedidos_crear on public.pedidos for insert to authenticated with check (public.es_admin() and estado = 'pendiente');

-- Lo que usa la tarea de la Mac (token 'facturas'):
create or replace function public.pedidos_pendientes(p_token text, p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._token_valido('facturas', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  -- un pedido "en curso" desde hace más de 30 minutos se considera caído y se vuelve a atender
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'periodo', periodo, 'estado', estado, 'creado', creado, 'pedido_por', pedido_por) order by id)
                     from public.pedidos
                    where empresa = p_empresa and tipo = 'facturas'
                      and (estado = 'pendiente' or (estado = 'en curso' and actualizado < now() - interval '30 minutes'))), '[]'::jsonb);
end;
$$;
revoke all on function public.pedidos_pendientes(text, text) from public;
grant execute on function public.pedidos_pendientes(text, text) to anon, authenticated;

create or replace function public.pedido_estado(p_token text, p_id bigint, p_estado text, p_resultado jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._token_valido('facturas', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  if p_estado not in ('pendiente', 'en curso', 'listo', 'error') then
    raise exception 'estado inválido' using errcode = '22023';
  end if;
  update public.pedidos set estado = p_estado, resultado = coalesce(p_resultado, resultado), actualizado = now() where id = p_id;
  return jsonb_build_object('ok', found, 'id', p_id, 'estado', p_estado);
end;
$$;
revoke all on function public.pedido_estado(text, bigint, text, jsonb) from public;
grant execute on function public.pedido_estado(text, bigint, text, jsonb) to anon, authenticated;

create or replace function public.pedido_crear(p_token text, p_periodo text, p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v_id bigint;
begin
  if not public._token_valido('facturas', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  insert into public.pedidos (empresa, periodo, pedido_por) values (p_empresa, p_periodo, 'claude') returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;
revoke all on function public.pedido_crear(text, text, text) from public;
grant execute on function public.pedido_crear(text, text, text) to anon, authenticated;

-- ---------------------------------------------------------------
-- 9. Web pública (terrysburgers.com): reservas, consultas de eventos y agenda
-- ---------------------------------------------------------------
-- La web pública NO lee ni escribe estas tablas directo: solo llama a
-- web_reservar() / web_consulta_evento() (que validan y guardan) y lee la
-- agenda publicada. Todo lo demás lo ve y lo cambia solo un admin (es_admin()).

create table if not exists public.reservas (
  id          bigint generated always as identity primary key,
  creada      timestamptz not null default now(),
  fecha       date not null,
  hora        time not null,
  personas    int  not null check (personas between 1 and 30),
  nombre      text not null check (char_length(nombre) between 2 and 80),
  telefono    text not null check (char_length(telefono) between 6 and 30),
  email       text check (email is null or char_length(email) <= 120),
  comentario  text check (comentario is null or char_length(comentario) <= 500),
  estado      text not null default 'pendiente'
              check (estado in ('pendiente', 'confirmada', 'rechazada', 'cancelada')),
  nota        text,
  actualizada timestamptz not null default now()
);
create index if not exists reservas_fecha on public.reservas (fecha, hora);

create table if not exists public.eventos_consultas (
  id          bigint generated always as identity primary key,
  creada      timestamptz not null default now(),
  tipo        text not null check (tipo in ('privado', 'catering', 'otro')),
  nombre      text not null check (char_length(nombre) between 2 and 80),
  telefono    text not null check (char_length(telefono) between 6 and 30),
  email       text check (email is null or char_length(email) <= 120),
  fecha       date,
  personas    int check (personas is null or personas between 1 and 1000),
  mensaje     text check (mensaje is null or char_length(mensaje) <= 1500),
  estado      text not null default 'nueva' check (estado in ('nueva', 'respondida', 'cerrada')),
  nota        text,
  actualizada timestamptz not null default now()
);

create table if not exists public.agenda (
  id          bigint generated always as identity primary key,
  fecha       date not null,
  hora        text check (hora is null or char_length(hora) <= 40),
  titulo      text not null check (char_length(titulo) between 2 and 120),
  descripcion text check (descripcion is null or char_length(descripcion) <= 600),
  imagen_url  text check (imagen_url is null or imagen_url ~ '^https://'),
  publicado   boolean not null default true,
  creado      timestamptz not null default now()
);

alter table public.reservas          enable row level security;
alter table public.eventos_consultas enable row level security;
alter table public.agenda            enable row level security;
revoke all on public.reservas, public.eventos_consultas, public.agenda from anon, authenticated;
grant select, update, delete on public.reservas, public.eventos_consultas to authenticated;
grant select, insert, update, delete on public.agenda to authenticated;
grant select on public.agenda to anon;

drop policy if exists reservas_admin on public.reservas;
create policy reservas_admin on public.reservas for all to authenticated
  using (public.es_admin()) with check (public.es_admin());
drop policy if exists eventos_consultas_admin on public.eventos_consultas;
create policy eventos_consultas_admin on public.eventos_consultas for all to authenticated
  using (public.es_admin()) with check (public.es_admin());
drop policy if exists agenda_publica on public.agenda;
create policy agenda_publica on public.agenda for select to anon, authenticated
  using (publicado and fecha >= (now() at time zone 'Europe/Madrid')::date - 1);
drop policy if exists agenda_admin on public.agenda;
create policy agenda_admin on public.agenda for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- Texto vacío → null, recortado.
create or replace function public._txt(t text, maxlen int)
returns text language sql immutable as $$
  select nullif(left(btrim(coalesce(t, '')), maxlen), '');
$$;

-- Reserva desde la web. Horarios con reserva: 13:00–15:00 y 20:00–22:30
-- (cada 15 min), hasta 90 días adelante, de 1 a 30 personas (más → eventos).
-- Freno anti-abuso: 3 por teléfono por día y 200 en total por día.
create or replace function public.web_reservar(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy   date := (now() at time zone 'Europe/Madrid')::date;
  v_ahora time := (now() at time zone 'Europe/Madrid')::time;
  v_fecha date;
  v_hora  time;
  v_pers  int;
  v_tel   text := public._txt(p ->> 'telefono', 30);
  v_id    bigint;
begin
  if public._txt(p ->> 'web', 200) is not null then          -- campo trampa para bots
    return jsonb_build_object('ok', true);
  end if;
  begin
    v_fecha := (p ->> 'fecha')::date;
    v_hora  := (p ->> 'hora')::time;
    v_pers  := (p ->> 'personas')::int;
  exception when others then
    raise exception 'datos inválidos' using errcode = '22023';
  end;
  if v_fecha is null or v_fecha < v_hoy or v_fecha > v_hoy + 90 then
    raise exception 'fecha fuera de rango' using errcode = '22023';
  end if;
  if v_hora is null or extract(minute from v_hora)::int % 15 <> 0
     or not (v_hora between time '13:00' and time '15:00' or v_hora between time '20:00' and time '22:30') then
    raise exception 'horario sin reserva' using errcode = '22023';
  end if;
  if v_fecha = v_hoy and v_hora <= v_ahora + interval '30 minutes' then
    raise exception 'horario pasado' using errcode = '22023';
  end if;
  if v_pers is null or v_pers not between 1 and 30 then
    raise exception 'personas fuera de rango' using errcode = '22023';
  end if;
  if v_tel is null or v_tel !~ '^[0-9 +().-]{6,30}$' then
    raise exception 'teléfono inválido' using errcode = '22023';
  end if;
  if (select count(*) from public.reservas where telefono = v_tel and creada > now() - interval '1 day') >= 3
     or (select count(*) from public.reservas where creada > now() - interval '1 day') >= 200 then
    raise exception 'demasiadas reservas, llamanos' using errcode = '54000';
  end if;
  insert into public.reservas (fecha, hora, personas, nombre, telefono, email, comentario)
  values (v_fecha, v_hora, v_pers, public._txt(p ->> 'nombre', 80), v_tel,
          public._txt(p ->> 'email', 120), public._txt(p ->> 'comentario', 500))
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;
revoke all on function public.web_reservar(jsonb) from public;
grant execute on function public.web_reservar(jsonb) to anon, authenticated;

-- Consulta de evento privado / catering desde la web.
create or replace function public.web_consulta_evento(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_tel  text := public._txt(p ->> 'telefono', 30);
  v_fecha date;
  v_pers int;
  v_id   bigint;
begin
  if public._txt(p ->> 'web', 200) is not null then
    return jsonb_build_object('ok', true);
  end if;
  begin
    v_fecha := nullif(p ->> 'fecha', '')::date;
    v_pers  := nullif(p ->> 'personas', '')::int;
  exception when others then
    raise exception 'datos inválidos' using errcode = '22023';
  end;
  if v_tel is null or v_tel !~ '^[0-9 +().-]{6,30}$' then
    raise exception 'teléfono inválido' using errcode = '22023';
  end if;
  if (select count(*) from public.eventos_consultas where telefono = v_tel and creada > now() - interval '1 day') >= 3
     or (select count(*) from public.eventos_consultas where creada > now() - interval '1 day') >= 100 then
    raise exception 'demasiadas consultas, llamanos' using errcode = '54000';
  end if;
  insert into public.eventos_consultas (tipo, nombre, telefono, email, fecha, personas, mensaje)
  values (coalesce(nullif(p ->> 'tipo', ''), 'otro'), public._txt(p ->> 'nombre', 80), v_tel,
          public._txt(p ->> 'email', 120), v_fecha, v_pers, public._txt(p ->> 'mensaje', 1500))
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;
revoke all on function public.web_consulta_evento(jsonb) from public;
grant execute on function public.web_consulta_evento(jsonb) to anon, authenticated;

-- ---------------------------------------------------------------
-- 10. Aviso al celular cuando entra una reserva o una consulta de la web
-- ---------------------------------------------------------------
-- Manda una notificación push con ntfy (app gratis para iPhone/Android, sin
-- cuenta). El "tema" es como una contraseña: se genera y se guarda desde la
-- solapa Web del admin (nunca en este archivo, que es público). El aviso NO
-- lleva nombre ni teléfono del cliente: solo día, hora, personas y un link al admin.
-- Si el aviso falla, la reserva se guarda igual.

create extension if not exists pg_net with schema extensions;

create table if not exists public.web_avisos (
  id          int primary key default 1 check (id = 1),
  ntfy_tema   text check (ntfy_tema is null or ntfy_tema ~ '^[A-Za-z0-9_-]{12,64}$'),
  reservas    boolean not null default true,
  consultas   boolean not null default true,
  actualizado timestamptz not null default now()
);
insert into public.web_avisos (id) values (1) on conflict (id) do nothing;

alter table public.web_avisos enable row level security;
revoke all on public.web_avisos from anon, authenticated;
grant select, update on public.web_avisos to authenticated;
drop policy if exists web_avisos_admin on public.web_avisos;
create policy web_avisos_admin on public.web_avisos for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- "mié 11 nov" sin depender del idioma del servidor.
create or replace function public._dia_corto(d date)
returns text language sql immutable as $$
  select (array['dom','lun','mar','mié','jue','vie','sáb'])[extract(dow from d)::int + 1] || ' ' ||
         extract(day from d)::int || ' ' ||
         (array['ene','feb','mar','abr','may','jun','jul','ago','sep','oct','nov','dic'])[extract(month from d)::int];
$$;

create or replace function public._aviso_ntfy(p_tema text, p_titulo text, p_mensaje text, p_tag text, p_prioridad int default 3)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_tema is null then return; end if;
  perform net.http_post(
    url  := 'https://ntfy.sh/',
    body := jsonb_build_object(
      'topic', p_tema, 'title', p_titulo, 'message', p_mensaje,
      'tags', jsonb_build_array(p_tag), 'priority', p_prioridad,
      'click', 'https://admin.terrysburgers.com/'));
exception when others then
  raise warning 'aviso ntfy no enviado: %', sqlerrm;   -- nunca frena la reserva
end;
$$;
revoke all on function public._aviso_ntfy(text, text, text, text, int) from public, anon, authenticated;

create or replace function public.web_avisar()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  a public.web_avisos;
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  select * into a from public.web_avisos where id = 1;
  if a.ntfy_tema is null then return new; end if;
  if tg_table_name = 'reservas' and a.reservas then
    perform public._aviso_ntfy(a.ntfy_tema,
      case when new.fecha = v_hoy then 'Reserva nueva para HOY' else 'Reserva nueva' end,
      public._dia_corto(new.fecha) || ' · ' || to_char(new.hora, 'HH24:MI') || ' · ' ||
        new.personas || case when new.personas = 1 then ' persona' else ' personas' end,
      'hamburger', case when new.fecha = v_hoy then 5 else 4 end);
  elsif tg_table_name = 'eventos_consultas' and a.consultas then
    perform public._aviso_ntfy(a.ntfy_tema, 'Consulta de evento',
      case new.tipo when 'privado' then 'Evento privado' when 'catering' then 'Catering' else 'Otra consulta' end ||
        coalesce(' · ' || public._dia_corto(new.fecha), '') ||
        coalesce(' · ' || new.personas || ' personas', ''),
      'tada', 4);
  end if;
  return new;
end;
$$;
revoke all on function public.web_avisar() from public, anon, authenticated;

drop trigger if exists reservas_avisar on public.reservas;
create trigger reservas_avisar after insert on public.reservas
  for each row execute function public.web_avisar();
drop trigger if exists eventos_consultas_avisar on public.eventos_consultas;
create trigger eventos_consultas_avisar after insert on public.eventos_consultas
  for each row execute function public.web_avisar();

-- Botón "Probar aviso" del admin.
create or replace function public.web_probar_aviso()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v_tema text;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  select ntfy_tema into v_tema from public.web_avisos where id = 1;
  if v_tema is null then raise exception 'falta el tema de ntfy' using errcode = '22023'; end if;
  perform public._aviso_ntfy(v_tema, 'Prueba de Terry''s',
    'Si ves esto, los avisos de reservas funcionan 🍔', 'white_check_mark', 3);
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.web_probar_aviso() from public, anon;
grant execute on function public.web_probar_aviso() to authenticated;

-- ---------------------------------------------------------------
-- 11. Reservas online de hasta 30 personas
-- ---------------------------------------------------------------
-- Para bases creadas antes: cambia el límite de la tabla. La función
-- web_reservar() de la parte 9 ya acepta hasta 30.
alter table public.reservas drop constraint if exists reservas_personas_check;
alter table public.reservas add constraint reservas_personas_check check (personas between 1 and 30);

-- ---------------------------------------------------------------
-- 12. Pedidos take away desde la web (terrysburgers.com/pedido/)
-- ---------------------------------------------------------------
-- Igual que las reservas: la web solo llama a web_pedir() (parte 13), que valida
-- el horario, arma las líneas y calcula el total con los precios de la tabla
-- productos (no confía en lo que manda el navegador).
-- Por ahora se paga en el local al retirar.

create table if not exists public.pedidos_take (
  id          bigint generated always as identity primary key,
  creado      timestamptz not null default now(),
  dia         date not null,
  hora        time not null,
  nombre      text not null check (char_length(nombre) between 2 and 80),
  telefono    text not null check (char_length(telefono) between 6 and 30),
  comentario  text check (comentario is null or char_length(comentario) <= 500),
  items       jsonb not null,           -- [{id, nombre, extra, cant, precio}]
  unidades    int not null check (unidades between 1 and 200),
  total       numeric(8,2) not null check (total >= 0),
  estado      text not null default 'nuevo'
              check (estado in ('nuevo', 'preparando', 'listo', 'entregado', 'cancelado')),
  nota        text,
  actualizado timestamptz not null default now()
);
create index if not exists pedidos_take_dia on public.pedidos_take (dia, hora);

alter table public.pedidos_take enable row level security;
revoke all on public.pedidos_take from anon, authenticated;
grant select, update, delete on public.pedidos_take to authenticated;
drop policy if exists pedidos_take_admin on public.pedidos_take;
create policy pedidos_take_admin on public.pedidos_take for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- web_pedir(): está en la parte 13 (cobra con los precios de la tabla productos).

-- Aviso al celular también para los pedidos (reemplaza la web_avisar() de la parte 10).
alter table public.web_avisos add column if not exists pedidos boolean not null default true;

create or replace function public.web_avisar()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  a public.web_avisos;
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  select * into a from public.web_avisos where id = 1;
  if a.ntfy_tema is null then return new; end if;
  if tg_table_name = 'reservas' and a.reservas then
    perform public._aviso_ntfy(a.ntfy_tema,
      case when new.fecha = v_hoy then 'Reserva nueva para HOY' else 'Reserva nueva' end,
      public._dia_corto(new.fecha) || ' · ' || to_char(new.hora, 'HH24:MI') || ' · ' ||
        new.personas || case when new.personas = 1 then ' persona' else ' personas' end,
      'hamburger', case when new.fecha = v_hoy then 5 else 4 end);
  elsif tg_table_name = 'eventos_consultas' and a.consultas then
    perform public._aviso_ntfy(a.ntfy_tema, 'Consulta de evento',
      case new.tipo when 'privado' then 'Evento privado' when 'catering' then 'Catering' else 'Otra consulta' end ||
        coalesce(' · ' || public._dia_corto(new.fecha), '') ||
        coalesce(' · ' || new.personas || ' personas', ''),
      'tada', 4);
  elsif tg_table_name = 'pedidos_take' and a.pedidos then
    perform public._aviso_ntfy(a.ntfy_tema,
      case when new.dia = v_hoy then 'Pedido take away para HOY' else 'Pedido take away' end,
      public._dia_corto(new.dia) || ' · retira ' || to_char(new.hora, 'HH24:MI') || ' · ' ||
        new.unidades || case when new.unidades = 1 then ' producto' else ' productos' end || ' · ' ||
        replace(to_char(new.total, 'FM9990.00'), '.', ',') || ' €',
      'takeout_box', 5);
  end if;
  return new;
end;
$$;
revoke all on function public.web_avisar() from public, anon, authenticated;

drop trigger if exists pedidos_take_avisar on public.pedidos_take;
create trigger pedidos_take_avisar after insert on public.pedidos_take
  for each row execute function public.web_avisar();

-- ---------------------------------------------------------------
-- 13. Productos (carta de la página de pedidos) editables desde el admin
-- ---------------------------------------------------------------
-- La solapa Pedidos del admin carga, edita y saca productos; la página
-- terrysburgers.com/pedido/ los lee de acá (solo los activos y marcados para
-- take away) y web_pedir() cobra con estos precios. "terraza" queda marcado
-- para cuando se pueda pedir desde la mesa.
-- Las fotos se suben al bucket público "productos" de Supabase Storage.

create table if not exists public.productos (
  id           text primary key check (id ~ '^[a-z0-9-]{2,40}$'),
  categoria    text not null check (categoria in ('burgers', 'picar', 'bebidas', 'postres')),
  nombre       text not null check (char_length(nombre) between 2 and 60),
  descripcion  text check (descripcion is null or char_length(descripcion) <= 200),
  precio       numeric(6,2) not null check (precio >= 0),          -- simple / único
  precio_doble numeric(6,2) check (precio_doble is null or precio_doble >= 0),
  salsas       text[],                                             -- si tiene, hay que elegir una
  foto_url     text check (foto_url is null or foto_url ~ '^https://'),
  take_away    boolean not null default true,
  terraza      boolean not null default true,
  activo       boolean not null default true,
  orden        int not null default 100,
  actualizado  timestamptz not null default now()
);

alter table public.productos enable row level security;
revoke all on public.productos from anon, authenticated;
grant select on public.productos to anon;
grant select, insert, update, delete on public.productos to authenticated;
drop policy if exists productos_publicos on public.productos;
create policy productos_publicos on public.productos for select to anon, authenticated
  using (activo);
drop policy if exists productos_admin on public.productos;
create policy productos_admin on public.productos for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- Carta 2026 de arranque (si ya existen, no se pisan).
insert into public.productos (id, categoria, nombre, descripcion, precio, precio_doble, salsas, foto_url, orden) values
  ('terry',  'burgers', 'Terry',  'Con doble cheddar',                              7.90,  9.90, null, 'https://terrysburgers.com/assets/img/burgers/terry.jpg',  10),
  ('torch',  'burgers', 'Torch',  'Con doble cheddar y bacon',                      9.50, 11.50, null, 'https://terrysburgers.com/assets/img/burgers/torch.jpg',  20),
  ('russel', 'burgers', 'Russel', 'Con cheddar, lechuga, tomate y salsa mil islas', 9.00, 11.00, null, 'https://terrysburgers.com/assets/img/burgers/russel.jpg', 30),
  ('zulma',  'burgers', 'Zulma',  'Con cheddar, ketchup, mostaza y cebolla picada', 9.00, 11.00, null, 'https://terrysburgers.com/assets/img/burgers/zulma.jpg',  40),
  ('rumpi',  'burgers', 'Rumpi',  'Con cheddar y cebolla smasheada',                9.00, 11.00, null, 'https://terrysburgers.com/assets/img/burgers/rumpy.jpg',  50),
  ('buba',   'burgers', 'Buba',   'Con muzzarellitas, cheddar y barbacoa',          9.50, 11.50, null, 'https://terrysburgers.com/assets/img/burgers/buba.jpg',   60),
  ('patatas',        'picar', 'Patatas fritas',  null,                                   4.00, null, null, null, 10),
  ('patatas-russel', 'picar', 'Patatas Russel',  'Con salsa mil islas y bacon crocante', 6.00, null, null, null, 20),
  ('patatas-torch',  'picar', 'Patatas Torch',   'Con cheddar y bacon crocante',         6.00, null, null, null, 30),
  ('boniatos',       'picar', 'Boniatos',        null,                                   6.00, null, null, null, 40),
  ('muzzarellitas',  'picar', 'Muzzarellitas',   '8 unidades · elegí la salsa', 8.50, null, array['Barbacoa','Cheddar','Alioli'], null, 50),
  ('nuggets',        'picar', 'Nuggets',         '8 unidades · elegí la salsa', 8.50, null, array['Barbacoa','Cheddar','Alioli'], null, 60),
  ('aros',           'picar', 'Aros de cebolla', '8 unidades · elegí la salsa', 8.50, null, array['Barbacoa','Cheddar','Alioli'], null, 70),
  ('agua',       'bebidas', 'Agua mineral',      null, 2.20, null, null, null, 10),
  ('aquarius',   'bebidas', 'Aquarius',          null, 2.50, null, null, null, 20),
  ('cocacola',   'bebidas', 'Bebidas Coca-Cola', null, 2.50, null, null, null, 30),
  ('estrella',   'bebidas', 'Estrella Damm',     null, 2.90, null, null, null, 40),
  ('estrella00', 'bebidas', 'Estrella Damm 0,0', null, 2.90, null, null, null, 50),
  ('turia',      'bebidas', 'Turia',             null, 3.50, null, null, null, 60),
  ('damm-lemon', 'bebidas', 'Damm Lemon',        null, 3.20, null, null, null, 70),
  ('quilmes',    'bebidas', 'Quilmes Argentina', null, 3.70, null, null, null, 80),
  ('vino',       'bebidas', 'Copa de vino',      null, 3.20, null, null, null, 90),
  ('franui',     'postres', 'Franui', 'Frambuesas frescas bañadas en doble chocolate', 5.50, null, null, null, 10)
on conflict (id) do nothing;

-- Fotos: bucket público (cualquiera puede ver la foto), solo un admin sube o borra.
insert into storage.buckets (id, name, public) values ('productos', 'productos', true)
on conflict (id) do nothing;
drop policy if exists productos_fotos_admin_ins on storage.objects;
create policy productos_fotos_admin_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'productos' and public.es_admin());
drop policy if exists productos_fotos_admin_upd on storage.objects;
create policy productos_fotos_admin_upd on storage.objects for update to authenticated
  using (bucket_id = 'productos' and public.es_admin());
drop policy if exists productos_fotos_admin_del on storage.objects;
create policy productos_fotos_admin_del on storage.objects for delete to authenticated
  using (bucket_id = 'productos' and public.es_admin());

-- Pedido take away: cobra con los precios de la tabla productos.
-- items: [{id, variante: 'simple'|'doble'|null, salsa: text|null, cant}]
create or replace function public.web_pedir(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy   date := (now() at time zone 'Europe/Madrid')::date;
  v_ahora time := (now() at time zone 'Europe/Madrid')::time;
  v_dia   date;
  v_hora  time;
  v_tel   text := public._txt(p ->> 'telefono', 30);
  v_it    jsonb;
  v_pr    public.productos;
  v_var   text;
  v_salsa text;
  v_cant  int;
  v_precio numeric(6,2);
  v_lineas jsonb := '[]';
  v_unid  int := 0;
  v_total numeric(8,2) := 0;
  v_pid   bigint;
begin
  if public._txt(p ->> 'web', 200) is not null then          -- campo trampa para bots
    return jsonb_build_object('ok', true);
  end if;
  begin
    v_dia  := (p ->> 'dia')::date;
    v_hora := (p ->> 'hora')::time;
  exception when others then
    raise exception 'datos inválidos' using errcode = '22023';
  end;
  if v_dia is null or v_dia < v_hoy or v_dia > v_hoy + 1 then
    raise exception 'día fuera de rango' using errcode = '22023';
  end if;
  -- se recoge desde 15 min después de abrir hasta el cierre, cada 15 min
  if v_hora is null or extract(minute from v_hora)::int % 15 <> 0
     or not (v_hora between time '13:15' and time '15:30' or v_hora between time '20:15' and time '23:00') then
    raise exception 'horario sin pedidos' using errcode = '22023';
  end if;
  if v_dia = v_hoy and v_hora < v_ahora + interval '30 minutes' then
    raise exception 'horario pasado' using errcode = '22023';
  end if;
  if v_tel is null or v_tel !~ '^[0-9 +().-]{6,30}$' then
    raise exception 'teléfono inválido' using errcode = '22023';
  end if;
  if public._txt(p ->> 'nombre', 80) is null or char_length(public._txt(p ->> 'nombre', 80)) < 2 then
    raise exception 'falta el nombre' using errcode = '22023';
  end if;
  if jsonb_typeof(p -> 'items') <> 'array' or jsonb_array_length(p -> 'items') not between 1 and 60 then
    raise exception 'pedido vacío' using errcode = '22023';
  end if;

  for v_it in select * from jsonb_array_elements(p -> 'items') loop
    select * into v_pr from public.productos
      where id = left(coalesce(v_it ->> 'id', ''), 40) and activo and take_away;
    v_var   := nullif(v_it ->> 'variante', '');
    v_salsa := nullif(v_it ->> 'salsa', '');
    begin v_cant := (v_it ->> 'cant')::int; exception when others then v_cant := null; end;
    if v_pr.id is null or v_cant is null or v_cant not between 1 and 50 then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    -- con precio doble hay que elegir simple o doble; sin precio doble, nada
    if v_pr.precio_doble is not null then
      if v_var is null or v_var not in ('simple', 'doble') then raise exception 'producto inválido' using errcode = '22023'; end if;
    elsif v_var is not null then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    -- con salsas hay que elegir una de la lista; sin salsas, ninguna
    if coalesce(cardinality(v_pr.salsas), 0) > 0 then
      if v_salsa is null or not (v_salsa = any(v_pr.salsas)) then raise exception 'producto inválido' using errcode = '22023'; end if;
    elsif v_salsa is not null then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    v_precio := case when v_var = 'doble' then v_pr.precio_doble else v_pr.precio end;
    v_lineas := v_lineas || jsonb_build_object(
      'id', v_pr.id, 'nombre', v_pr.nombre,
      'extra', case when v_var is not null then initcap(v_var) when v_salsa is not null then 'Salsa ' || lower(v_salsa) end,
      'cant', v_cant, 'precio', v_precio);
    v_unid  := v_unid + v_cant;
    v_total := v_total + v_cant * v_precio;
  end loop;
  if v_unid > 200 then raise exception 'pedido demasiado grande' using errcode = '22023'; end if;

  if (select count(*) from public.pedidos_take where telefono = v_tel and creado > now() - interval '1 day') >= 5
     or (select count(*) from public.pedidos_take where creado > now() - interval '1 day') >= 300 then
    raise exception 'demasiados pedidos, llamanos' using errcode = '54000';
  end if;

  insert into public.pedidos_take (dia, hora, nombre, telefono, comentario, items, unidades, total)
  values (v_dia, v_hora, public._txt(p ->> 'nombre', 80), v_tel, public._txt(p ->> 'comentario', 500),
          v_lineas, v_unid, v_total)
  returning id into v_pid;
  return jsonb_build_object('ok', true, 'id', v_pid, 'total', v_total);
end;
$$;
revoke all on function public.web_pedir(jsonb) from public;
grant execute on function public.web_pedir(jsonb) to anon, authenticated;

-- ---------------------------------------------------------------
-- 14. Pedidos take away → Ágora (programa enviar-pedidos.ps1 en el TPV)
-- ---------------------------------------------------------------
-- El TPV pregunta cada 15 s por los pedidos nuevos (agora_pendientes) y los carga
-- en Ágora en la serie WEB; después avisa cómo le fue (agora_marcar). Usa el mismo
-- token 'agora' que subir-ventas.ps1. Cada producto de la web dice qué producto de
-- Ágora es (agora_id, y agora_id_doble para la versión doble) y, si tiene salsas,
-- qué producto de Ágora es cada salsa (agora_salsas: {"Barbacoa": 2167, ...}).

alter table public.productos add column if not exists agora_id int;
alter table public.productos add column if not exists agora_id_doble int;
alter table public.productos add column if not exists agora_salsas jsonb;

alter table public.pedidos_take add column if not exists agora_estado text
  check (agora_estado is null or agora_estado in ('enviado', 'error'));
alter table public.pedidos_take add column if not exists agora_numero int;
alter table public.pedidos_take add column if not exists agora_error text;
alter table public.pedidos_take add column if not exists agora_enviado timestamptz;
alter table public.pedidos_take add column if not exists agora_intentos int not null default 0;

-- Códigos de Ágora de la carta 2026 (versiones TAKE AWAY). Se pueden cambiar en la solapa Pedidos.
update public.productos p set agora_id = v.a, agora_id_doble = v.d, agora_salsas = v.s
from (values
  ('terry', 3194, 3197, null::jsonb), ('torch', 3198, 3199, null), ('russel', 3204, 3205, null),
  ('zulma', 3200, 3201, null), ('rumpi', 3202, 3203, null), ('buba', 3206, 3207, null),
  ('patatas', 3190, null, null), ('patatas-russel', 3196, null, null), ('patatas-torch', 3195, null, null),
  ('boniatos', 3215, null, null),
  ('muzzarellitas', 3191, null, '{"Barbacoa": 2167, "Cheddar": 2166, "Alioli": 2165}'),
  ('nuggets',       3192, null, '{"Barbacoa": 2167, "Cheddar": 2166, "Alioli": 2165}'),
  ('aros',          3193, null, '{"Barbacoa": 2167, "Cheddar": 2166, "Alioli": 2165}'),
  ('agua', 3217, null, null), ('aquarius', 3208, null, null), ('cocacola', 3187, null, null),
  ('estrella', 2159, null, null), ('estrella00', 2158, null, null), ('turia', 2051, null, null),
  ('damm-lemon', 3225, null, null), ('quilmes', 3216, null, null), ('vino', 3264, null, null),
  ('franui', 2053, null, null)
) as v(id, a, d, s)
where p.id = v.id and p.agora_id is null;

-- Los pedidos que ya existían (pruebas) no se mandan.
update public.pedidos_take set agora_estado = 'error', agora_intentos = 5,
       agora_error = 'Anterior a la conexión con Ágora (no se manda)'
 where agora_estado is null;

-- Pedidos para mandar a Ágora: los que no se mandaron (o fallaron menos de 5 veces),
-- no cancelados y para hoy o mañana. Cada línea trae el código de Ágora ya resuelto.
create or replace function public.agora_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
  r public.pedidos_take;
  l jsonb;
  pr public.productos;
  v_extra text; v_var text; v_salsa text; v_agora int; v_addin int;
  v_lineas jsonb;
  v_out jsonb := '[]';
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.integraciones set ultimo_uso = now() where nombre = 'agora';
  for r in select * from public.pedidos_take
            where estado <> 'cancelado' and dia >= v_hoy
              and (agora_estado is null or (agora_estado = 'error' and agora_intentos < 5))
            order by creado limit 20 loop
    v_lineas := '[]';
    for l in select * from jsonb_array_elements(r.items) loop
      select * into pr from public.productos where id = l ->> 'id';
      v_extra := coalesce(l ->> 'extra', '');
      v_var   := case when lower(v_extra) in ('simple', 'doble') then lower(v_extra) end;
      v_salsa := case when v_extra ilike 'Salsa %' then substr(v_extra, 7) end;
      v_agora := case when v_var = 'doble' then pr.agora_id_doble else pr.agora_id end;
      v_addin := null;
      if v_salsa is not null and pr.agora_salsas is not null then
        select value::int into v_addin from jsonb_each_text(pr.agora_salsas) where lower(key) = lower(v_salsa) limit 1;
      end if;
      v_lineas := v_lineas || jsonb_build_object(
        'id', l ->> 'id', 'nombre', l ->> 'nombre', 'extra', nullif(v_extra, ''),
        'cant', (l ->> 'cant')::int, 'precio', (l ->> 'precio')::numeric,
        'agora_id', v_agora, 'agora_salsa', v_addin, 'salsa', v_salsa);
    end loop;
    v_out := v_out || jsonb_build_object(
      'id', r.id, 'creado', r.creado, 'dia', r.dia, 'hora', to_char(r.hora, 'HH24:MI'),
      'nombre', r.nombre, 'telefono', r.telefono, 'comentario', r.comentario,
      'total', r.total, 'pagado', false, 'lineas', v_lineas, 'intentos', r.agora_intentos);
  end loop;
  return v_out;
end;
$$;
revoke all on function public.agora_pendientes(text) from public;
grant execute on function public.agora_pendientes(text) to anon, authenticated;

-- El TPV avisa cómo le fue: ok → 'enviado' con el número de Ágora; si no, 'error' con el motivo.
create or replace function public.agora_marcar(p_token text, p_id bigint, p_ok boolean, p_numero int default null, p_error text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.pedidos_take set
    agora_estado   = case when p_ok then 'enviado' else 'error' end,
    agora_numero   = case when p_ok then p_numero else agora_numero end,
    agora_error    = case when p_ok then null else left(p_error, 500) end,
    agora_enviado  = case when p_ok then now() else agora_enviado end,
    agora_intentos = agora_intentos + case when p_ok then 0 else 1 end
  where id = p_id;
end;
$$;
revoke all on function public.agora_marcar(text, bigint, boolean, int, text) from public;
grant execute on function public.agora_marcar(text, bigint, boolean, int, text) to anon, authenticated;

-- ---------------------------------------------------------------
-- 15. Avisos ntfy con cuenta propia (token)
-- ---------------------------------------------------------------
-- Sin cuenta, ntfy.sh limita los mensajes por dirección IP, y la de Supabase la
-- comparten muchos proyectos: el cupo diario se agota ("429 daily message quota
-- reached") y no llegan los avisos. Con el token de una cuenta gratis de ntfy.sh,
-- el límite pasa a ser el de esa cuenta. El token se pega en el admin (panel
-- Avisos al celular) y queda solo en esta tabla, que solo leen los admins.

alter table public.web_avisos add column if not exists ntfy_token text
  check (ntfy_token is null or ntfy_token ~ '^tk_[A-Za-z0-9]{10,64}$');

create or replace function public._aviso_ntfy(p_tema text, p_titulo text, p_mensaje text, p_tag text, p_prioridad int default 3)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_token text;
begin
  if p_tema is null then return; end if;
  select ntfy_token into v_token from public.web_avisos where id = 1;
  perform net.http_post(
    url  := 'https://ntfy.sh/',
    body := jsonb_build_object(
      'topic', p_tema, 'title', p_titulo, 'message', p_mensaje,
      'tags', jsonb_build_array(p_tag), 'priority', p_prioridad,
      'click', 'https://admin.terrysburgers.com/'),
    headers := case when v_token is null then '{"Content-Type": "application/json"}'::jsonb
                    else jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || v_token) end);
exception when others then
  raise warning 'aviso ntfy no enviado: %', sqlerrm;   -- nunca frena la reserva ni el pedido
end;
$$;
revoke all on function public._aviso_ntfy(text, text, text, text, int) from public, anon, authenticated;

-- ---------------------------------------------------------------
-- 16. Aviso de pedidos take away desde el TPV
-- ---------------------------------------------------------------
-- ntfy.sh gratis limita por IP y la de Supabase es compartida (429). Los avisos
-- de pedidos los manda ahora enviar-pedidos.ps1 desde la conexión del local:
-- le pide a Supabase los pedidos sin avisar (con el tema y el texto ya armados)
-- y después los marca. Solo pedidos de las últimas 6 horas (si el TPV estuvo
-- apagado no llega una avalancha de avisos viejos).

alter table public.pedidos_take add column if not exists avisado timestamptz;
update public.pedidos_take set avisado = coalesce(avisado, now()) where avisado is null;

-- Supabase ya no intenta avisar los pedidos (reservas y consultas siguen igual).
drop trigger if exists pedidos_take_avisar on public.pedidos_take;

create or replace function public.tpv_avisos_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  a public.web_avisos;
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  select * into a from public.web_avisos where id = 1;
  if a.ntfy_tema is null or not coalesce(a.pedidos, true) then
    return jsonb_build_object('tema', null, 'avisos', '[]'::jsonb);
  end if;
  -- Datos sueltos: el texto lo arma el TPV (sin nombre ni teléfono del cliente).
  return jsonb_build_object('tema', a.ntfy_tema, 'avisos', coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', p.id, 'dia', to_char(p.dia, 'DD/MM'), 'hora', to_char(p.hora, 'HH24:MI'),
      'cuando', case when p.dia = v_hoy then 'hoy' when p.dia = v_hoy + 1 then 'manana' else 'otro' end,
      'unidades', p.unidades, 'total', p.total, 'comentario', p.comentario is not null,
      'items', (select coalesce(jsonb_agg(jsonb_build_object('cant', i ->> 'cant', 'nombre', i ->> 'nombre', 'extra', i ->> 'extra')), '[]'::jsonb)
                  from jsonb_array_elements(p.items) i)) order by p.creado)
    from public.pedidos_take p
    where p.avisado is null and p.estado <> 'cancelado' and p.creado > now() - interval '6 hours'), '[]'::jsonb));
end;
$$;
revoke all on function public.tpv_avisos_pendientes(text) from public;
grant execute on function public.tpv_avisos_pendientes(text) to anon, authenticated;

create or replace function public.tpv_aviso_marcar(p_token text, p_ids bigint[])
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.pedidos_take set avisado = now() where id = any(p_ids) and avisado is null;
end;
$$;
revoke all on function public.tpv_aviso_marcar(text, bigint[]) from public;
grant execute on function public.tpv_aviso_marcar(text, bigint[]) to anon, authenticated;

-- ---------------------------------------------------------------
-- 17. Estado de los pedidos en Ágora → admin
-- ---------------------------------------------------------------
-- Cada 30 s el TPV exporta de Ágora los pedidos de la serie WEB y manda su estado
-- (agora_estados). La API de Ágora solo distingue Pending, Cancelled e Invoiced:
-- anulado en Ágora → 'cancelado'; cobrado (facturado) en Ágora → 'entregado'.

alter table public.pedidos_take add column if not exists agora_status text;
alter table public.pedidos_take add column if not exists agora_status_at timestamptz;

-- p_estados: [{"numero": 105, "status": "Invoiced"}, ...]  → cuántos pedidos cambiaron
create or replace function public.agora_estados(p_token text, p_estados jsonb)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  e jsonb;
  v_status text;
  v_n int := 0;
  v_filas int;
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  if jsonb_typeof(p_estados) <> 'array' then return 0; end if;
  for e in select * from jsonb_array_elements(p_estados) loop
    v_status := left(e ->> 'status', 30);
    update public.pedidos_take set
      agora_status = v_status,
      agora_status_at = now(),
      estado = case
        when v_status = 'Cancelled' and estado <> 'cancelado' then 'cancelado'
        when v_status = 'Invoiced' and estado not in ('entregado', 'cancelado') then 'entregado'
        else estado end,
      actualizado = case
        when (v_status = 'Cancelled' and estado <> 'cancelado')
          or (v_status = 'Invoiced' and estado not in ('entregado', 'cancelado')) then now()
        else actualizado end
    where agora_numero = (e ->> 'numero')::int
      and agora_estado = 'enviado'
      and agora_status is distinct from v_status;
    get diagnostics v_filas = row_count;
    v_n := v_n + v_filas;
  end loop;
  return v_n;
end;
$$;
revoke all on function public.agora_estados(text, jsonb) from public;
grant execute on function public.agora_estados(text, jsonb) to anon, authenticated;

-- ---------------------------------------------------------------
-- 18. Carta de pedidos sincronizada con Ágora (extras, quitar, salsas y menús)
-- ---------------------------------------------------------------
-- El TPV sube cada hora el catálogo de Ágora (agora_subir_catalogo): producto,
-- precio de la tarifa Local y sus grupos de opciones (EXTRA, QUITAR, SALSA,
-- HAMBURGUESA SIMPLE, BEBIDA…, con mínimo, máximo y precio de cada opción).
-- La tabla productos sigue siendo la carta de la web (qué se muestra, nombre
-- lindo, foto, descripción, orden), pero el precio y las opciones salen de
-- Ágora por agora_id / agora_id_doble. web_carta() arma la carta para la página
-- y web_pedir() valida y cobra las opciones con esos mismos datos.

create table if not exists public.agora_catalogo (
  id          int primary key,             -- ProductId de Ágora
  nombre      text not null,
  cocina      text,                        -- orden de preparación (Bebidas, Fritos, Hamburguesas…)
  precio      numeric(6,2),                -- tarifa Local (la que usa el centro TAKE AWAY)
  roles       jsonb not null default '[]', -- [{nombre, min, max, opciones:[{id, nombre, precio}]}]
  activo      boolean not null default true,
  actualizado timestamptz not null default now()
);
alter table public.agora_catalogo enable row level security;
revoke all on public.agora_catalogo from anon, authenticated;
grant select on public.agora_catalogo to authenticated;
drop policy if exists agora_catalogo_admin on public.agora_catalogo;
create policy agora_catalogo_admin on public.agora_catalogo for select to authenticated using (public.es_admin());

-- Menús como categoría propia.
alter table public.productos drop constraint if exists productos_categoria_check;
alter table public.productos add constraint productos_categoria_check
  check (categoria in ('burgers', 'menus', 'picar', 'bebidas', 'postres'));

-- El TPV sube el catálogo entero; lo que ya no viene queda inactivo.
create or replace function public.agora_subir_catalogo(p_token text, p_productos jsonb)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare v_n int;
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  if jsonb_typeof(p_productos) <> 'array' or jsonb_array_length(p_productos) = 0 then return 0; end if;
  insert into public.agora_catalogo (id, nombre, cocina, precio, roles, activo, actualizado)
  select (x ->> 'id')::int, left(x ->> 'nombre', 120), left(x ->> 'cocina', 60),
         nullif(x ->> 'precio', '')::numeric, coalesce(x -> 'roles', '[]'::jsonb), true, now()
    from jsonb_array_elements(p_productos) x
  on conflict (id) do update set nombre = excluded.nombre, cocina = excluded.cocina, precio = excluded.precio,
    roles = excluded.roles, activo = true, actualizado = now();
  get diagnostics v_n = row_count;
  update public.agora_catalogo set activo = false, actualizado = now()
   where activo and id not in (select (x ->> 'id')::int from jsonb_array_elements(p_productos) x);
  return v_n;
end;
$$;
revoke all on function public.agora_subir_catalogo(text, jsonb) from public;
grant execute on function public.agora_subir_catalogo(text, jsonb) to anon, authenticated;

-- "EXTRA MEDALLÓN" → "Extra medallón", "POTE ALIOLI" → "Alioli", "RUMPI DOBLE TAKE AWAY" → "Rumpi doble"
create or replace function public._nombre_lindo(t text)
returns text
language sql
immutable
as $$
  select case when x is null or x = '' then x
              else upper(left(x, 1)) || translate(lower(substr(x, 2)), 'ÁÉÍÓÚÑÜÀÈÌÒÙÇ', 'áéíóúñüàèìòùç') end
    from (select btrim(regexp_replace(regexp_replace(t, '\s+TAKE\s+AWAY\s*$', '', 'i'), '^POTE\s+', '', 'i')) as x) s;
$$;

-- Una variante de un producto de la web: precio y opciones (de Ágora si está en el catálogo;
-- si no, el precio del admin y, si tiene salsas cargadas a mano, un grupo "Salsa").
create or replace function public._carta_variante(pr public.productos, p_var text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_aid int := case when p_var = 'doble' then pr.agora_id_doble else pr.agora_id end;
  c public.agora_catalogo;
  v_roles jsonb := '[]';
begin
  select * into c from public.agora_catalogo where id = v_aid and activo;
  if c.id is not null then
    select coalesce(jsonb_agg(jsonb_build_object(
             'nombre', public._nombre_lindo(r ->> 'nombre'),
             'min', coalesce((r ->> 'min')::int, 0), 'max', greatest(coalesce((r ->> 'max')::int, 1), 1),
             'opciones', (select coalesce(jsonb_agg(jsonb_build_object(
                                 'id', (o ->> 'id')::int, 'nombre', public._nombre_lindo(o ->> 'nombre'),
                                 'precio', coalesce(nullif(o ->> 'precio', '')::numeric, 0))), '[]'::jsonb)
                            from jsonb_array_elements(r -> 'opciones') o))), '[]'::jsonb)
      into v_roles
      from jsonb_array_elements(c.roles) r
     where jsonb_array_length(coalesce(r -> 'opciones', '[]'::jsonb)) > 0;
  elsif coalesce(cardinality(pr.salsas), 0) > 0 then
    v_roles := jsonb_build_array(jsonb_build_object('nombre', 'Salsa', 'min', 1, 'max', 1,
      'opciones', (select jsonb_agg(jsonb_build_object(
                      'id', coalesce((select value::int from jsonb_each_text(coalesce(pr.agora_salsas, '{}')) where lower(key) = lower(s) limit 1), -n::int),
                      'nombre', s, 'precio', 0) order by n)
                     from unnest(pr.salsas) with ordinality as u(s, n))));
  end if;
  return jsonb_build_object(
    'v', coalesce(p_var, ''), 'agora_id', v_aid,
    'precio', coalesce(c.precio, case when p_var = 'doble' then pr.precio_doble else pr.precio end),
    'roles', v_roles);
end;
$$;
revoke all on function public._carta_variante(public.productos, text) from public, anon, authenticated;

-- Carta para terrysburgers.com/pedido/ (productos activos con take away).
create or replace function public.web_carta()
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', p.id, 'categoria', p.categoria, 'nombre', p.nombre, 'descripcion', p.descripcion,
           'foto_url', p.foto_url,
           'variantes', case when p.agora_id_doble is not null or p.precio_doble is not null
                             then jsonb_build_array(public._carta_variante(p, 'simple'), public._carta_variante(p, 'doble'))
                             else jsonb_build_array(public._carta_variante(p, null)) end)
         order by p.orden, p.nombre), '[]'::jsonb)
    from public.productos p
   where p.activo and p.take_away;
$$;
revoke all on function public.web_carta() from public;
grant execute on function public.web_carta() to anon, authenticated;

-- Pedido take away: cobra con los precios y opciones de la carta (Ágora).
-- items: [{id, variante: 'simple'|'doble'|null, cant, opciones: [id de Ágora, ...]}]
create or replace function public.web_pedir(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy   date := (now() at time zone 'Europe/Madrid')::date;
  v_ahora time := (now() at time zone 'Europe/Madrid')::time;
  v_dia   date;
  v_hora  time;
  v_tel   text := public._txt(p ->> 'telefono', 30);
  v_it    jsonb;
  v_pr    public.productos;
  v_doble boolean;
  v_var   text;
  v_cant  int;
  v_c     jsonb;
  v_r     jsonb;
  v_ops   int[];
  v_sel   jsonb;
  v_n     int;
  v_usadas int;
  v_precio numeric(8,2);
  v_lineas jsonb := '[]';
  v_unid  int := 0;
  v_total numeric(8,2) := 0;
  v_pid   bigint;
begin
  if public._txt(p ->> 'web', 200) is not null then          -- campo trampa para bots
    return jsonb_build_object('ok', true);
  end if;
  begin
    v_dia  := (p ->> 'dia')::date;
    v_hora := (p ->> 'hora')::time;
  exception when others then
    raise exception 'datos inválidos' using errcode = '22023';
  end;
  if v_dia is null or v_dia < v_hoy or v_dia > v_hoy + 1 then
    raise exception 'día fuera de rango' using errcode = '22023';
  end if;
  if v_hora is null or extract(minute from v_hora)::int % 15 <> 0
     or not (v_hora between time '13:15' and time '15:30' or v_hora between time '20:15' and time '23:00') then
    raise exception 'horario sin pedidos' using errcode = '22023';
  end if;
  if v_dia = v_hoy and v_hora < v_ahora + interval '30 minutes' then
    raise exception 'horario pasado' using errcode = '22023';
  end if;
  if v_tel is null or v_tel !~ '^[0-9 +().-]{6,30}$' then
    raise exception 'teléfono inválido' using errcode = '22023';
  end if;
  if public._txt(p ->> 'nombre', 80) is null or char_length(public._txt(p ->> 'nombre', 80)) < 2 then
    raise exception 'falta el nombre' using errcode = '22023';
  end if;
  if jsonb_typeof(p -> 'items') <> 'array' or jsonb_array_length(p -> 'items') not between 1 and 60 then
    raise exception 'pedido vacío' using errcode = '22023';
  end if;

  for v_it in select * from jsonb_array_elements(p -> 'items') loop
    select * into v_pr from public.productos
      where id = left(coalesce(v_it ->> 'id', ''), 40) and activo and take_away;
    v_var := nullif(v_it ->> 'variante', '');
    begin v_cant := (v_it ->> 'cant')::int; exception when others then v_cant := null; end;
    if v_pr.id is null or v_cant is null or v_cant not between 1 and 50 then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    -- Menús: solo de lunes a viernes, para retirar entre las 12:00 y las 16:00
    if v_pr.categoria = 'menus' and not (extract(isodow from v_dia) between 1 and 5 and v_hora between time '12:00' and time '16:00') then
      raise exception 'menú fuera de horario' using errcode = '22023';
    end if;
    v_doble := v_pr.agora_id_doble is not null or v_pr.precio_doble is not null;
    if v_doble then
      if v_var is null or v_var not in ('simple', 'doble') then raise exception 'producto inválido' using errcode = '22023'; end if;
    elsif v_var is not null then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    v_c := public._carta_variante(v_pr, v_var);
    if (v_c ->> 'precio') is null then raise exception 'producto inválido' using errcode = '22023'; end if;

    -- opciones elegidas (ids de Ágora); compatibilidad con la página vieja: "salsa" por nombre
    v_ops := array(select distinct (x)::int from jsonb_array_elements_text(coalesce(v_it -> 'opciones', '[]'::jsonb)) x);
    if cardinality(v_ops) = 0 and nullif(v_it ->> 'salsa', '') is not null then
      v_ops := array(select (o ->> 'id')::int from jsonb_array_elements(v_c -> 'roles') r, jsonb_array_elements(r -> 'opciones') o
                      where lower(o ->> 'nombre') = lower(v_it ->> 'salsa') limit 1);
    end if;
    if cardinality(v_ops) > 30 then raise exception 'producto inválido' using errcode = '22023'; end if;

    -- cada grupo dentro de su mínimo y máximo; ninguna opción fuera de los grupos
    v_usadas := 0;
    for v_r in select * from jsonb_array_elements(v_c -> 'roles') loop
      select count(*) into v_n from jsonb_array_elements(v_r -> 'opciones') o where (o ->> 'id')::int = any(v_ops);
      if v_n < (v_r ->> 'min')::int or v_n > (v_r ->> 'max')::int then
        raise exception 'producto inválido' using errcode = '22023';
      end if;
    end loop;
    -- elegidas, en el orden de los grupos de Ágora (hamburguesa, patatas, bebida, quitar…)
    select coalesce(jsonb_agg(o order by ri, oi), '[]'::jsonb) into v_sel
      from (select distinct on ((o ->> 'id')::int) o, ri, oi
              from jsonb_array_elements(v_c -> 'roles') with ordinality r(r, ri),
                   jsonb_array_elements(r -> 'opciones') with ordinality x(o, oi)
             where (o ->> 'id')::int = any(v_ops)
             order by (o ->> 'id')::int, ri, oi) s;
    if jsonb_array_length(v_sel) <> cardinality(v_ops) then
      raise exception 'producto inválido' using errcode = '22023';
    end if;

    v_precio := (v_c ->> 'precio')::numeric + coalesce((select sum((o ->> 'precio')::numeric) from jsonb_array_elements(v_sel) o), 0);
    v_lineas := v_lineas || jsonb_build_object(
      'id', v_pr.id, 'nombre', v_pr.nombre,
      'extra', nullif(concat_ws(' · ', initcap(v_var),
                 (select string_agg(o ->> 'nombre', ', ' order by n) from jsonb_array_elements(v_sel) with ordinality x(o, n))), ''),
      'cant', v_cant, 'precio', v_precio,
      'agora_id', (v_c ->> 'agora_id')::int,
      'addins', (select coalesce(jsonb_agg(jsonb_build_object('id', (o ->> 'id')::int, 'nombre', o ->> 'nombre', 'precio', (o ->> 'precio')::numeric)), '[]'::jsonb)
                   from jsonb_array_elements(v_sel) o where (o ->> 'id')::int > 0));
    v_unid  := v_unid + v_cant;
    v_total := v_total + v_cant * v_precio;
  end loop;
  if v_unid > 200 then raise exception 'pedido demasiado grande' using errcode = '22023'; end if;

  if (select count(*) from public.pedidos_take where telefono = v_tel and creado > now() - interval '1 day') >= 5
     or (select count(*) from public.pedidos_take where creado > now() - interval '1 day') >= 300 then
    raise exception 'demasiados pedidos, llamanos' using errcode = '54000';
  end if;

  insert into public.pedidos_take (dia, hora, nombre, telefono, comentario, items, unidades, total)
  values (v_dia, v_hora, public._txt(p ->> 'nombre', 80), v_tel, public._txt(p ->> 'comentario', 500),
          v_lineas, v_unid, v_total)
  returning id into v_pid;
  return jsonb_build_object('ok', true, 'id', v_pid, 'total', v_total);
end;
$$;
revoke all on function public.web_pedir(jsonb) from public;
grant execute on function public.web_pedir(jsonb) to anon, authenticated;

-- Para el TPV: las líneas nuevas ya traen agora_id y addins; las viejas se resuelven como antes.
create or replace function public.agora_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
  r public.pedidos_take;
  l jsonb;
  pr public.productos;
  v_extra text; v_var text; v_salsa text; v_agora int; v_addin int; v_addins jsonb;
  v_lineas jsonb;
  v_out jsonb := '[]';
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.integraciones set ultimo_uso = now() where nombre = 'agora';
  for r in select * from public.pedidos_take
            where estado <> 'cancelado' and dia >= v_hoy
              and (agora_estado is null or (agora_estado = 'error' and agora_intentos < 5))
            order by creado limit 20 loop
    v_lineas := '[]';
    for l in select * from jsonb_array_elements(r.items) loop
      v_extra := coalesce(l ->> 'extra', '');
      if l ? 'agora_id' then
        v_agora := (l ->> 'agora_id')::int;
        v_addins := coalesce(l -> 'addins', '[]'::jsonb);
        v_salsa := null; v_addin := null;
      else
        select * into pr from public.productos where id = l ->> 'id';
        v_var   := case when lower(v_extra) in ('simple', 'doble') then lower(v_extra) end;
        v_salsa := case when v_extra ilike 'Salsa %' then substr(v_extra, 7) end;
        v_agora := case when v_var = 'doble' then pr.agora_id_doble else pr.agora_id end;
        v_addin := null;
        if v_salsa is not null and pr.agora_salsas is not null then
          select value::int into v_addin from jsonb_each_text(pr.agora_salsas) where lower(key) = lower(v_salsa) limit 1;
        end if;
        v_addins := case when v_addin is not null then jsonb_build_array(jsonb_build_object('id', v_addin, 'nombre', v_salsa, 'precio', 0)) else '[]'::jsonb end;
      end if;
      v_lineas := v_lineas || jsonb_build_object(
        'id', l ->> 'id', 'nombre', l ->> 'nombre', 'extra', nullif(v_extra, ''),
        'cant', (l ->> 'cant')::int, 'precio', (l ->> 'precio')::numeric,
        'agora_id', v_agora, 'addins', v_addins,
        'agora_salsa', v_addin, 'salsa', v_salsa);
    end loop;
    v_out := v_out || jsonb_build_object(
      'id', r.id, 'creado', r.creado, 'dia', r.dia, 'hora', to_char(r.hora, 'HH24:MI'),
      'nombre', r.nombre, 'telefono', r.telefono, 'comentario', r.comentario,
      'total', r.total, 'pagado', false, 'lineas', v_lineas, 'intentos', r.agora_intentos);
  end loop;
  return v_out;
end;
$$;
revoke all on function public.agora_pendientes(text) from public;
grant execute on function public.agora_pendientes(text) to anon, authenticated;

-- Productos de Ágora (take away) que faltaban en la web. Precio de referencia: el de Ágora,
-- que igual se toma del catálogo. Nombre, foto y descripción se completan en el admin.
insert into public.productos (id, categoria, nombre, descripcion, precio, precio_doble, agora_id, agora_id_doble, orden) values
  ('ferb',   'burgers', 'Ferb',   null, 11.50, 13.50, 3273, 3274, 70),
  ('numu',   'burgers', 'Numu',   null, 10.50, 12.50, 3280, 3281, 80),
  ('tata',   'burgers', 'Tata',   null, 10.50, 12.50, 3291, 3289, 90),
  ('tonchi', 'burgers', 'Tonchi', null, 11.50, 13.50, 3259, 3260, 100),
  ('pupi',   'burgers', 'Pupi',   null, 12.50, null,  3305, null, 110),
  ('menu',   'menus',   'Menú',   'Hamburguesa, patatas fritas y bebida', 12.90, 14.90, 3227, 3228, 10),
  ('coca-zero', 'bebidas', 'Coca-Cola Zero',   null, 2.50, null, 3188, null, 31),
  ('fanta',     'bebidas', 'Fanta naranja',    null, 2.50, null, 3189, null, 32),
  ('agua-gas',  'bebidas', 'Agua con gas',     null, 2.20, null, 3219, null, 11)
on conflict (id) do nothing;
-- "Bebidas Coca-Cola" pasa a ser la Coca-Cola común (Zero y Fanta van aparte).
update public.productos set nombre = 'Coca-Cola' where id = 'cocacola' and nombre = 'Bebidas Coca-Cola';
-- Las salsas de muzzarellitas, nuggets y aros ahora salen de Ágora.

-- ---------------------------------------------------------------
-- 19. Opciones de cada producto editables desde el admin
-- ---------------------------------------------------------------
-- productos.opciones = null → la web usa los grupos de Ágora tal cual (parte 18).
-- Si tiene algo, esos grupos reemplazan a los de Ágora para ese producto (simple y doble):
--   [{nombre, min, max, opciones: [{id, nombre?, precio?}]}]
-- id = producto de Ágora de la opción (va como addin al pedido). nombre y precio vacíos =
-- los de Ágora (el precio sigue a Ágora; si se escribe uno, manda ese).

alter table public.productos add column if not exists opciones jsonb;
alter table public.productos drop constraint if exists productos_opciones_check;
alter table public.productos add constraint productos_opciones_check
  check (opciones is null or (jsonb_typeof(opciones) = 'array' and jsonb_array_length(opciones) <= 12));

-- Nombre y precio de una opción de Ágora: primero en los grupos de esta variante,
-- después en cualquier grupo del catálogo, y si no, el producto mismo del catálogo.
create or replace function public._agora_opcion(p_id int, p_roles jsonb)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(
    (select o from jsonb_array_elements(coalesce(p_roles, '[]'::jsonb)) r, jsonb_array_elements(r -> 'opciones') o
      where (o ->> 'id')::int = p_id limit 1),
    (select o from public.agora_catalogo c, jsonb_array_elements(c.roles) r, jsonb_array_elements(r -> 'opciones') o
      where c.activo and (o ->> 'id')::int = p_id limit 1),
    (select jsonb_build_object('id', c.id, 'nombre', c.nombre, 'precio', c.precio) from public.agora_catalogo c where c.id = p_id),
    jsonb_build_object('id', p_id, 'nombre', null, 'precio', 0));
$$;
revoke all on function public._agora_opcion(int, jsonb) from public, anon, authenticated;

create or replace function public._carta_variante(pr public.productos, p_var text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_aid int := case when p_var = 'doble' then pr.agora_id_doble else pr.agora_id end;
  c public.agora_catalogo;
  v_roles jsonb := '[]';
begin
  select * into c from public.agora_catalogo where id = v_aid and activo;
  if pr.opciones is not null and jsonb_typeof(pr.opciones) = 'array' then
    -- grupos armados en el admin
    select coalesce(jsonb_agg(jsonb_build_object(
             'nombre', g.nom,
             'min', least(g.mn, jsonb_array_length(g.ops)), 'max', least(greatest(g.mx, 1), jsonb_array_length(g.ops)),
             'opciones', g.ops) order by g.gi), '[]'::jsonb)
      into v_roles
      from (select gi, coalesce(nullif(btrim(x ->> 'nombre'), ''), 'Opciones') as nom,
                   greatest(coalesce((x ->> 'min')::int, 0), 0) as mn, coalesce((x ->> 'max')::int, 1) as mx,
                   (select coalesce(jsonb_agg(jsonb_build_object(
                             'id', s.id,
                             'nombre', coalesce(nullif(btrim(s.o ->> 'nombre'), ''), public._nombre_lindo(s.a ->> 'nombre'), 'Opción ' || s.id),
                             'precio', coalesce(nullif(s.o ->> 'precio', '')::numeric, nullif(s.a ->> 'precio', '')::numeric, 0))
                           order by s.oi), '[]'::jsonb)
                      from (select o, oi, (o ->> 'id')::int as id, public._agora_opcion((o ->> 'id')::int, c.roles) as a
                              from jsonb_array_elements(coalesce(x -> 'opciones', '[]'::jsonb)) with ordinality y(o, oi)
                             where (o ->> 'id') ~ '^[0-9]{1,9}$') s) as ops
              from jsonb_array_elements(pr.opciones) with ordinality z(x, gi)) g
     where jsonb_array_length(g.ops) > 0;
  elsif c.id is not null then
    select coalesce(jsonb_agg(jsonb_build_object(
             'nombre', public._nombre_lindo(r ->> 'nombre'),
             'min', coalesce((r ->> 'min')::int, 0), 'max', greatest(coalesce((r ->> 'max')::int, 1), 1),
             'opciones', (select coalesce(jsonb_agg(jsonb_build_object(
                                 'id', (o ->> 'id')::int, 'nombre', public._nombre_lindo(o ->> 'nombre'),
                                 'precio', coalesce(nullif(o ->> 'precio', '')::numeric, 0))), '[]'::jsonb)
                            from jsonb_array_elements(r -> 'opciones') o))), '[]'::jsonb)
      into v_roles
      from jsonb_array_elements(c.roles) r
     where jsonb_array_length(coalesce(r -> 'opciones', '[]'::jsonb)) > 0;
  elsif coalesce(cardinality(pr.salsas), 0) > 0 then
    v_roles := jsonb_build_array(jsonb_build_object('nombre', 'Salsa', 'min', 1, 'max', 1,
      'opciones', (select jsonb_agg(jsonb_build_object(
                      'id', coalesce((select value::int from jsonb_each_text(coalesce(pr.agora_salsas, '{}')) where lower(key) = lower(s) limit 1), -n::int),
                      'nombre', s, 'precio', 0) order by n)
                     from unnest(pr.salsas) with ordinality as u(s, n))));
  end if;
  return jsonb_build_object(
    'v', coalesce(p_var, ''), 'agora_id', v_aid,
    'precio', coalesce(c.precio, case when p_var = 'doble' then pr.precio_doble else pr.precio end),
    'roles', v_roles);
end;
$$;
revoke all on function public._carta_variante(public.productos, text) from public, anon, authenticated;

-- ---------------------------------------------------------------
-- 20. Postres: tres Franui (Leche, Negro y Pink)
-- ---------------------------------------------------------------
-- Cada uno con su producto de Ágora: FRANUI LECHE 2053, FRANUI AMARGO 2054, FRANUI ROSADO 3368.
-- Los dos nuevos arrancan con la misma foto del Franui; se cambia en el admin.
update public.productos
   set nombre = 'Franui Leche',
       descripcion = 'Frambuesas congeladas bañadas en chocolate blanco y chocolate con leche',
       agora_id = 2053, orden = 10, actualizado = now()
 where id = 'franui';
insert into public.productos (id, categoria, nombre, descripcion, precio, agora_id, foto_url, take_away, terraza, activo, orden)
select v.id, 'postres', v.nombre, v.descripcion, 5.50, v.agora_id, f.foto_url, true, true, true, v.orden
  from (values
    ('franui-negro', 'Franui Negro', 'Frambuesas congeladas bañadas en chocolate blanco y chocolate negro', 2054, 20),
    ('franui-pink',  'Franui Pink',  'Frambuesas frescas bañadas en chocolate blanco y chocolate de frambuesa', 3368, 30)
  ) as v(id, nombre, descripcion, agora_id, orden)
  left join public.productos f on f.id = 'franui'
on conflict (id) do nothing;

-- ---------------------------------------------------------------
-- 21. Pedidos desde la mesa de la terraza (terrysburgers.com/terraza/?m=5&c=código)
-- ---------------------------------------------------------------
-- Cada mesa tiene un QR con su número y un código (así nadie pide a una mesa desde su casa
-- adivinando el número). Los productos son los que tienen la tilde Terraza. El pedido se
-- guarda en pedidos_take con mesa = número (sin día/hora elegidos ni teléfono) y el TPV lo
-- carga en Ágora en la mesa del centro TERRAZA (Type = Table). Se paga al final, al camarero.

create table if not exists public.terraza_mesas (
  numero     int primary key check (numero between 1 and 99),
  nombre     text not null,                     -- como se ve en la página: 'Mesa 5'
  agora_mesa text not null,                     -- mesa en Ágora (centro TERRAZA): 'MESA 5'
  codigo     text not null default substr(md5(random()::text || clock_timestamp()::text), 1, 10),
  activa     boolean not null default true
);
alter table public.terraza_mesas enable row level security;
revoke all on public.terraza_mesas from anon, authenticated;
grant select, insert, update, delete on public.terraza_mesas to authenticated;
drop policy if exists terraza_mesas_admin on public.terraza_mesas;
create policy terraza_mesas_admin on public.terraza_mesas for all to authenticated
  using (public.es_admin()) with check (public.es_admin());
insert into public.terraza_mesas (numero, nombre, agora_mesa)
select n, 'Mesa ' || n, 'MESA ' || n from generate_series(1, 10) n
on conflict (numero) do nothing;

alter table public.pedidos_take add column if not exists mesa int;
alter table public.pedidos_take alter column telefono drop not null;   -- los de mesa no llevan teléfono

-- En la terraza se usan los productos de LOCAL de Ágora (sin «TAKE AWAY»): su precio, sus opciones
-- y su código en el pedido. Si un producto no tiene código de local, usa el de take away.
alter table public.productos add column if not exists agora_id_local int;
alter table public.productos add column if not exists agora_id_doble_local int;
-- Se completan solos por nombre: «TERRY DOBLE TAKE AWAY» → «TERRY DOBLE»; bebidas 330ML → 350ML/300ML.
with c as (
  select p.id, ta.nombre as ta, ta2.nombre as ta2
    from public.productos p
    left join public.agora_catalogo ta  on ta.id = p.agora_id
    left join public.agora_catalogo ta2 on ta2.id = p.agora_id_doble
), cand as (
  select c.id,
    (select l.id from public.agora_catalogo l, unnest(array[
        regexp_replace(c.ta, '\s+TAKE\s+AWAY\s*$', '', 'i'),
        replace(regexp_replace(c.ta, '\s+TAKE\s+AWAY\s*$', '', 'i'), '330ML', '350ML'),
        replace(regexp_replace(c.ta, '\s+TAKE\s+AWAY\s*$', '', 'i'), '330ML', '300ML')]) with ordinality as n(nom, k)
      where l.activo and c.ta ~* 'TAKE\s+AWAY\s*$' and upper(l.nombre) = upper(n.nom) order by n.k limit 1) as loc,
    (select l.id from public.agora_catalogo l
      where l.activo and c.ta2 ~* 'TAKE\s+AWAY\s*$' and upper(l.nombre) = upper(regexp_replace(c.ta2, '\s+TAKE\s+AWAY\s*$', '', 'i')) limit 1) as loc2
    from c
)
update public.productos p
   set agora_id_local = coalesce(p.agora_id_local, cand.loc),
       agora_id_doble_local = coalesce(p.agora_id_doble_local, cand.loc2)
  from cand where cand.id = p.id and (cand.loc is not null or cand.loc2 is not null);

create or replace function public._carta_variante(pr public.productos, p_var text, p_terraza boolean)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if p_terraza then
    pr.agora_id := coalesce(pr.agora_id_local, pr.agora_id);
    pr.agora_id_doble := coalesce(pr.agora_id_doble_local, pr.agora_id_doble);
  end if;
  return public._carta_variante(pr, p_var);
end;
$$;
revoke all on function public._carta_variante(public.productos, text, boolean) from public, anon, authenticated;

-- Carta: la de take away (web_carta) y la de terraza salen de la misma función.
create or replace function public._web_carta(p_terraza boolean)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', p.id, 'categoria', p.categoria, 'nombre', p.nombre, 'descripcion', p.descripcion,
           'foto_url', p.foto_url,
           'variantes', case when p.agora_id_doble is not null or p.precio_doble is not null
                             then jsonb_build_array(public._carta_variante(p, 'simple', p_terraza), public._carta_variante(p, 'doble', p_terraza))
                             else jsonb_build_array(public._carta_variante(p, null, p_terraza)) end)
         order by p.orden, p.nombre), '[]'::jsonb)
    from public.productos p
   where p.activo and (case when p_terraza then p.terraza else p.take_away end);
$$;
revoke all on function public._web_carta(boolean) from public, anon, authenticated;

create or replace function public.web_carta()
returns jsonb language sql stable security definer set search_path = public
as $$ select public._web_carta(false); $$;
revoke all on function public.web_carta() from public;
grant execute on function public.web_carta() to anon, authenticated;

create or replace function public.web_carta_terraza()
returns jsonb language sql stable security definer set search_path = public
as $$ select public._web_carta(true); $$;
revoke all on function public.web_carta_terraza() from public;
grant execute on function public.web_carta_terraza() to anon, authenticated;

-- Valida y cobra los productos de un pedido (igual que web_pedir) → {lineas, unidades, total}
create or replace function public._pedido_lineas(p_items jsonb, p_terraza boolean, p_dia date, p_hora time)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_it jsonb; v_pr public.productos; v_doble boolean; v_var text; v_cant int; v_c jsonb; v_r jsonb;
  v_ops int[]; v_sel jsonb; v_n int; v_precio numeric(8,2);
  v_lineas jsonb := '[]'; v_unid int := 0; v_total numeric(8,2) := 0;
begin
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 60 then
    raise exception 'pedido vacío' using errcode = '22023';
  end if;
  for v_it in select * from jsonb_array_elements(p_items) loop
    select * into v_pr from public.productos
      where id = left(coalesce(v_it ->> 'id', ''), 40) and activo
        and (case when p_terraza then terraza else take_away end);
    v_var := nullif(v_it ->> 'variante', '');
    begin v_cant := (v_it ->> 'cant')::int; exception when others then v_cant := null; end;
    if v_pr.id is null or v_cant is null or v_cant not between 1 and 50 then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    if v_pr.categoria = 'menus' and not (extract(isodow from p_dia) between 1 and 5 and p_hora between time '12:00' and time '16:00') then
      raise exception 'menú fuera de horario' using errcode = '22023';
    end if;
    v_doble := v_pr.agora_id_doble is not null or v_pr.precio_doble is not null;
    if v_doble then
      if v_var is null or v_var not in ('simple', 'doble') then raise exception 'producto inválido' using errcode = '22023'; end if;
    elsif v_var is not null then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    v_c := public._carta_variante(v_pr, v_var, p_terraza);
    if (v_c ->> 'precio') is null then raise exception 'producto inválido' using errcode = '22023'; end if;
    v_ops := array(select distinct (x)::int from jsonb_array_elements_text(coalesce(v_it -> 'opciones', '[]'::jsonb)) x);
    if cardinality(v_ops) > 30 then raise exception 'producto inválido' using errcode = '22023'; end if;
    for v_r in select * from jsonb_array_elements(v_c -> 'roles') loop
      select count(*) into v_n from jsonb_array_elements(v_r -> 'opciones') o where (o ->> 'id')::int = any(v_ops);
      if v_n < (v_r ->> 'min')::int or v_n > (v_r ->> 'max')::int then
        raise exception 'producto inválido' using errcode = '22023';
      end if;
    end loop;
    select coalesce(jsonb_agg(o order by ri, oi), '[]'::jsonb) into v_sel
      from (select distinct on ((o ->> 'id')::int) o, ri, oi
              from jsonb_array_elements(v_c -> 'roles') with ordinality r(r, ri),
                   jsonb_array_elements(r -> 'opciones') with ordinality x(o, oi)
             where (o ->> 'id')::int = any(v_ops)
             order by (o ->> 'id')::int, ri, oi) s;
    if jsonb_array_length(v_sel) <> cardinality(v_ops) then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    v_precio := (v_c ->> 'precio')::numeric + coalesce((select sum((o ->> 'precio')::numeric) from jsonb_array_elements(v_sel) o), 0);
    v_lineas := v_lineas || jsonb_build_object(
      'id', v_pr.id, 'nombre', v_pr.nombre,
      'extra', nullif(concat_ws(' · ', initcap(v_var),
                 (select string_agg(o ->> 'nombre', ', ' order by n) from jsonb_array_elements(v_sel) with ordinality x(o, n))), ''),
      'cant', v_cant, 'precio', v_precio,
      'agora_id', (v_c ->> 'agora_id')::int,
      'addins', (select coalesce(jsonb_agg(jsonb_build_object('id', (o ->> 'id')::int, 'nombre', o ->> 'nombre', 'precio', (o ->> 'precio')::numeric)), '[]'::jsonb)
                   from jsonb_array_elements(v_sel) o where (o ->> 'id')::int > 0));
    v_unid  := v_unid + v_cant;
    v_total := v_total + v_cant * v_precio;
  end loop;
  if v_unid > 200 then raise exception 'pedido demasiado grande' using errcode = '22023'; end if;
  return jsonb_build_object('lineas', v_lineas, 'unidades', v_unid, 'total', v_total);
end;
$$;
revoke all on function public._pedido_lineas(jsonb, boolean, date, time) from public, anon, authenticated;

-- Para la página de la mesa: ¿el QR es válido? → {mesa, nombre}
create or replace function public.web_mesa(p_mesa int, p_codigo text)
returns jsonb language sql stable security definer set search_path = public
as $$
  select jsonb_build_object('mesa', numero, 'nombre', nombre)
    from public.terraza_mesas where numero = p_mesa and codigo = p_codigo and activa;
$$;
revoke all on function public.web_mesa(int, text) from public;
grant execute on function public.web_mesa(int, text) to anon, authenticated;

-- Pedido desde la mesa: {mesa, codigo, nombre?, comentario?, items, web}
create or replace function public.web_pedir_mesa(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_dia  date := (now() at time zone 'Europe/Madrid')::date;
  v_hora time := date_trunc('minute', (now() at time zone 'Europe/Madrid')::time);
  v_m    public.terraza_mesas;
  v_l    jsonb;
  v_pid  bigint;
begin
  if public._txt(p ->> 'web', 200) is not null then return jsonb_build_object('ok', true); end if;   -- trampa para bots
  begin
    select * into v_m from public.terraza_mesas
     where numero = (p ->> 'mesa')::int and codigo = coalesce(p ->> 'codigo', '') and activa;
  exception when others then v_m := null; end;
  if v_m.numero is null then raise exception 'mesa inválida' using errcode = '22023'; end if;
  -- solo con el local abierto (mediodía y noche)
  if not (v_hora between time '12:00' and time '16:30' or v_hora >= time '19:00') then
    raise exception 'terraza cerrada' using errcode = '22023';
  end if;
  if (select count(*) from public.pedidos_take where mesa = v_m.numero and creado > now() - interval '3 hours') >= 15
     or (select count(*) from public.pedidos_take where creado > now() - interval '1 day') >= 300 then
    raise exception 'demasiados pedidos, llamá al camarero' using errcode = '54000';
  end if;
  v_l := public._pedido_lineas(p -> 'items', true, v_dia, v_hora);
  insert into public.pedidos_take (dia, hora, nombre, telefono, comentario, items, unidades, total, mesa)
  values (v_dia, v_hora, coalesce(case when char_length(public._txt(p ->> 'nombre', 80)) >= 2 then public._txt(p ->> 'nombre', 80) end, v_m.nombre), null,
          public._txt(p ->> 'comentario', 500), v_l -> 'lineas', (v_l ->> 'unidades')::int, (v_l ->> 'total')::numeric, v_m.numero)
  returning id into v_pid;
  return jsonb_build_object('ok', true, 'id', v_pid, 'total', (v_l ->> 'total')::numeric, 'mesa', v_m.nombre);
end;
$$;
revoke all on function public.web_pedir_mesa(jsonb) from public;
grant execute on function public.web_pedir_mesa(jsonb) to anon, authenticated;

-- El TPV recibe la mesa: los pedidos con mesa van a Ágora como Type = Table en esa mesa de TERRAZA.
create or replace function public.agora_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
  r public.pedidos_take;
  l jsonb;
  pr public.productos;
  v_extra text; v_var text; v_salsa text; v_agora int; v_addin int; v_addins jsonb;
  v_lineas jsonb;
  v_out jsonb := '[]';
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.integraciones set ultimo_uso = now() where nombre = 'agora';
  for r in select * from public.pedidos_take
            where estado <> 'cancelado' and dia >= v_hoy
              and (agora_estado is null or (agora_estado = 'error' and agora_intentos < 5))
            order by creado limit 20 loop
    v_lineas := '[]';
    for l in select * from jsonb_array_elements(r.items) loop
      v_extra := coalesce(l ->> 'extra', '');
      if l ? 'agora_id' then
        v_agora := (l ->> 'agora_id')::int;
        v_addins := coalesce(l -> 'addins', '[]'::jsonb);
        v_salsa := null; v_addin := null;
      else
        select * into pr from public.productos where id = l ->> 'id';
        v_var   := case when lower(v_extra) in ('simple', 'doble') then lower(v_extra) end;
        v_salsa := case when v_extra ilike 'Salsa %' then substr(v_extra, 7) end;
        v_agora := case when v_var = 'doble' then pr.agora_id_doble else pr.agora_id end;
        v_addin := null;
        if v_salsa is not null and pr.agora_salsas is not null then
          select value::int into v_addin from jsonb_each_text(pr.agora_salsas) where lower(key) = lower(v_salsa) limit 1;
        end if;
        v_addins := case when v_addin is not null then jsonb_build_array(jsonb_build_object('id', v_addin, 'nombre', v_salsa, 'precio', 0)) else '[]'::jsonb end;
      end if;
      v_lineas := v_lineas || jsonb_build_object(
        'id', l ->> 'id', 'nombre', l ->> 'nombre', 'extra', nullif(v_extra, ''),
        'cant', (l ->> 'cant')::int, 'precio', (l ->> 'precio')::numeric,
        'agora_id', v_agora, 'addins', v_addins,
        'agora_salsa', v_addin, 'salsa', v_salsa);
    end loop;
    v_out := v_out || jsonb_build_object(
      'id', r.id, 'creado', r.creado, 'dia', r.dia, 'hora', to_char(r.hora, 'HH24:MI'),
      'nombre', r.nombre, 'telefono', r.telefono, 'comentario', r.comentario,
      'total', r.total, 'pagado', false, 'lineas', v_lineas, 'intentos', r.agora_intentos,
      'mesa', r.mesa, 'agora_mesa', (select m.agora_mesa from public.terraza_mesas m where m.numero = r.mesa));
  end loop;
  return v_out;
end;
$$;
revoke all on function public.agora_pendientes(text) from public;
grant execute on function public.agora_pendientes(text) to anon, authenticated;

-- Aviso al celular: el TPV pone «Mesa 5» en vez de la hora de retiro.
create or replace function public.tpv_avisos_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  a public.web_avisos;
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  select * into a from public.web_avisos where id = 1;
  if a.ntfy_tema is null or not coalesce(a.pedidos, true) then
    return jsonb_build_object('tema', null, 'avisos', '[]'::jsonb);
  end if;
  -- Datos sueltos: el texto lo arma el TPV (sin nombre ni teléfono del cliente).
  return jsonb_build_object('tema', a.ntfy_tema, 'avisos', coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', p.id, 'dia', to_char(p.dia, 'DD/MM'), 'hora', to_char(p.hora, 'HH24:MI'),
      'cuando', case when p.dia = v_hoy then 'hoy' when p.dia = v_hoy + 1 then 'manana' else 'otro' end,
      'unidades', p.unidades, 'total', p.total, 'comentario', p.comentario is not null, 'mesa', p.mesa,
      'items', (select coalesce(jsonb_agg(jsonb_build_object('cant', i ->> 'cant', 'nombre', i ->> 'nombre', 'extra', i ->> 'extra')), '[]'::jsonb)
                  from jsonb_array_elements(p.items) i)) order by p.creado)
    from public.pedidos_take p
    where p.avisado is null and p.estado <> 'cancelado' and p.creado > now() - interval '6 hours'), '[]'::jsonb));
end;
$$;
revoke all on function public.tpv_avisos_pendientes(text) from public;
grant execute on function public.tpv_avisos_pendientes(text) to anon, authenticated;

-- ---------------------------------------------------------------
-- 22. Foto aparte para local / terraza
-- ---------------------------------------------------------------
-- foto_url sigue siendo la de take away (terrysburgers.com/pedido/). foto_terraza_url es la del
-- producto servido en el local; la usa la página de la terraza (si no hay, usa la de take away).
alter table public.productos add column if not exists foto_terraza_url text;

create or replace function public._web_carta(p_terraza boolean)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', p.id, 'categoria', p.categoria, 'nombre', p.nombre, 'descripcion', p.descripcion,
           'foto_url', case when p_terraza then coalesce(p.foto_terraza_url, p.foto_url) else p.foto_url end,
           'variantes', case when p.agora_id_doble is not null or p.precio_doble is not null
                             then jsonb_build_array(public._carta_variante(p, 'simple', p_terraza), public._carta_variante(p, 'doble', p_terraza))
                             else jsonb_build_array(public._carta_variante(p, null, p_terraza)) end)
         order by p.orden, p.nombre), '[]'::jsonb)
    from public.productos p
   where p.activo and (case when p_terraza then p.terraza else p.take_away end);
$$;
revoke all on function public._web_carta(boolean) from public, anon, authenticated;

-- ---------------------------------------------------------------
-- 23. Productos solo de terraza y foto de local como respaldo
-- ---------------------------------------------------------------
-- · Si un producto no tiene foto de take away, la página de take away usa la de local.
-- · En la terraza, un producto es «simple / doble» también si solo tiene código doble de local.
create or replace function public._web_carta(p_terraza boolean)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', p.id, 'categoria', p.categoria, 'nombre', p.nombre, 'descripcion', p.descripcion,
           'foto_url', case when p_terraza then coalesce(p.foto_terraza_url, p.foto_url) else coalesce(p.foto_url, p.foto_terraza_url) end,
           'variantes', case when p.agora_id_doble is not null or p.precio_doble is not null
                               or (p_terraza and p.agora_id_doble_local is not null)
                             then jsonb_build_array(public._carta_variante(p, 'simple', p_terraza), public._carta_variante(p, 'doble', p_terraza))
                             else jsonb_build_array(public._carta_variante(p, null, p_terraza)) end)
         order by p.orden, p.nombre), '[]'::jsonb)
    from public.productos p
   where p.activo and (case when p_terraza then p.terraza else p.take_away end);
$$;
revoke all on function public._web_carta(boolean) from public, anon, authenticated;

-- Mismo criterio de simple / doble al cobrar el pedido.
create or replace function public._pedido_lineas(p_items jsonb, p_terraza boolean, p_dia date, p_hora time)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_it jsonb; v_pr public.productos; v_doble boolean; v_var text; v_cant int; v_c jsonb; v_r jsonb;
  v_ops int[]; v_sel jsonb; v_n int; v_precio numeric(8,2);
  v_lineas jsonb := '[]'; v_unid int := 0; v_total numeric(8,2) := 0;
begin
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 60 then
    raise exception 'pedido vacío' using errcode = '22023';
  end if;
  for v_it in select * from jsonb_array_elements(p_items) loop
    select * into v_pr from public.productos
      where id = left(coalesce(v_it ->> 'id', ''), 40) and activo
        and (case when p_terraza then terraza else take_away end);
    v_var := nullif(v_it ->> 'variante', '');
    begin v_cant := (v_it ->> 'cant')::int; exception when others then v_cant := null; end;
    if v_pr.id is null or v_cant is null or v_cant not between 1 and 50 then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    if v_pr.categoria = 'menus' and not (extract(isodow from p_dia) between 1 and 5 and p_hora between time '12:00' and time '16:00') then
      raise exception 'menú fuera de horario' using errcode = '22023';
    end if;
    v_doble := v_pr.agora_id_doble is not null or v_pr.precio_doble is not null
               or (p_terraza and v_pr.agora_id_doble_local is not null);
    if v_doble then
      if v_var is null or v_var not in ('simple', 'doble') then raise exception 'producto inválido' using errcode = '22023'; end if;
    elsif v_var is not null then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    v_c := public._carta_variante(v_pr, v_var, p_terraza);
    if (v_c ->> 'precio') is null then raise exception 'producto inválido' using errcode = '22023'; end if;
    v_ops := array(select distinct (x)::int from jsonb_array_elements_text(coalesce(v_it -> 'opciones', '[]'::jsonb)) x);
    if cardinality(v_ops) > 30 then raise exception 'producto inválido' using errcode = '22023'; end if;
    for v_r in select * from jsonb_array_elements(v_c -> 'roles') loop
      select count(*) into v_n from jsonb_array_elements(v_r -> 'opciones') o where (o ->> 'id')::int = any(v_ops);
      if v_n < (v_r ->> 'min')::int or v_n > (v_r ->> 'max')::int then
        raise exception 'producto inválido' using errcode = '22023';
      end if;
    end loop;
    select coalesce(jsonb_agg(o order by ri, oi), '[]'::jsonb) into v_sel
      from (select distinct on ((o ->> 'id')::int) o, ri, oi
              from jsonb_array_elements(v_c -> 'roles') with ordinality r(r, ri),
                   jsonb_array_elements(r -> 'opciones') with ordinality x(o, oi)
             where (o ->> 'id')::int = any(v_ops)
             order by (o ->> 'id')::int, ri, oi) s;
    if jsonb_array_length(v_sel) <> cardinality(v_ops) then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    v_precio := (v_c ->> 'precio')::numeric + coalesce((select sum((o ->> 'precio')::numeric) from jsonb_array_elements(v_sel) o), 0);
    v_lineas := v_lineas || jsonb_build_object(
      'id', v_pr.id, 'nombre', v_pr.nombre,
      'extra', nullif(concat_ws(' · ', initcap(v_var),
                 (select string_agg(o ->> 'nombre', ', ' order by n) from jsonb_array_elements(v_sel) with ordinality x(o, n))), ''),
      'cant', v_cant, 'precio', v_precio,
      'agora_id', (v_c ->> 'agora_id')::int,
      'addins', (select coalesce(jsonb_agg(jsonb_build_object('id', (o ->> 'id')::int, 'nombre', o ->> 'nombre', 'precio', (o ->> 'precio')::numeric)), '[]'::jsonb)
                   from jsonb_array_elements(v_sel) o where (o ->> 'id')::int > 0));
    v_unid  := v_unid + v_cant;
    v_total := v_total + v_cant * v_precio;
  end loop;
  if v_unid > 200 then raise exception 'pedido demasiado grande' using errcode = '22023'; end if;
  return jsonb_build_object('lineas', v_lineas, 'unidades', v_unid, 'total', v_total);
end;
$$;
revoke all on function public._pedido_lineas(jsonb, boolean, date, time) from public, anon, authenticated;

-- ---------------------------------------------------------------
-- 24. Pedidos en el local (página de camareros: admin.terrysburgers.com/pos/)
-- ---------------------------------------------------------------
-- · Cada camarero entra con su PIN (se cargan en el admin: Pedidos → Camareros).
-- · El TPV sube la carta de cada centro de venta tal como la muestra el iPad de Ágora
--   (categorías y productos de LOCAL, TERRAZA, TAKE AWAY…) y, cada pocos segundos, las mesas
--   abiertas con lo que tienen cargado (lo lee de la base de Ágora).
-- · El pedido se guarda en pedidos_take con el centro y la mesa de Ágora; el TPV lo carga como
--   pedido de mesa y Ágora lo suma a la cuenta abierta de esa mesa (o la abre).

create table if not exists public.pos_camareros (
  id       int generated always as identity primary key,
  nombre   text not null check (char_length(nombre) between 2 and 40),
  pin_hash text not null,
  activo   boolean not null default true,
  creado   timestamptz not null default now()
);
create unique index if not exists pos_camareros_pin on public.pos_camareros (pin_hash) where activo;
alter table public.pos_camareros enable row level security;
revoke all on public.pos_camareros from anon, authenticated;
grant select (id, nombre, activo, creado) on public.pos_camareros to authenticated;
drop policy if exists pos_camareros_admin on public.pos_camareros;
create policy pos_camareros_admin on public.pos_camareros for select to authenticated using (public.es_admin());

create table if not exists public.pos_sesiones (
  token_hash  text primary key,
  camarero_id int not null references public.pos_camareros (id) on delete cascade,
  vence       timestamptz not null
);
alter table public.pos_sesiones enable row level security;
revoke all on public.pos_sesiones from anon, authenticated;

create table if not exists public.pos_intentos (creado timestamptz not null default now());
alter table public.pos_intentos enable row level security;
revoke all on public.pos_intentos from anon, authenticated;

-- Lo que sube el TPV: carta por centro y mesas abiertas (una sola fila).
create table if not exists public.pos_estado (
  id                 int primary key default 1 check (id = 1),
  carta              jsonb not null default '{"centros": []}',
  carta_actualizada  timestamptz,
  mesas              jsonb not null default '[]',
  mesas_actualizadas timestamptz
);
insert into public.pos_estado (id) values (1) on conflict (id) do nothing;
alter table public.pos_estado enable row level security;
revoke all on public.pos_estado from anon, authenticated;

alter table public.pedidos_take add column if not exists agora_centro int;
alter table public.pedidos_take add column if not exists agora_ubicacion text;
alter table public.pedidos_take add column if not exists camarero text;

create or replace function public._pos_pin_hash(p_pin text)
returns text
language sql
immutable
set search_path = public
as $$ select encode(extensions.digest('terrys-pos:' || coalesce(p_pin, ''), 'sha256'), 'hex'); $$;
revoke all on function public._pos_pin_hash(text) from public, anon, authenticated;

-- Admin: alta / cambio de nombre, PIN o activo. Devuelve el id.
create or replace function public.pos_camarero_guardar(p_id int, p_nombre text, p_pin text, p_activo boolean default true)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare v_nombre text := btrim(coalesce(p_nombre, '')); v_hash text; v_id int;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  if char_length(v_nombre) not between 2 and 40 then raise exception 'Poné un nombre (2 a 40 letras)' using errcode = '22023'; end if;
  if nullif(p_pin, '') is not null then
    if p_pin !~ '^[0-9]{4,6}$' then raise exception 'El PIN tiene que ser de 4 a 6 números' using errcode = '22023'; end if;
    v_hash := public._pos_pin_hash(p_pin);
    if exists (select 1 from public.pos_camareros where pin_hash = v_hash and activo and id is distinct from p_id) then
      raise exception 'Ese PIN ya lo usa otro camarero' using errcode = '22023';
    end if;
  end if;
  if p_id is null then
    if v_hash is null then raise exception 'Falta el PIN' using errcode = '22023'; end if;
    insert into public.pos_camareros (nombre, pin_hash, activo) values (v_nombre, v_hash, coalesce(p_activo, true)) returning id into v_id;
  else
    if coalesce(p_activo, true) and v_hash is null and exists (
         select 1 from public.pos_camareros a, public.pos_camareros b
          where a.id = p_id and b.id <> a.id and b.activo and b.pin_hash = a.pin_hash) then
      raise exception 'Ese PIN ya lo usa otro camarero' using errcode = '22023';
    end if;
    update public.pos_camareros set nombre = v_nombre, activo = coalesce(p_activo, true), pin_hash = coalesce(v_hash, pin_hash)
     where id = p_id returning id into v_id;
    if v_id is null then raise exception 'No existe ese camarero' using errcode = '22023'; end if;
    -- PIN nuevo o desactivado: se cierran sus sesiones abiertas
    if v_hash is not null or not coalesce(p_activo, true) then delete from public.pos_sesiones where camarero_id = v_id; end if;
  end if;
  return v_id;
end;
$$;
revoke all on function public.pos_camarero_guardar(int, text, text, boolean) from public;
grant execute on function public.pos_camarero_guardar(int, text, text, boolean) to authenticated;

create or replace function public.pos_camarero_borrar(p_id int)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  delete from public.pos_camareros where id = p_id;
end;
$$;
revoke all on function public.pos_camarero_borrar(int) from public;
grant execute on function public.pos_camarero_borrar(int) to authenticated;

-- Entrar con el PIN → token de sesión (14 h). Máximo 20 PIN equivocados cada 15 minutos.
create or replace function public.pos_entrar(p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare c public.pos_camareros; v_tok text;
begin
  delete from public.pos_intentos where creado < now() - interval '15 minutes';
  if (select count(*) from public.pos_intentos) >= 20 then
    return jsonb_build_object('ok', false, 'error', 'Demasiados intentos. Esperá unos minutos.');
  end if;
  select * into c from public.pos_camareros where activo and pin_hash = public._pos_pin_hash(left(coalesce(p_pin, ''), 10));
  if c.id is null then
    insert into public.pos_intentos default values;
    return jsonb_build_object('ok', false, 'error', 'PIN incorrecto');
  end if;
  delete from public.pos_sesiones where vence < now();
  v_tok := encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.pos_sesiones (token_hash, camarero_id, vence)
  values (encode(extensions.digest(v_tok, 'sha256'), 'hex'), c.id, now() + interval '14 hours');
  return jsonb_build_object('ok', true, 'token', v_tok, 'nombre', c.nombre);
end;
$$;
revoke all on function public.pos_entrar(text) from public;
grant execute on function public.pos_entrar(text) to anon, authenticated;

create or replace function public._pos_sesion(p_token text)
returns public.pos_camareros
language plpgsql
stable
security definer
set search_path = public
as $$
declare c public.pos_camareros;
begin
  select k.* into c from public.pos_sesiones s join public.pos_camareros k on k.id = s.camarero_id
   where s.token_hash = encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex') and s.vence > now() and k.activo;
  if c.id is null then raise exception 'sesión vencida' using errcode = '28000'; end if;
  return c;
end;
$$;
revoke all on function public._pos_sesion(text) from public, anon, authenticated;

create or replace function public.pos_salir(p_token text)
returns void
language sql
security definer
set search_path = public
as $$ delete from public.pos_sesiones where token_hash = encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex'); $$;
revoke all on function public.pos_salir(text) from public;
grant execute on function public.pos_salir(text) to anon, authenticated;

-- Carta de cada centro + datos de los productos (precio y opciones de Ágora).
create or replace function public.pos_datos(p_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare c public.pos_camareros; e public.pos_estado;
begin
  c := public._pos_sesion(p_token);
  select * into e from public.pos_estado where id = 1;
  return jsonb_build_object(
    'camarero', c.nombre,
    'centros', coalesce(e.carta -> 'centros', '[]'::jsonb),
    'carta_actualizada', e.carta_actualizada,
    'productos', coalesce((
      select jsonb_object_agg(a.id::text, jsonb_build_object('nombre', a.nombre, 'precio', a.precio, 'roles', a.roles))
        from public.agora_catalogo a
       where a.activo and a.id in (
         select (pid)::int
           from jsonb_array_elements(coalesce(e.carta -> 'centros', '[]'::jsonb)) ce,
                jsonb_array_elements(ce -> 'categorias') ca,
                jsonb_array_elements_text(ca -> 'productos') pid)), '{}'::jsonb));
end;
$$;
revoke all on function public.pos_datos(text) from public;
grant execute on function public.pos_datos(text) to anon, authenticated;

-- Mesas abiertas en Ágora + pedidos de la página que todavía no entraron (o dieron error).
create or replace function public.pos_mesas(p_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare c public.pos_camareros; e public.pos_estado;
begin
  c := public._pos_sesion(p_token);
  select * into e from public.pos_estado where id = 1;
  return jsonb_build_object(
    'mesas', e.mesas, 'actualizadas', e.mesas_actualizadas, 'ahora', now(),
    'pedidos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'centro', p.agora_centro, 'mesa', p.agora_ubicacion, 'camarero', p.camarero,
               'creado', p.creado, 'estado', coalesce(p.agora_estado, 'pendiente'), 'error', p.agora_error,
               'items', (select coalesce(jsonb_agg(jsonb_build_object('nombre', i ->> 'nombre', 'extra', i ->> 'extra', 'cant', i ->> 'cant', 'nota', i ->> 'nota')), '[]'::jsonb)
                           from jsonb_array_elements(p.items) i)) order by p.id)
        from public.pedidos_take p
       where p.agora_centro is not null and p.estado <> 'cancelado' and p.creado > now() - interval '2 hours'
         and (p.agora_estado is null or p.agora_estado = 'error'
              or (p.agora_estado = 'enviado' and p.agora_enviado > coalesce(e.mesas_actualizadas, now()) - interval '10 seconds'))), '[]'::jsonb));
end;
$$;
revoke all on function public.pos_mesas(text) from public;
grant execute on function public.pos_mesas(text) to anon, authenticated;

-- Cargar un pedido en una mesa. p = {centro, mesa, items: [{id, cant, opciones: [ids], nota}], comentario}
create or replace function public.pos_pedir(p_token text, p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  c public.pos_camareros; e public.pos_estado; v_centro jsonb; v_cid int; v_mesa text;
  v_it jsonb; v_cat public.agora_catalogo; v_cant int; v_ops int[]; v_r jsonb; v_n int; v_sel jsonb; v_precio numeric(8,2);
  v_lineas jsonb := '[]'; v_unid int := 0; v_total numeric(8,2) := 0; v_pid bigint;
begin
  c := public._pos_sesion(p_token);
  select * into e from public.pos_estado where id = 1;
  begin v_cid := (p ->> 'centro')::int; exception when others then v_cid := null; end;
  select x into v_centro from jsonb_array_elements(e.carta -> 'centros') x where (x ->> 'id')::int = v_cid;
  v_mesa := p ->> 'mesa';
  if v_centro is null or v_mesa is null or not (v_centro -> 'mesas') ? v_mesa then
    raise exception 'mesa inválida' using errcode = '22023';
  end if;
  if jsonb_typeof(p -> 'items') <> 'array' or jsonb_array_length(p -> 'items') not between 1 and 60 then
    raise exception 'pedido vacío' using errcode = '22023';
  end if;
  if (select count(*) from public.pedidos_take where agora_centro is not null and creado > now() - interval '1 hour') >= 200 then
    raise exception 'demasiados pedidos' using errcode = '54000';
  end if;
  for v_it in select * from jsonb_array_elements(p -> 'items') loop
    v_cat := null;
    select a.* into v_cat from public.agora_catalogo a
     where a.activo and a.id = (case when (v_it ->> 'id') ~ '^[0-9]{1,9}$' then (v_it ->> 'id')::int end)
       and exists (select 1 from jsonb_array_elements(v_centro -> 'categorias') ca, jsonb_array_elements_text(ca -> 'productos') pid
                    where pid::int = a.id);
    begin v_cant := (v_it ->> 'cant')::int; exception when others then v_cant := null; end;
    if v_cat.id is null or v_cat.precio is null or v_cant is null or v_cant not between 1 and 50 then
      raise exception 'producto inválido' using errcode = '22023';
    end if;
    begin
      v_ops := array(select (x)::int from jsonb_array_elements_text(coalesce(v_it -> 'opciones', '[]'::jsonb)) x);
    exception when others then raise exception 'producto inválido' using errcode = '22023'; end;
    if cardinality(v_ops) > 30 then raise exception 'producto inválido' using errcode = '22023'; end if;
    -- (una opción puede ir repetida: 2 × extra medallón)
    for v_r in select * from jsonb_array_elements(v_cat.roles) loop
      select count(*) into v_n from unnest(v_ops) u(id)
       where u.id in (select (o ->> 'id')::int from jsonb_array_elements(v_r -> 'opciones') o);
      if v_n < coalesce((v_r ->> 'min')::int, 0) or (coalesce((v_r ->> 'max')::int, 0) > 0 and v_n > (v_r ->> 'max')::int) then
        raise exception 'Revisá las opciones de %', v_cat.nombre using errcode = '22023';
      end if;
    end loop;
    select coalesce(jsonb_agg(m.o order by u.n), '[]'::jsonb) into v_sel
      from unnest(v_ops) with ordinality u(id, n)
      cross join lateral (
        select o from jsonb_array_elements(v_cat.roles) with ordinality r(r, ri),
                      jsonb_array_elements(r -> 'opciones') with ordinality x(o, oi)
         where (o ->> 'id')::int = u.id order by ri, oi limit 1) m;
    if jsonb_array_length(v_sel) <> cardinality(v_ops) then raise exception 'producto inválido' using errcode = '22023'; end if;
    v_precio := v_cat.precio + coalesce((select sum(coalesce((o ->> 'precio')::numeric, 0)) from jsonb_array_elements(v_sel) o), 0);
    v_lineas := v_lineas || jsonb_build_object(
      'id', v_cat.id::text, 'nombre', v_cat.nombre,
      'extra', (select string_agg(case when k > 1 then k || ' × ' else '' end || nom, ', ' order by pri)
                  from (select o ->> 'nombre' nom, count(*) k, min(n) pri from jsonb_array_elements(v_sel) with ordinality x(o, n) group by 1) g),
      'nota', public._txt(v_it ->> 'nota', 120),
      'cant', v_cant, 'precio', v_precio, 'agora_id', v_cat.id,
      'addins', (select coalesce(jsonb_agg(jsonb_build_object('id', (o ->> 'id')::int, 'nombre', o ->> 'nombre', 'precio', coalesce((o ->> 'precio')::numeric, 0))), '[]'::jsonb)
                   from jsonb_array_elements(v_sel) o));
    v_unid := v_unid + v_cant;
    v_total := v_total + v_cant * v_precio;
  end loop;
  if v_unid > 200 then raise exception 'pedido demasiado grande' using errcode = '22023'; end if;
  insert into public.pedidos_take (dia, hora, nombre, telefono, comentario, items, unidades, total,
                                   agora_centro, agora_ubicacion, camarero, avisado)
  values ((now() at time zone 'Europe/Madrid')::date, date_trunc('minute', (now() at time zone 'Europe/Madrid')::time),
          left((v_centro ->> 'nombre') || ' · ' || v_mesa, 80), null, public._txt(p ->> 'comentario', 300),
          v_lineas, v_unid, v_total, v_cid, v_mesa, c.nombre, now())   -- avisado: sin aviso al celular
  returning id into v_pid;
  return jsonb_build_object('ok', true, 'id', v_pid, 'total', v_total);
end;
$$;
revoke all on function public.pos_pedir(text, jsonb) from public;
grant execute on function public.pos_pedir(text, jsonb) to anon, authenticated;

-- Lo que sube el TPV.
create or replace function public.tpv_subir_carta(p_token text, p_carta jsonb)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._token_valido('agora', p_token) then raise exception 'token inválido' using errcode = '28000'; end if;
  if jsonb_typeof(p_carta -> 'centros') <> 'array' or pg_column_size(p_carta) > 400000 then
    raise exception 'carta inválida' using errcode = '22023';
  end if;
  update public.pos_estado set carta = p_carta, carta_actualizada = now() where id = 1;
end;
$$;
revoke all on function public.tpv_subir_carta(text, jsonb) from public;
grant execute on function public.tpv_subir_carta(text, jsonb) to anon, authenticated;

create or replace function public.tpv_subir_mesas(p_token text, p_mesas jsonb)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._token_valido('agora', p_token) then raise exception 'token inválido' using errcode = '28000'; end if;
  if jsonb_typeof(p_mesas) <> 'array' or pg_column_size(p_mesas) > 400000 then
    raise exception 'mesas inválidas' using errcode = '22023';
  end if;
  update public.pos_estado set mesas = p_mesas, mesas_actualizadas = now() where id = 1;
end;
$$;
revoke all on function public.tpv_subir_mesas(text, jsonb) from public;
grant execute on function public.tpv_subir_mesas(text, jsonb) to anon, authenticated;

-- El TPV recibe también el centro y la mesa de Ágora, el camarero y la nota de cada línea.
create or replace function public.agora_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
  r public.pedidos_take;
  l jsonb;
  pr public.productos;
  v_extra text; v_var text; v_salsa text; v_agora int; v_addin int; v_addins jsonb;
  v_lineas jsonb;
  v_out jsonb := '[]';
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.integraciones set ultimo_uso = now() where nombre = 'agora';
  for r in select * from public.pedidos_take
            where estado <> 'cancelado' and dia >= v_hoy
              and (agora_estado is null or (agora_estado = 'error' and agora_intentos < 5))
            order by (agora_centro is null), creado limit 20 loop
    v_lineas := '[]';
    for l in select * from jsonb_array_elements(r.items) loop
      v_extra := coalesce(l ->> 'extra', '');
      if l ? 'agora_id' then
        v_agora := (l ->> 'agora_id')::int;
        v_addins := coalesce(l -> 'addins', '[]'::jsonb);
        v_salsa := null; v_addin := null;
      else
        select * into pr from public.productos where id = l ->> 'id';
        v_var   := case when lower(v_extra) in ('simple', 'doble') then lower(v_extra) end;
        v_salsa := case when v_extra ilike 'Salsa %' then substr(v_extra, 7) end;
        v_agora := case when v_var = 'doble' then pr.agora_id_doble else pr.agora_id end;
        v_addin := null;
        if v_salsa is not null and pr.agora_salsas is not null then
          select value::int into v_addin from jsonb_each_text(pr.agora_salsas) where lower(key) = lower(v_salsa) limit 1;
        end if;
        v_addins := case when v_addin is not null then jsonb_build_array(jsonb_build_object('id', v_addin, 'nombre', v_salsa, 'precio', 0)) else '[]'::jsonb end;
      end if;
      v_lineas := v_lineas || jsonb_build_object(
        'id', l ->> 'id', 'nombre', l ->> 'nombre', 'extra', nullif(v_extra, ''), 'nota', l ->> 'nota',
        'cant', (l ->> 'cant')::int, 'precio', (l ->> 'precio')::numeric,
        'agora_id', v_agora, 'addins', v_addins,
        'agora_salsa', v_addin, 'salsa', v_salsa);
    end loop;
    v_out := v_out || jsonb_build_object(
      'id', r.id, 'creado', r.creado, 'dia', r.dia, 'hora', to_char(r.hora, 'HH24:MI'),
      'nombre', r.nombre, 'telefono', r.telefono, 'comentario', r.comentario,
      'total', r.total, 'pagado', false, 'lineas', v_lineas, 'intentos', r.agora_intentos,
      'mesa', r.mesa, 'agora_mesa', (select m.agora_mesa from public.terraza_mesas m where m.numero = r.mesa),
      'agora_centro', r.agora_centro, 'agora_ubicacion', r.agora_ubicacion, 'camarero', r.camarero,
      'centro_nombre', (select x ->> 'nombre' from public.pos_estado e, jsonb_array_elements(e.carta -> 'centros') x
                         where e.id = 1 and (x ->> 'id')::int = r.agora_centro));
  end loop;
  return v_out;
end;
$$;
revoke all on function public.agora_pendientes(text) from public;
grant execute on function public.agora_pendientes(text) to anon, authenticated;

-- ---------------------------------------------------------------
-- 25. Quitar productos de una mesa desde la página de camareros
-- ---------------------------------------------------------------
-- La API de Ágora no deja borrar líneas: se manda el mismo producto (con sus extras) con
-- cantidad negativa a la mesa y Ágora lo resta de la cuenta (probado el 2026-11-15).
-- El pedido queda en pedidos_take con quitar = true (cantidades y total en positivo).
alter table public.pedidos_take add column if not exists quitar boolean not null default false;

-- clave de una línea de la mesa: producto | extras ordenados | precio unitario
create or replace function public._pos_clave(l jsonb)
returns text
language sql
immutable
set search_path = public
as $$
  select (l ->> 'id') || '|' ||
         coalesce((select string_agg(a ->> 'id', ',' order by (a ->> 'id')::int) from jsonb_array_elements(coalesce(l -> 'ad', '[]'::jsonb)) a), '') || '|' ||
         to_char(round(coalesce((l ->> 'u')::numeric, 0), 2), 'FM999990.00');
$$;
revoke all on function public._pos_clave(jsonb) from public, anon, authenticated;

-- p = {centro, mesa, clave, cant}
create or replace function public.pos_quitar(p_token text, p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  c public.pos_camareros; e public.pos_estado; v_cid int; v_mesa text; v_clave text; v_cant int;
  v_lin jsonb; v_hay numeric; v_pend numeric; v_u numeric(8,2); v_pid bigint; v_centro text;
begin
  c := public._pos_sesion(p_token);
  select * into e from public.pos_estado where id = 1;
  begin v_cid := (p ->> 'centro')::int; v_cant := (p ->> 'cant')::int; exception when others then v_cid := null; end;
  v_mesa := p ->> 'mesa'; v_clave := p ->> 'clave';
  if v_cid is null or v_mesa is null or v_clave is null or v_cant is null or v_cant not between 1 and 50 then
    raise exception 'datos inválidos' using errcode = '22023';
  end if;
  -- cuántas unidades de esa línea hay en la mesa según el último dato del TPV
  select sum((l ->> 'c')::numeric) into v_hay
    from jsonb_array_elements(e.mesas) m, jsonb_array_elements(m -> 'lineas') l
   where (m ->> 'centro')::int = v_cid and m ->> 'mesa' = v_mesa and l ->> 'id' is not null and public._pos_clave(l) = v_clave;
  -- (para armar la línea se usa una positiva)
  select l into v_lin
    from jsonb_array_elements(e.mesas) m, jsonb_array_elements(m -> 'lineas') l
   where (m ->> 'centro')::int = v_cid and m ->> 'mesa' = v_mesa and l ->> 'id' is not null and public._pos_clave(l) = v_clave
     and (l ->> 'c')::numeric > 0
   limit 1;
  -- menos lo que ya se mandó a quitar y todavía no figura en la mesa
  select coalesce(sum((i ->> 'cant')::int), 0) into v_pend
    from public.pedidos_take t, jsonb_array_elements(t.items) i
   where t.quitar and t.agora_centro = v_cid and t.agora_ubicacion = v_mesa and t.estado <> 'cancelado'
     and t.creado > now() - interval '2 hours' and i ->> 'clave' = v_clave
     and (t.agora_estado is distinct from 'enviado' or t.agora_enviado > coalesce(e.mesas_actualizadas, now()) - interval '10 seconds');
  if v_lin is null or coalesce(v_hay, 0) - v_pend < v_cant then
    raise exception 'Ese producto ya no está en la mesa (o ya se quitó)' using errcode = '22023';
  end if;
  v_u := (v_lin ->> 'u')::numeric;
  select x ->> 'nombre' into v_centro from jsonb_array_elements(e.carta -> 'centros') x where (x ->> 'id')::int = v_cid;
  insert into public.pedidos_take (dia, hora, nombre, telefono, comentario, items, unidades, total,
                                   agora_centro, agora_ubicacion, camarero, avisado, quitar)
  values ((now() at time zone 'Europe/Madrid')::date, date_trunc('minute', (now() at time zone 'Europe/Madrid')::time),
          left(coalesce(v_centro, 'Centro ' || v_cid) || ' · ' || v_mesa, 80), null, null,
          jsonb_build_array(jsonb_build_object(
            'id', v_lin ->> 'id', 'nombre', v_lin ->> 'n', 'extra', nullif(v_lin ->> 'a', ''), 'cant', v_cant, 'precio', v_u,
            'agora_id', (v_lin ->> 'id')::int, 'clave', v_clave,
            'addins', (select coalesce(jsonb_agg(jsonb_build_object('id', (a ->> 'id')::int, 'nombre', a ->> 'n', 'precio', coalesce((a ->> 'p')::numeric, 0))), '[]'::jsonb)
                         from jsonb_array_elements(coalesce(v_lin -> 'ad', '[]'::jsonb)) a where a ->> 'id' is not null))),
          v_cant, v_cant * v_u, v_cid, v_mesa, c.nombre, now(), true)
  returning id into v_pid;
  return jsonb_build_object('ok', true, 'id', v_pid);
end;
$$;
revoke all on function public.pos_quitar(text, jsonb) from public;
grant execute on function public.pos_quitar(text, jsonb) to anon, authenticated;

-- La página ve también los «quitar» en curso.
create or replace function public.pos_mesas(p_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare c public.pos_camareros; e public.pos_estado;
begin
  c := public._pos_sesion(p_token);
  select * into e from public.pos_estado where id = 1;
  return jsonb_build_object(
    'mesas', e.mesas, 'actualizadas', e.mesas_actualizadas, 'ahora', now(),
    'pedidos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'centro', p.agora_centro, 'mesa', p.agora_ubicacion, 'camarero', p.camarero, 'quitar', p.quitar,
               'creado', p.creado, 'estado', coalesce(p.agora_estado, 'pendiente'), 'error', p.agora_error,
               'items', (select coalesce(jsonb_agg(jsonb_build_object('nombre', i ->> 'nombre', 'extra', i ->> 'extra', 'cant', i ->> 'cant', 'nota', i ->> 'nota', 'clave', i ->> 'clave')), '[]'::jsonb)
                           from jsonb_array_elements(p.items) i)) order by p.id)
        from public.pedidos_take p
       where p.agora_centro is not null and p.estado <> 'cancelado' and p.creado > now() - interval '2 hours'
         and (p.agora_estado is null or p.agora_estado = 'error'
              or (p.agora_estado = 'enviado' and p.agora_enviado > coalesce(e.mesas_actualizadas, now()) - interval '10 seconds'))), '[]'::jsonb));
end;
$$;
revoke all on function public.pos_mesas(text) from public;
grant execute on function public.pos_mesas(text) to anon, authenticated;

-- Al TPV le llegan los «quitar» con cantidad negativa.
create or replace function public.agora_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
  r public.pedidos_take;
  l jsonb;
  pr public.productos;
  v_extra text; v_var text; v_salsa text; v_agora int; v_addin int; v_addins jsonb;
  v_lineas jsonb;
  v_out jsonb := '[]';
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.integraciones set ultimo_uso = now() where nombre = 'agora';
  for r in select * from public.pedidos_take
            where estado <> 'cancelado' and dia >= v_hoy
              and (agora_estado is null or (agora_estado = 'error' and agora_intentos < 5))
            order by (agora_centro is null), creado limit 20 loop
    v_lineas := '[]';
    for l in select * from jsonb_array_elements(r.items) loop
      v_extra := coalesce(l ->> 'extra', '');
      if l ? 'agora_id' then
        v_agora := (l ->> 'agora_id')::int;
        v_addins := coalesce(l -> 'addins', '[]'::jsonb);
        v_salsa := null; v_addin := null;
      else
        select * into pr from public.productos where id = l ->> 'id';
        v_var   := case when lower(v_extra) in ('simple', 'doble') then lower(v_extra) end;
        v_salsa := case when v_extra ilike 'Salsa %' then substr(v_extra, 7) end;
        v_agora := case when v_var = 'doble' then pr.agora_id_doble else pr.agora_id end;
        v_addin := null;
        if v_salsa is not null and pr.agora_salsas is not null then
          select value::int into v_addin from jsonb_each_text(pr.agora_salsas) where lower(key) = lower(v_salsa) limit 1;
        end if;
        v_addins := case when v_addin is not null then jsonb_build_array(jsonb_build_object('id', v_addin, 'nombre', v_salsa, 'precio', 0)) else '[]'::jsonb end;
      end if;
      v_lineas := v_lineas || jsonb_build_object(
        'id', l ->> 'id', 'nombre', l ->> 'nombre', 'extra', nullif(v_extra, ''), 'nota', l ->> 'nota',
        'cant', (l ->> 'cant')::int * case when r.quitar then -1 else 1 end, 'precio', (l ->> 'precio')::numeric,
        'agora_id', v_agora, 'addins', v_addins,
        'agora_salsa', v_addin, 'salsa', v_salsa);
    end loop;
    v_out := v_out || jsonb_build_object(
      'id', r.id, 'creado', r.creado, 'dia', r.dia, 'hora', to_char(r.hora, 'HH24:MI'),
      'nombre', r.nombre, 'telefono', r.telefono, 'comentario', r.comentario,
      'total', case when r.quitar then -r.total else r.total end, 'pagado', false, 'lineas', v_lineas, 'intentos', r.agora_intentos,
      'mesa', r.mesa, 'agora_mesa', (select m.agora_mesa from public.terraza_mesas m where m.numero = r.mesa),
      'agora_centro', r.agora_centro, 'agora_ubicacion', r.agora_ubicacion, 'camarero', r.camarero, 'quitar', r.quitar,
      'centro_nombre', (select x ->> 'nombre' from public.pos_estado e, jsonb_array_elements(e.carta -> 'centros') x
                         where e.id = 1 and (x ->> 'id')::int = r.agora_centro));
  end loop;
  return v_out;
end;
$$;
revoke all on function public.agora_pendientes(text) from public;
grant execute on function public.agora_pendientes(text) to anon, authenticated;

-- ---------------------------------------------------------------
-- 26. Página de camareros: solo desde dispositivos aceptados
-- ---------------------------------------------------------------
-- Cada iPad / celular guarda una clave propia. La primera vez que alguien pone un PIN correcto
-- desde un dispositivo nuevo, queda «pendiente» con un código de 4 letras; hasta que se acepta en
-- el admin (Pedidos → Camareros) no se puede entrar. Quitar un dispositivo cierra su sesión.
create table if not exists public.pos_dispositivos (
  id          int generated always as identity primary key,
  clave_hash  text not null unique,
  codigo      text not null,
  nombre      text check (nombre is null or char_length(nombre) <= 40),
  estado      text not null default 'pendiente' check (estado in ('pendiente', 'aceptado')),
  pedido_por  text,
  agente      text,
  creado      timestamptz not null default now(),
  aceptado    timestamptz,
  ultimo_uso  timestamptz
);
alter table public.pos_dispositivos enable row level security;
revoke all on public.pos_dispositivos from anon, authenticated;
grant select (id, codigo, nombre, estado, pedido_por, agente, creado, aceptado, ultimo_uso) on public.pos_dispositivos to authenticated;
drop policy if exists pos_dispositivos_admin on public.pos_dispositivos;
create policy pos_dispositivos_admin on public.pos_dispositivos for select to authenticated using (public.es_admin());

alter table public.pos_sesiones add column if not exists dispositivo_id int references public.pos_dispositivos (id) on delete cascade;
-- las sesiones abiertas antes de esto (sin dispositivo) se cierran
delete from public.pos_sesiones where dispositivo_id is null;

drop function if exists public.pos_entrar(text);
create or replace function public.pos_entrar(p_pin text, p_dispositivo text default null, p_agente text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare c public.pos_camareros; d public.pos_dispositivos; v_hash text; v_tok text;
begin
  delete from public.pos_intentos where creado < now() - interval '15 minutes';
  if (select count(*) from public.pos_intentos) >= 20 then
    return jsonb_build_object('ok', false, 'error', 'Demasiados intentos. Esperá unos minutos.');
  end if;
  select * into c from public.pos_camareros where activo and pin_hash = public._pos_pin_hash(left(coalesce(p_pin, ''), 10));
  if c.id is null then
    insert into public.pos_intentos default values;
    return jsonb_build_object('ok', false, 'error', 'PIN incorrecto');
  end if;
  if coalesce(p_dispositivo, '') !~ '^[0-9a-f]{32,64}$' then
    return jsonb_build_object('ok', false, 'error', 'Actualizá la página (Cmd/Ctrl + R) y probá de nuevo.');
  end if;
  v_hash := encode(extensions.digest(p_dispositivo, 'sha256'), 'hex');
  select * into d from public.pos_dispositivos where clave_hash = v_hash;
  if d.id is null then
    if (select count(*) from public.pos_dispositivos where estado = 'pendiente') >= 30 then
      return jsonb_build_object('ok', false, 'error', 'Hay demasiados dispositivos esperando. Pedí que revisen el admin.');
    end if;
    insert into public.pos_dispositivos (clave_hash, codigo, pedido_por, agente)
    values (v_hash, upper(substr(v_hash, 1, 4)), c.nombre, public._txt(p_agente, 120))
    returning * into d;
  elsif d.estado = 'pendiente' then
    update public.pos_dispositivos set pedido_por = c.nombre, agente = coalesce(public._txt(p_agente, 120), agente) where id = d.id;
  end if;
  if d.estado <> 'aceptado' then
    return jsonb_build_object('ok', false, 'pendiente', true, 'codigo', d.codigo,
      'error', 'Este dispositivo todavía no está autorizado.');
  end if;
  delete from public.pos_sesiones where vence < now();
  v_tok := encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.pos_sesiones (token_hash, camarero_id, vence, dispositivo_id)
  values (encode(extensions.digest(v_tok, 'sha256'), 'hex'), c.id, now() + interval '14 hours', d.id);
  update public.pos_dispositivos set ultimo_uso = now() where id = d.id;
  return jsonb_build_object('ok', true, 'token', v_tok, 'nombre', c.nombre, 'dispositivo', d.nombre);
end;
$$;
revoke all on function public.pos_entrar(text, text, text) from public;
grant execute on function public.pos_entrar(text, text, text) to anon, authenticated;

-- La sesión vale solo si el dispositivo sigue aceptado.
create or replace function public._pos_sesion(p_token text)
returns public.pos_camareros
language plpgsql
stable
security definer
set search_path = public
as $$
declare c public.pos_camareros;
begin
  select k.* into c
    from public.pos_sesiones s
    join public.pos_camareros k on k.id = s.camarero_id
    join public.pos_dispositivos d on d.id = s.dispositivo_id and d.estado = 'aceptado'
   where s.token_hash = encode(extensions.digest(coalesce(p_token, ''), 'sha256'), 'hex') and s.vence > now() and k.activo;
  if c.id is null then raise exception 'sesión vencida' using errcode = '28000'; end if;
  return c;
end;
$$;
revoke all on function public._pos_sesion(text) from public, anon, authenticated;

-- Admin: aceptar / renombrar (p_aceptar) y borrar (rechazar o quitar).
create or replace function public.pos_dispositivo_guardar(p_id int, p_nombre text, p_aceptar boolean default true)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  update public.pos_dispositivos
     set nombre = nullif(left(btrim(coalesce(p_nombre, '')), 40), ''),
         estado = case when p_aceptar then 'aceptado' else estado end,
         aceptado = case when p_aceptar and estado <> 'aceptado' then now() else aceptado end
   where id = p_id;
  if not found then raise exception 'No existe ese dispositivo' using errcode = '22023'; end if;
end;
$$;
revoke all on function public.pos_dispositivo_guardar(int, text, boolean) from public;
grant execute on function public.pos_dispositivo_guardar(int, text, boolean) to authenticated;

create or replace function public.pos_dispositivo_borrar(p_id int)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  delete from public.pos_dispositivos where id = p_id;   -- sus sesiones se borran solas
end;
$$;
revoke all on function public.pos_dispositivo_borrar(int) from public;
grant execute on function public.pos_dispositivo_borrar(int) to authenticated;

-- ---------------------------------------------------------------
-- 27. Página de camareros: orden de los productos elegido en el admin
-- ---------------------------------------------------------------
-- La carta de la página de camareros la sube el TPV desde Ágora (categorías y productos, cada hora).
-- El orden de los productos dentro de cada categoría se guarda aparte, para que esa subida no lo pise:
--   pos_estado.orden = {"<id de categoría>": [id de producto, id de producto, …]}
-- Vale para esa categoría en todos los centros donde aparece. Los productos que no están en la
-- lista (nuevos en Ágora) van al final, en el orden de Ágora. Se edita en Pedidos → Camareros.
alter table public.pos_estado add column if not exists orden jsonb not null default '{}'::jsonb;

-- Lo que necesita el admin para mostrar la carta y ordenarla.
create or replace function public.pos_carta_admin()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare e public.pos_estado;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  select * into e from public.pos_estado where id = 1;
  return jsonb_build_object(
    'centros', coalesce(e.carta -> 'centros', '[]'::jsonb),
    'carta_actualizada', e.carta_actualizada,
    'orden', coalesce(e.orden, '{}'::jsonb),
    'productos', coalesce((
      select jsonb_object_agg(a.id::text, jsonb_build_object('nombre', a.nombre, 'precio', a.precio))
        from public.agora_catalogo a
       where a.activo and a.id in (
         select (pid)::int
           from jsonb_array_elements(coalesce(e.carta -> 'centros', '[]'::jsonb)) ce,
                jsonb_array_elements(ce -> 'categorias') ca,
                jsonb_array_elements_text(ca -> 'productos') pid)), '{}'::jsonb));
end;
$$;
revoke all on function public.pos_carta_admin() from public, anon;
grant execute on function public.pos_carta_admin() to authenticated;

-- Guarda el orden de una categoría. Lista vacía (o null) = volver al orden de Ágora.
create or replace function public.pos_orden_guardar(p_categoria int, p_orden jsonb)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare v jsonb;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  if p_categoria is null then raise exception 'falta la categoría' using errcode = '22023'; end if;
  if p_orden is null or jsonb_typeof(p_orden) <> 'array' or jsonb_array_length(p_orden) = 0 then
    update public.pos_estado set orden = coalesce(orden, '{}'::jsonb) - p_categoria::text where id = 1;
    return;
  end if;
  if jsonb_array_length(p_orden) > 500 then raise exception 'demasiados productos' using errcode = '22023'; end if;
  -- solo números enteros, sin repetir, en el orden recibido
  select coalesce(jsonb_agg(id order by pos), '[]'::jsonb) into v
    from (select (x #>> '{}')::int as id, min(n) as pos
            from jsonb_array_elements(p_orden) with ordinality as t(x, n)
           where jsonb_typeof(x) in ('number', 'string') and (x #>> '{}') ~ '^[0-9]{1,9}$'
           group by 1) s;
  update public.pos_estado set orden = jsonb_set(coalesce(orden, '{}'::jsonb), array[p_categoria::text], v, true) where id = 1;
end;
$$;
revoke all on function public.pos_orden_guardar(int, jsonb) from public, anon;
grant execute on function public.pos_orden_guardar(int, jsonb) to authenticated;

-- La página de camareros recibe también el orden (lo aplica al mostrar los productos).
create or replace function public.pos_datos(p_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare c public.pos_camareros; e public.pos_estado;
begin
  c := public._pos_sesion(p_token);
  select * into e from public.pos_estado where id = 1;
  return jsonb_build_object(
    'camarero', c.nombre,
    'centros', coalesce(e.carta -> 'centros', '[]'::jsonb),
    'carta_actualizada', e.carta_actualizada,
    'orden', coalesce(e.orden, '{}'::jsonb),
    'productos', coalesce((
      select jsonb_object_agg(a.id::text, jsonb_build_object('nombre', a.nombre, 'precio', a.precio, 'roles', a.roles))
        from public.agora_catalogo a
       where a.activo and a.id in (
         select (pid)::int
           from jsonb_array_elements(coalesce(e.carta -> 'centros', '[]'::jsonb)) ce,
                jsonb_array_elements(ce -> 'categorias') ca,
                jsonb_array_elements_text(ca -> 'productos') pid)), '{}'::jsonb));
end;
$$;
revoke all on function public.pos_datos(text) from public;
grant execute on function public.pos_datos(text) to anon, authenticated;

-- ---------------------------------------------------------------
-- 28. Pago online con tarjeta (TPV virtual de CaixaBank / Redsys)
-- ---------------------------------------------------------------
-- Take away (terrysburgers.com/pedido/) y terraza (terrysburgers.com/terraza/): el cliente puede
-- pagar online o seguir pagando al retirar / al camarero.
--   1. web_pagar() valida el pedido igual que web_pedir / web_pedir_mesa, lo guarda en pagos_web
--      (todavía NO es un pedido) y devuelve el formulario firmado para ir a la página de Redsys.
--   2. Redsys avisa el resultado a redsys_notificacion() (POST directo a Supabase). Si la firma es
--      buena y el pago está autorizado, recién ahí se crea el pedido en pedidos_take con pagado = true:
--      el TPV lo carga en Ágora como pagado y entra solo a cocina. Los pagos abandonados no dejan pedido.
--   3. El cliente vuelve a la web y web_pago_estado() le dice cómo salió.
-- La clave secreta vive solo en pago_redsys (nadie la puede leer desde la web ni desde el admin).

-- Configuración (una sola fila). La clave y el código de prueba se cargan aparte, fuera del repo.
create table if not exists public.pago_redsys (
  id            int primary key default 1 check (id = 1),
  activo        boolean not null default false,
  entorno       text not null default 'pruebas' check (entorno in ('pruebas', 'real')),
  comercio      text not null,
  terminal      text not null default '1',
  moneda        text not null default '978',
  clave         text,
  nombre        text not null default 'TERRYS BURGERS',
  web           text not null default 'https://terrysburgers.com',
  notificacion  text not null,
  codigo_prueba text          -- en pruebas, solo se ofrece con ?pago-prueba=<código> en la dirección
);
alter table public.pago_redsys enable row level security;
revoke all on public.pago_redsys from anon, authenticated;
insert into public.pago_redsys (id, comercio, notificacion)
values (1, '369781448',
        'https://cgkpklimplpedgxbgzvu.supabase.co/rest/v1/rpc/redsys_notificacion?apikey=sb_publishable_yG1hrdoynoxBBYh9LX7QpA_we_bb_qC')
on conflict (id) do nothing;

-- Cada intento de pago (un pedido puede tener varios si el primero se rechaza).
create table if not exists public.pagos_web (
  id            bigint generated always as identity primary key,
  creado        timestamptz not null default now(),
  orden         text unique,                 -- Ds_Merchant_Order (12: 8 números + 4 letras/números)
  token         text not null unique,        -- para que la página consulte cómo salió
  tipo          text not null check (tipo in ('take', 'mesa')),
  entorno       text not null,
  datos         jsonb not null,              -- el pedido ya validado y cobrado
  telefono      text,
  importe       numeric(8,2) not null check (importe > 0),
  estado        text not null default 'esperando' check (estado in ('esperando', 'pagado', 'denegado', 'error')),
  respuesta     text,                        -- Ds_Response
  autorizacion  text,                        -- Ds_AuthorisationCode
  notificacion  jsonb,
  notificado    timestamptz,
  pedido_id     bigint references public.pedidos_take (id) on delete set null
);
alter table public.pagos_web enable row level security;
revoke all on public.pagos_web from anon, authenticated;
grant select on public.pagos_web to authenticated;
drop policy if exists pagos_web_admin on public.pagos_web;
create policy pagos_web_admin on public.pagos_web for select to authenticated using (public.es_admin());

alter table public.pedidos_take add column if not exists pagado boolean not null default false;
alter table public.pedidos_take add column if not exists pago_ref text;   -- pagos_web.orden

-- ---------- Firma de Redsys (HMAC_SHA256_V1) ----------
-- clave del pedido = 3DES-CBC (IV en ceros) del número de pedido con la clave secreta;
-- firma = HMAC-SHA256 de Ds_MerchantParameters (tal cual, en base64) con esa clave, en base64.
create or replace function public._b64(b bytea)
returns text language sql immutable
as $$ select translate(encode(b, 'base64'), E'\n\r', ''); $$;
revoke all on function public._b64(bytea) from public, anon, authenticated;

create or replace function public._redsys_firma(p_params text, p_orden text, p_clave text)
returns text
language plpgsql
immutable
set search_path = public
as $$
declare v_o bytea := convert_to(p_orden, 'UTF8');
begin
  -- el número de pedido se completa con ceros hasta múltiplo de 8 bytes
  if length(v_o) % 8 <> 0 then
    v_o := v_o || decode(repeat('00', 8 - length(v_o) % 8), 'hex');
  end if;
  return public._b64(extensions.hmac(convert_to(p_params, 'UTF8'),
           extensions.encrypt_iv(v_o, decode(p_clave, 'base64'), decode('0000000000000000', 'hex'), '3des-cbc/pad:none'),
           'sha256'));
end;
$$;
revoke all on function public._redsys_firma(text, text, text) from public, anon, authenticated;

-- ---------- Validación compartida (pedido normal y pedido con pago) ----------
-- Take away: {dia, hora, nombre, telefono, comentario, items} → pedido listo para guardar
create or replace function public._pedido_take_datos(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy   date := (now() at time zone 'Europe/Madrid')::date;
  v_ahora time := (now() at time zone 'Europe/Madrid')::time;
  v_dia date; v_hora time;
  v_tel text := public._txt(p ->> 'telefono', 30);
  v_l jsonb;
begin
  begin
    v_dia  := (p ->> 'dia')::date;
    v_hora := (p ->> 'hora')::time;
  exception when others then
    raise exception 'datos inválidos' using errcode = '22023';
  end;
  if v_dia is null or v_dia < v_hoy or v_dia > v_hoy + 1 then
    raise exception 'día fuera de rango' using errcode = '22023';
  end if;
  if v_hora is null or extract(minute from v_hora)::int % 15 <> 0
     or not (v_hora between time '13:15' and time '15:30' or v_hora between time '20:15' and time '23:00') then
    raise exception 'horario sin pedidos' using errcode = '22023';
  end if;
  if v_dia = v_hoy and v_hora < v_ahora + interval '30 minutes' then
    raise exception 'horario pasado' using errcode = '22023';
  end if;
  if v_tel is null or v_tel !~ '^[0-9 +().-]{6,30}$' then
    raise exception 'teléfono inválido' using errcode = '22023';
  end if;
  if public._txt(p ->> 'nombre', 80) is null or char_length(public._txt(p ->> 'nombre', 80)) < 2 then
    raise exception 'falta el nombre' using errcode = '22023';
  end if;
  v_l := public._pedido_lineas(p -> 'items', false, v_dia, v_hora);
  if (select count(*) from public.pedidos_take where telefono = v_tel and creado > now() - interval '1 day') >= 5
     or (select count(*) from public.pedidos_take where creado > now() - interval '1 day') >= 300 then
    raise exception 'demasiados pedidos, llamanos' using errcode = '54000';
  end if;
  return jsonb_build_object(
    'dia', v_dia, 'hora', to_char(v_hora, 'HH24:MI'), 'nombre', public._txt(p ->> 'nombre', 80), 'telefono', v_tel,
    'comentario', public._txt(p ->> 'comentario', 500), 'lineas', v_l -> 'lineas',
    'unidades', (v_l ->> 'unidades')::int, 'total', (v_l ->> 'total')::numeric, 'mesa', null);
end;
$$;
revoke all on function public._pedido_take_datos(jsonb) from public, anon, authenticated;

-- Terraza: {mesa, codigo, nombre?, comentario?, items}
create or replace function public._pedido_mesa_datos(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_dia  date := (now() at time zone 'Europe/Madrid')::date;
  v_hora time := date_trunc('minute', (now() at time zone 'Europe/Madrid')::time);
  v_m public.terraza_mesas;
  v_l jsonb;
begin
  begin
    select * into v_m from public.terraza_mesas
     where numero = (p ->> 'mesa')::int and codigo = coalesce(p ->> 'codigo', '') and activa;
  exception when others then v_m := null; end;
  if v_m.numero is null then raise exception 'mesa inválida' using errcode = '22023'; end if;
  if not (v_hora between time '12:00' and time '16:30' or v_hora >= time '19:00') then
    raise exception 'terraza cerrada' using errcode = '22023';
  end if;
  if (select count(*) from public.pedidos_take where mesa = v_m.numero and creado > now() - interval '3 hours') >= 15
     or (select count(*) from public.pedidos_take where creado > now() - interval '1 day') >= 300 then
    raise exception 'demasiados pedidos, llamá al camarero' using errcode = '54000';
  end if;
  v_l := public._pedido_lineas(p -> 'items', true, v_dia, v_hora);
  return jsonb_build_object(
    'dia', v_dia, 'hora', to_char(v_hora, 'HH24:MI'),
    'nombre', coalesce(case when char_length(public._txt(p ->> 'nombre', 80)) >= 2 then public._txt(p ->> 'nombre', 80) end, v_m.nombre),
    'telefono', null, 'comentario', public._txt(p ->> 'comentario', 500), 'lineas', v_l -> 'lineas',
    'unidades', (v_l ->> 'unidades')::int, 'total', (v_l ->> 'total')::numeric,
    'mesa', v_m.numero, 'mesa_nombre', v_m.nombre, 'codigo', v_m.codigo);
end;
$$;
revoke all on function public._pedido_mesa_datos(jsonb) from public, anon, authenticated;

create or replace function public._pedido_guardar(d jsonb, p_pagado boolean, p_ref text)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare v_pid bigint;
begin
  insert into public.pedidos_take (dia, hora, nombre, telefono, comentario, items, unidades, total, mesa, pagado, pago_ref)
  values ((d ->> 'dia')::date, (d ->> 'hora')::time, d ->> 'nombre', d ->> 'telefono', d ->> 'comentario',
          d -> 'lineas', (d ->> 'unidades')::int, (d ->> 'total')::numeric, (d ->> 'mesa')::int, p_pagado, p_ref)
  returning id into v_pid;
  return v_pid;
end;
$$;
revoke all on function public._pedido_guardar(jsonb, boolean, text) from public, anon, authenticated;

-- Pedido para pagar al retirar (misma respuesta que antes).
create or replace function public.web_pedir(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare d jsonb; v_pid bigint;
begin
  if public._txt(p ->> 'web', 200) is not null then return jsonb_build_object('ok', true); end if;   -- trampa para bots
  d := public._pedido_take_datos(p);
  v_pid := public._pedido_guardar(d, false, null);
  return jsonb_build_object('ok', true, 'id', v_pid, 'total', (d ->> 'total')::numeric);
end;
$$;
revoke all on function public.web_pedir(jsonb) from public;
grant execute on function public.web_pedir(jsonb) to anon, authenticated;

-- Pedido de mesa para pagar al camarero (misma respuesta que antes).
create or replace function public.web_pedir_mesa(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare d jsonb; v_pid bigint;
begin
  if public._txt(p ->> 'web', 200) is not null then return jsonb_build_object('ok', true); end if;
  d := public._pedido_mesa_datos(p);
  v_pid := public._pedido_guardar(d, false, null);
  return jsonb_build_object('ok', true, 'id', v_pid, 'total', (d ->> 'total')::numeric, 'mesa', d ->> 'mesa_nombre');
end;
$$;
revoke all on function public.web_pedir_mesa(jsonb) from public;
grant execute on function public.web_pedir_mesa(jsonb) to anon, authenticated;

-- ¿Se ofrece pagar online? (en pruebas, solo con el código de prueba en la dirección)
create or replace function public.web_pago_info(p_prueba text default null)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select jsonb_build_object('online', coalesce((
    select c.activo and c.clave is not null
           and (c.entorno = 'real' or (c.codigo_prueba is not null and p_prueba = c.codigo_prueba))
      from public.pago_redsys c where c.id = 1), false));
$$;
revoke all on function public.web_pago_info(text) from public;
grant execute on function public.web_pago_info(text) to anon, authenticated;

-- Arranca un pago: p = el mismo pedido que web_pedir / web_pedir_mesa (+ prueba).
-- → {ok, url, params: {Ds_SignatureVersion, Ds_MerchantParameters, Ds_Signature}, token, total}
create or replace function public.web_pagar(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  c public.pago_redsys; d jsonb; v_tipo text; v_id bigint; v_orden text; v_token text;
  v_volver text; v_params text; v_json jsonb;
begin
  if public._txt(p ->> 'web', 200) is not null then raise exception 'datos inválidos' using errcode = '22023'; end if;
  select * into c from public.pago_redsys where id = 1;
  if c.id is null or not c.activo or c.clave is null
     or (c.entorno = 'pruebas' and (c.codigo_prueba is null or coalesce(p ->> 'prueba', '') <> c.codigo_prueba)) then
    raise exception 'pago online no disponible' using errcode = '22023';
  end if;
  v_tipo := case when p ? 'mesa' then 'mesa' else 'take' end;
  d := case when v_tipo = 'mesa' then public._pedido_mesa_datos(p) else public._pedido_take_datos(p) end;
  -- freno: intentos de pago por teléfono (take away) o por mesa, y en total
  if (v_tipo = 'take' and (select count(*) from public.pagos_web where telefono = d ->> 'telefono' and creado > now() - interval '1 day') >= 10)
     or (v_tipo = 'mesa' and (select count(*) from public.pagos_web where tipo = 'mesa' and (datos ->> 'mesa')::int = (d ->> 'mesa')::int and creado > now() - interval '3 hours') >= 20)
     or (select count(*) from public.pagos_web where creado > now() - interval '1 day') >= 500 then
    raise exception 'demasiados pedidos, llamanos' using errcode = '54000';
  end if;

  v_token := encode(extensions.gen_random_bytes(16), 'hex');
  insert into public.pagos_web (token, tipo, entorno, datos, telefono, importe)
  values (v_token, v_tipo, c.entorno, d - 'codigo', d ->> 'telefono', (d ->> 'total')::numeric)
  returning id into v_id;
  -- número de pedido para Redsys: 4 a 12 caracteres, los 4 primeros números, único
  v_orden := lpad((v_id % 100000000)::text, 8, '0') || upper(substr(v_token, 1, 4));
  update public.pagos_web set orden = v_orden where id = v_id;

  v_volver := case when v_tipo = 'mesa'
                   then c.web || '/terraza/?m=' || (d ->> 'mesa') || '&c=' || (d ->> 'codigo') || '&pago=' || v_token
                   else c.web || '/pedido/?pago=' || v_token end;
  v_json := jsonb_build_object(
    'DS_MERCHANT_AMOUNT', (round((d ->> 'total')::numeric * 100))::bigint::text,
    'DS_MERCHANT_ORDER', v_orden,
    'DS_MERCHANT_MERCHANTCODE', c.comercio,
    'DS_MERCHANT_CURRENCY', c.moneda,
    'DS_MERCHANT_TRANSACTIONTYPE', '0',
    'DS_MERCHANT_TERMINAL', c.terminal,
    'DS_MERCHANT_MERCHANTURL', c.notificacion,
    'DS_MERCHANT_URLOK', v_volver,
    'DS_MERCHANT_URLKO', v_volver || '&ko=1',
    'DS_MERCHANT_MERCHANTNAME', c.nombre,
    'DS_MERCHANT_PRODUCTDESCRIPTION', case when v_tipo = 'mesa' then 'Pedido terraza ' else 'Pedido take away ' end || v_id,
    'DS_MERCHANT_CONSUMERLANGUAGE', '001');
  v_params := public._b64(convert_to(v_json::text, 'UTF8'));
  return jsonb_build_object('ok', true, 'token', v_token, 'total', (d ->> 'total')::numeric,
    'url', case when c.entorno = 'real' then 'https://sis.redsys.es/sis/realizarPago'
                else 'https://sis-t.redsys.es:25443/sis/realizarPago' end,
    'params', jsonb_build_object('Ds_SignatureVersion', 'HMAC_SHA256_V1', 'Ds_MerchantParameters', v_params,
                                 'Ds_Signature', public._redsys_firma(v_params, v_orden, c.clave)));
end;
$$;
revoke all on function public.web_pagar(jsonb) from public;
grant execute on function public.web_pagar(jsonb) to anon, authenticated;

-- Aviso de Redsys (POST con Ds_SignatureVersion, Ds_MerchantParameters y Ds_Signature).
-- Se puede llamar desde cualquier lado: sin la clave secreta no hay firma válida.
-- La página también lo llama con lo que Redsys le agrega a la dirección de vuelta (si lo agrega).
create or replace function public.redsys_notificacion("Ds_SignatureVersion" text default null,
                                                     "Ds_MerchantParameters" text default null,
                                                     "Ds_Signature" text default null)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  c public.pago_redsys; v_json jsonb; v_orden text; v_pw public.pagos_web; v_resp int; v_amount bigint; v_pid bigint;
  v_p text := "Ds_MerchantParameters";
begin
  select * into c from public.pago_redsys where id = 1;
  if c.clave is null or v_p is null or "Ds_Signature" is null or length(v_p) > 20000 then return 'KO'; end if;
  begin
    v_json := convert_from(decode(rpad(translate(v_p, '-_', '+/'), ((length(v_p) + 3) / 4) * 4, '='), 'base64'), 'UTF8')::jsonb;
    select jsonb_object_agg(lower(key), value) into v_json from jsonb_each(v_json);   -- Ds_Order / DS_ORDER
  exception when others then return 'KO'; end;
  v_orden := v_json ->> 'ds_order';
  if v_orden is null or v_orden !~ '^[0-9A-Za-z]{4,12}$' then return 'KO'; end if;
  if rtrim(translate(public._redsys_firma(v_p, v_orden, c.clave), '+/', '-_'), '=')
     <> rtrim(translate("Ds_Signature", '+/', '-_'), '=') then
    return 'KO';
  end if;

  select * into v_pw from public.pagos_web where orden = v_orden for update;
  if v_pw.id is null then return 'KO'; end if;
  if v_pw.estado = 'pagado' then return 'OK'; end if;       -- el aviso puede llegar dos veces
  begin
    v_resp := nullif(regexp_replace(coalesce(v_json ->> 'ds_response', ''), '\D', '', 'g'), '')::int;
    v_amount := (v_json ->> 'ds_amount')::bigint;
  exception when others then v_resp := null; end;

  if v_resp between 0 and 99 and v_amount = round(v_pw.importe * 100) and v_json ->> 'ds_merchantcode' = c.comercio then
    v_pid := public._pedido_guardar(v_pw.datos, true, v_orden);
    update public.pagos_web set estado = 'pagado', pedido_id = v_pid, respuesta = v_json ->> 'ds_response',
           autorizacion = nullif(btrim(v_json ->> 'ds_authorisationcode'), ''), notificacion = v_json, notificado = now()
     where id = v_pw.id;
  else
    update public.pagos_web set estado = case when v_resp between 0 and 99 then 'error' else 'denegado' end,
           respuesta = v_json ->> 'ds_response', notificacion = v_json, notificado = now()
     where id = v_pw.id;
  end if;
  return 'OK';
end;
$$;
revoke all on function public.redsys_notificacion(text, text, text) from public;
grant execute on function public.redsys_notificacion(text, text, text) to anon, authenticated;

-- La página, al volver de Redsys: ¿cómo salió? (solo con el token de ese pago)
create or replace function public.web_pago_estado(p_token text)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select jsonb_build_object(
           'estado', case when w.estado = 'esperando' and w.creado < now() - interval '40 minutes' then 'vencido' else w.estado end,
           'pedido', w.pedido_id, 'total', w.importe, 'tipo', w.tipo,
           'dia', w.datos ->> 'dia', 'hora', w.datos ->> 'hora', 'mesa', w.datos ->> 'mesa_nombre')
    from public.pagos_web w
   where w.token = left(coalesce(p_token, ''), 64);
$$;
revoke all on function public.web_pago_estado(text) from public;
grant execute on function public.web_pago_estado(text) to anon, authenticated;

-- El aviso al celular dice si ya está pagado.
create or replace function public.tpv_avisos_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  a public.web_avisos;
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  select * into a from public.web_avisos where id = 1;
  if a.ntfy_tema is null or not coalesce(a.pedidos, true) then
    return jsonb_build_object('tema', null, 'avisos', '[]'::jsonb);
  end if;
  -- Datos sueltos: el texto lo arma el TPV (sin nombre ni teléfono del cliente).
  return jsonb_build_object('tema', a.ntfy_tema, 'avisos', coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', p.id, 'dia', to_char(p.dia, 'DD/MM'), 'hora', to_char(p.hora, 'HH24:MI'),
      'cuando', case when p.dia = v_hoy then 'hoy' when p.dia = v_hoy + 1 then 'manana' else 'otro' end,
      'unidades', p.unidades, 'total', p.total, 'comentario', p.comentario is not null, 'mesa', p.mesa, 'pagado', p.pagado,
      'items', (select coalesce(jsonb_agg(jsonb_build_object('cant', i ->> 'cant', 'nombre', i ->> 'nombre', 'extra', i ->> 'extra')), '[]'::jsonb)
                  from jsonb_array_elements(p.items) i)) order by p.creado)
    from public.pedidos_take p
    where p.avisado is null and p.estado <> 'cancelado' and p.creado > now() - interval '6 hours'), '[]'::jsonb));
end;
$$;
revoke all on function public.tpv_avisos_pendientes(text) from public;
grant execute on function public.tpv_avisos_pendientes(text) to anon, authenticated;

-- Al TPV le llega «pagado»: Ágora lo registra con la forma de pago de la web y lo pasa solo a cocina.
create or replace function public.agora_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
  r public.pedidos_take;
  l jsonb;
  pr public.productos;
  v_extra text; v_var text; v_salsa text; v_agora int; v_addin int; v_addins jsonb;
  v_lineas jsonb;
  v_out jsonb := '[]';
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.integraciones set ultimo_uso = now() where nombre = 'agora';
  for r in select * from public.pedidos_take
            where estado <> 'cancelado' and dia >= v_hoy
              and (agora_estado is null or (agora_estado = 'error' and agora_intentos < 5))
            order by (agora_centro is null), creado limit 20 loop
    v_lineas := '[]';
    for l in select * from jsonb_array_elements(r.items) loop
      v_extra := coalesce(l ->> 'extra', '');
      if l ? 'agora_id' then
        v_agora := (l ->> 'agora_id')::int;
        v_addins := coalesce(l -> 'addins', '[]'::jsonb);
        v_salsa := null; v_addin := null;
      else
        select * into pr from public.productos where id = l ->> 'id';
        v_var   := case when lower(v_extra) in ('simple', 'doble') then lower(v_extra) end;
        v_salsa := case when v_extra ilike 'Salsa %' then substr(v_extra, 7) end;
        v_agora := case when v_var = 'doble' then pr.agora_id_doble else pr.agora_id end;
        v_addin := null;
        if v_salsa is not null and pr.agora_salsas is not null then
          select value::int into v_addin from jsonb_each_text(pr.agora_salsas) where lower(key) = lower(v_salsa) limit 1;
        end if;
        v_addins := case when v_addin is not null then jsonb_build_array(jsonb_build_object('id', v_addin, 'nombre', v_salsa, 'precio', 0)) else '[]'::jsonb end;
      end if;
      v_lineas := v_lineas || jsonb_build_object(
        'id', l ->> 'id', 'nombre', l ->> 'nombre', 'extra', nullif(v_extra, ''), 'nota', l ->> 'nota',
        'cant', (l ->> 'cant')::int * case when r.quitar then -1 else 1 end, 'precio', (l ->> 'precio')::numeric,
        'agora_id', v_agora, 'addins', v_addins,
        'agora_salsa', v_addin, 'salsa', v_salsa);
    end loop;
    v_out := v_out || jsonb_build_object(
      'id', r.id, 'creado', r.creado, 'dia', r.dia, 'hora', to_char(r.hora, 'HH24:MI'),
      'nombre', r.nombre, 'telefono', r.telefono, 'comentario', r.comentario,
      'total', case when r.quitar then -r.total else r.total end, 'pagado', r.pagado, 'pago_ref', r.pago_ref,
      'lineas', v_lineas, 'intentos', r.agora_intentos,
      'mesa', r.mesa, 'agora_mesa', (select m.agora_mesa from public.terraza_mesas m where m.numero = r.mesa),
      'agora_centro', r.agora_centro, 'agora_ubicacion', r.agora_ubicacion, 'camarero', r.camarero, 'quitar', r.quitar,
      'centro_nombre', (select x ->> 'nombre' from public.pos_estado e, jsonb_array_elements(e.carta -> 'centros') x
                         where e.id = 1 and (x ->> 'id')::int = r.agora_centro));
  end loop;
  return v_out;
end;
$$;
revoke all on function public.agora_pendientes(text) from public;
grant execute on function public.agora_pendientes(text) to anon, authenticated;

-- ---------------------------------------------------------------
-- 29. Pedidos que llegan con la jornada de Ágora cerrada
-- ---------------------------------------------------------------
-- Antes: 5 intentos seguidos (uno cada 5 s) y quedaba en error. Ahora, si Ágora contesta que la
-- jornada no está abierta, el intento no cuenta y se vuelve a probar cada minuto (durante 6 horas
-- desde que se hizo el pedido): apenas se abre la jornada, entra solo.
alter table public.pedidos_take add column if not exists agora_reintento timestamptz;

create or replace function public.agora_marcar(p_token text, p_id bigint, p_ok boolean, p_numero int default null, p_error text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare v_jornada boolean := not p_ok and coalesce(p_error, '') ilike '%jornada%';
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.pedidos_take set
    agora_estado    = case when p_ok then 'enviado' else 'error' end,
    agora_numero    = case when p_ok then p_numero else agora_numero end,
    agora_error     = case when p_ok then null
                           when v_jornada then 'Esperando que se abra la jornada en Ágora (se reintenta cada minuto)'
                           else left(p_error, 500) end,
    agora_enviado   = case when p_ok then now() else agora_enviado end,
    agora_intentos  = agora_intentos + case when p_ok or (v_jornada and creado > now() - interval '6 hours') then 0 else 1 end,
    agora_reintento = case when v_jornada then now() + interval '1 minute' else null end
  where id = p_id;
end;
$$;
revoke all on function public.agora_marcar(text, bigint, boolean, int, text) from public;
grant execute on function public.agora_marcar(text, bigint, boolean, int, text) to anon, authenticated;

-- Igual que en la parte 28, pero respeta agora_reintento.
create or replace function public.agora_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
  r public.pedidos_take;
  l jsonb;
  pr public.productos;
  v_extra text; v_var text; v_salsa text; v_agora int; v_addin int; v_addins jsonb;
  v_lineas jsonb;
  v_out jsonb := '[]';
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.integraciones set ultimo_uso = now() where nombre = 'agora';
  for r in select * from public.pedidos_take
            where estado <> 'cancelado' and dia >= v_hoy
              and (agora_estado is null or (agora_estado = 'error' and agora_intentos < 5))
              and (agora_reintento is null or agora_reintento <= now())
            order by (agora_centro is null), creado limit 20 loop
    v_lineas := '[]';
    for l in select * from jsonb_array_elements(r.items) loop
      v_extra := coalesce(l ->> 'extra', '');
      if l ? 'agora_id' then
        v_agora := (l ->> 'agora_id')::int;
        v_addins := coalesce(l -> 'addins', '[]'::jsonb);
        v_salsa := null; v_addin := null;
      else
        select * into pr from public.productos where id = l ->> 'id';
        v_var   := case when lower(v_extra) in ('simple', 'doble') then lower(v_extra) end;
        v_salsa := case when v_extra ilike 'Salsa %' then substr(v_extra, 7) end;
        v_agora := case when v_var = 'doble' then pr.agora_id_doble else pr.agora_id end;
        v_addin := null;
        if v_salsa is not null and pr.agora_salsas is not null then
          select value::int into v_addin from jsonb_each_text(pr.agora_salsas) where lower(key) = lower(v_salsa) limit 1;
        end if;
        v_addins := case when v_addin is not null then jsonb_build_array(jsonb_build_object('id', v_addin, 'nombre', v_salsa, 'precio', 0)) else '[]'::jsonb end;
      end if;
      v_lineas := v_lineas || jsonb_build_object(
        'id', l ->> 'id', 'nombre', l ->> 'nombre', 'extra', nullif(v_extra, ''), 'nota', l ->> 'nota',
        'cant', (l ->> 'cant')::int * case when r.quitar then -1 else 1 end, 'precio', (l ->> 'precio')::numeric,
        'agora_id', v_agora, 'addins', v_addins,
        'agora_salsa', v_addin, 'salsa', v_salsa);
    end loop;
    v_out := v_out || jsonb_build_object(
      'id', r.id, 'creado', r.creado, 'dia', r.dia, 'hora', to_char(r.hora, 'HH24:MI'),
      'nombre', r.nombre, 'telefono', r.telefono, 'comentario', r.comentario,
      'total', case when r.quitar then -r.total else r.total end, 'pagado', r.pagado, 'pago_ref', r.pago_ref,
      'lineas', v_lineas, 'intentos', r.agora_intentos,
      'mesa', r.mesa, 'agora_mesa', (select m.agora_mesa from public.terraza_mesas m where m.numero = r.mesa),
      'agora_centro', r.agora_centro, 'agora_ubicacion', r.agora_ubicacion, 'camarero', r.camarero, 'quitar', r.quitar,
      'centro_nombre', (select x ->> 'nombre' from public.pos_estado e, jsonb_array_elements(e.carta -> 'centros') x
                         where e.id = 1 and (x ->> 'id')::int = r.agora_centro));
  end loop;
  return v_out;
end;
$$;
revoke all on function public.agora_pendientes(text) from public;
grant execute on function public.agora_pendientes(text) to anon, authenticated;

-- (Opcional, aparte) Volver a mandar un pedido que ya se quedó sin intentos, por ejemplo el 42:
-- update public.pedidos_take set agora_intentos = 0, agora_reintento = null where id = 42 and agora_estado = 'error';

-- =====================================================================
-- PARTE 30 · Comprobante del pedido por mail (Resend)
-- El cliente puede dejar su email (opcional) al pedir por la web (take away o terraza).
-- Cuando el pedido queda guardado —si paga con tarjeta, recién cuando el banco lo autoriza—
-- Supabase le manda un mail con el pedido, el total y, si pagó online, los datos del pago.
-- No es una factura: la factura simplificada sigue saliendo de Ágora.
-- La clave de Resend vive solo en mail_config (nadie la puede leer desde la web ni el admin).
-- =====================================================================

alter table public.pedidos_take add column if not exists email text;

create table if not exists public.mail_config (
  id          int primary key default 1 check (id = 1),
  activo      boolean not null default false,
  resend_key  text,
  remitente   text not null default 'Terry''s Burgers <pedidos@terrysburgers.com>',
  responder_a text,          -- a dónde va si el cliente contesta el mail (vacío = no contesta a nadie)
  copia       text           -- copia oculta de cada comprobante (opcional)
);
alter table public.mail_config enable row level security;
revoke all on public.mail_config from anon, authenticated;
insert into public.mail_config (id) values (1) on conflict (id) do nothing;

-- Registro de cada mail mandado (para revisar si algo no llegó).
create table if not exists public.mails_enviados (
  id        bigint generated always as identity primary key,
  creado    timestamptz not null default now(),
  pedido_id bigint,
  para      text,
  req       bigint,       -- id de la llamada en pg_net (la respuesta de Resend queda en net._http_response)
  error     text
);
alter table public.mails_enviados enable row level security;
revoke all on public.mails_enviados from anon, authenticated;
grant select on public.mails_enviados to authenticated;
drop policy if exists mails_enviados_admin on public.mails_enviados;
create policy mails_enviados_admin on public.mails_enviados for select to authenticated using (public.es_admin());

-- Email opcional: vacío → null; si está mal escrito, el pedido no se guarda.
create or replace function public._email(p text)
returns text
language plpgsql
immutable
as $$
declare v text := lower(btrim(coalesce(p, '')));
begin
  if v = '' then return null; end if;
  if length(v) > 120 or v !~ '^[a-z0-9._%+''-]+@[a-z0-9.-]+\.[a-z]{2,}$' or v like '%..%' then
    raise exception 'email inválido' using errcode = '22023';
  end if;
  return v;
end;
$$;
revoke all on function public._email(text) from public, anon, authenticated;

create or replace function public._html(t text)
returns text
language sql
immutable
as $$
  select replace(replace(replace(replace(coalesce(t, ''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;');
$$;
revoke all on function public._html(text) from public, anon, authenticated;

-- ---------- El pedido guarda el email ----------
create or replace function public._pedido_take_datos(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy   date := (now() at time zone 'Europe/Madrid')::date;
  v_ahora time := (now() at time zone 'Europe/Madrid')::time;
  v_dia date; v_hora time;
  v_tel text := public._txt(p ->> 'telefono', 30);
  v_l jsonb;
begin
  begin
    v_dia  := (p ->> 'dia')::date;
    v_hora := (p ->> 'hora')::time;
  exception when others then
    raise exception 'datos inválidos' using errcode = '22023';
  end;
  if v_dia is null or v_dia < v_hoy or v_dia > v_hoy + 1 then
    raise exception 'día fuera de rango' using errcode = '22023';
  end if;
  if v_hora is null or extract(minute from v_hora)::int % 15 <> 0
     or not (v_hora between time '13:15' and time '15:30' or v_hora between time '20:15' and time '23:00') then
    raise exception 'horario sin pedidos' using errcode = '22023';
  end if;
  if v_dia = v_hoy and v_hora < v_ahora + interval '30 minutes' then
    raise exception 'horario pasado' using errcode = '22023';
  end if;
  if v_tel is null or v_tel !~ '^[0-9 +().-]{6,30}$' then
    raise exception 'teléfono inválido' using errcode = '22023';
  end if;
  if public._txt(p ->> 'nombre', 80) is null or char_length(public._txt(p ->> 'nombre', 80)) < 2 then
    raise exception 'falta el nombre' using errcode = '22023';
  end if;
  v_l := public._pedido_lineas(p -> 'items', false, v_dia, v_hora);
  if (select count(*) from public.pedidos_take where telefono = v_tel and creado > now() - interval '1 day') >= 5
     or (select count(*) from public.pedidos_take where creado > now() - interval '1 day') >= 300 then
    raise exception 'demasiados pedidos, llamanos' using errcode = '54000';
  end if;
  return jsonb_build_object(
    'dia', v_dia, 'hora', to_char(v_hora, 'HH24:MI'), 'nombre', public._txt(p ->> 'nombre', 80), 'telefono', v_tel,
    'comentario', public._txt(p ->> 'comentario', 500), 'lineas', v_l -> 'lineas',
    'unidades', (v_l ->> 'unidades')::int, 'total', (v_l ->> 'total')::numeric, 'mesa', null, 'email', public._email(p ->> 'email'));
end;
$$;
revoke all on function public._pedido_take_datos(jsonb) from public, anon, authenticated;

-- Terraza: {mesa, codigo, nombre?, comentario?, items}
create or replace function public._pedido_mesa_datos(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_dia  date := (now() at time zone 'Europe/Madrid')::date;
  v_hora time := date_trunc('minute', (now() at time zone 'Europe/Madrid')::time);
  v_m public.terraza_mesas;
  v_l jsonb;
begin
  begin
    select * into v_m from public.terraza_mesas
     where numero = (p ->> 'mesa')::int and codigo = coalesce(p ->> 'codigo', '') and activa;
  exception when others then v_m := null; end;
  if v_m.numero is null then raise exception 'mesa inválida' using errcode = '22023'; end if;
  if not (v_hora between time '12:00' and time '16:30' or v_hora >= time '19:00') then
    raise exception 'terraza cerrada' using errcode = '22023';
  end if;
  if (select count(*) from public.pedidos_take where mesa = v_m.numero and creado > now() - interval '3 hours') >= 15
     or (select count(*) from public.pedidos_take where creado > now() - interval '1 day') >= 300 then
    raise exception 'demasiados pedidos, llamá al camarero' using errcode = '54000';
  end if;
  v_l := public._pedido_lineas(p -> 'items', true, v_dia, v_hora);
  return jsonb_build_object(
    'dia', v_dia, 'hora', to_char(v_hora, 'HH24:MI'),
    'nombre', coalesce(case when char_length(public._txt(p ->> 'nombre', 80)) >= 2 then public._txt(p ->> 'nombre', 80) end, v_m.nombre),
    'telefono', null, 'comentario', public._txt(p ->> 'comentario', 500), 'lineas', v_l -> 'lineas',
    'unidades', (v_l ->> 'unidades')::int, 'total', (v_l ->> 'total')::numeric,
    'mesa', v_m.numero, 'mesa_nombre', v_m.nombre, 'codigo', v_m.codigo, 'email', public._email(p ->> 'email'));
end;
$$;
revoke all on function public._pedido_mesa_datos(jsonb) from public, anon, authenticated;

create or replace function public._pedido_guardar(d jsonb, p_pagado boolean, p_ref text)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare v_pid bigint;
begin
  insert into public.pedidos_take (dia, hora, nombre, telefono, comentario, items, unidades, total, mesa, pagado, pago_ref, email)
  values ((d ->> 'dia')::date, (d ->> 'hora')::time, d ->> 'nombre', d ->> 'telefono', d ->> 'comentario',
          d -> 'lineas', (d ->> 'unidades')::int, (d ->> 'total')::numeric, (d ->> 'mesa')::int, p_pagado, p_ref,
          nullif(d ->> 'email', ''))
  returning id into v_pid;
  return v_pid;
end;
$$;
revoke all on function public._pedido_guardar(jsonb, boolean, text) from public, anon, authenticated;

-- ---------- Armado y envío del mail ----------
create or replace function public._euros(n numeric)
returns text
language sql
immutable
as $$ select replace(to_char(coalesce(n, 0), 'FM999990.00'), '.', ',') || ' €'; $$;
revoke all on function public._euros(numeric) from public, anon, authenticated;

-- Manda el comprobante del pedido p_id. p_para: otra dirección (para probar con un pedido viejo).
create or replace function public._mail_pedido(p_id bigint, p_para text default null)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  c public.mail_config; r public.pedidos_take; w public.pagos_web;
  v_para text; v_hoy date := (now() at time zone 'Europe/Madrid')::date;
  v_cuando text; v_lineas text := ''; v_l jsonb; v_pago text; v_html text; v_asunto text; v_mesa text; v_req bigint;
  v_cel text := 'padding:6px 0;border-bottom:1px solid #eee;font-size:15px;vertical-align:top';
begin
  select * into c from public.mail_config where id = 1;
  if c.id is null or not c.activo or c.resend_key is null then return 'mail apagado'; end if;
  select * into r from public.pedidos_take where id = p_id;
  if r.id is null then return 'no existe el pedido'; end if;
  v_para := public._email(coalesce(p_para, r.email));
  if v_para is null then return 'sin email'; end if;
  if r.pago_ref is not null then select * into w from public.pagos_web where orden = r.pago_ref; end if;

  if r.mesa is not null then
    select nombre into v_mesa from public.terraza_mesas where numero = r.mesa;
    v_cuando := 'Terraza · ' || public._html(coalesce(v_mesa, 'Mesa ' || r.mesa));
  else
    v_cuando := 'Retirás ' || case when r.dia = v_hoy then 'hoy' when r.dia = v_hoy + 1 then 'mañana' else 'el' end
                || ' ' || to_char(r.dia, 'DD/MM') || ' a las <b>' || to_char(r.hora, 'HH24:MI') || '</b>';
  end if;

  for v_l in select * from jsonb_array_elements(r.items) loop
    v_lineas := v_lineas || '<tr><td style="' || v_cel || ';width:34px;font-weight:bold">' || coalesce(v_l ->> 'cant', '1') || '×</td>'
      || '<td style="' || v_cel || '">' || public._html(v_l ->> 'nombre')
      || case when coalesce(v_l ->> 'extra', '') <> '' then '<br><span style="color:#777;font-size:13px">' || public._html(v_l ->> 'extra') || '</span>' else '' end
      || '</td><td style="' || v_cel || ';text-align:right;white-space:nowrap">'
      || public._euros(coalesce((v_l ->> 'cant')::numeric, 1) * coalesce((v_l ->> 'precio')::numeric, 0)) || '</td></tr>';
  end loop;

  v_pago := case
    when r.pagado then
      '<b style="color:#1a7f37">✓ Pagado con tarjeta</b><br><span style="color:#555;font-size:13px">'
      || coalesce(to_char(w.notificado at time zone 'Europe/Madrid', 'DD/MM/YYYY HH24:MI') || ' · ', '')
      || 'Operación ' || public._html(r.pago_ref)
      || coalesce(' · Autorización ' || public._html(w.autorizacion), '') || '</span>'
    when r.mesa is not null then '<b>Se paga al final, al camarero.</b>'
    else '<b>Se paga al retirar, en el local.</b>' end;

  v_asunto := 'Tu pedido nº ' || r.id || ' en Terry''s Burgers' || case when r.pagado then ' · Pagado' else '' end;
  v_html :=
    '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"></head><body style="margin:0;padding:0;background:#f2f2f2;font-family:Helvetica,Arial,sans-serif;color:#111">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f2f2f2;padding:24px 12px"><tr><td align="center">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;background:#fff;border-radius:10px;overflow:hidden">'
    || '<tr><td style="background:#111;padding:20px;text-align:center">'
    || '<img src="https://terrysburgers.com/assets/img/icono/icono-192.png" width="64" height="64" alt="Terry''s Burgers" style="border-radius:12px">'
    || '<div style="color:#fff;font-size:20px;font-weight:bold;margin-top:8px;letter-spacing:1px">TERRY''S BURGERS</div></td></tr>'
    || '<tr><td style="padding:24px 24px 8px">'
    || '<div style="font-size:22px;font-weight:bold">¡Gracias' || coalesce(', ' || public._html(nullif(r.nombre, '')), '') || '!</div>'
    || '<div style="font-size:15px;color:#555;margin-top:4px">Recibimos tu pedido <b style="color:#111">nº ' || r.id || '</b>.</div>'
    || '<div style="margin-top:16px;padding:12px 14px;background:#f6f6f6;border-radius:8px;font-size:15px">' || v_cuando || '</div>'
    || '</td></tr>'
    || '<tr><td style="padding:8px 24px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0">' || v_lineas
    || '<tr><td></td><td style="padding:12px 0 0;font-size:17px;font-weight:bold">Total</td>'
    || '<td style="padding:12px 0 0;font-size:17px;font-weight:bold;text-align:right;white-space:nowrap">' || public._euros(r.total) || '</td></tr>'
    || '</table></td></tr>'
    || '<tr><td style="padding:12px 24px;font-size:15px">' || v_pago || '</td></tr>'
    || case when coalesce(r.comentario, '') <> '' then
         '<tr><td style="padding:0 24px 12px;font-size:14px;color:#555">Comentario: ' || public._html(r.comentario) || '</td></tr>' else '' end
    || '<tr><td style="padding:16px 24px 24px;font-size:13px;color:#777;border-top:1px solid #eee">'
    || 'Terry''s Burgers · Carrer del Taquígraf Garriga 143, 08029 Barcelona<br>'
    || 'Tel. / WhatsApp <a href="tel:+34615351131" style="color:#777">615 35 11 31</a> · '
    || '<a href="https://terrysburgers.com/" style="color:#777">terrysburgers.com</a><br><br>'
    || 'Este correo es el comprobante de tu pedido' || case when r.pagado then ' y de tu pago' else '' end
    || '. No es una factura: si la necesitás, pedila en el local.</td></tr>'
    || '</table></td></tr></table></body></html>';

  select net.http_post(
    url := 'https://api.resend.com/emails',
    body := jsonb_strip_nulls(jsonb_build_object(
      'from', c.remitente, 'to', jsonb_build_array(v_para), 'subject', v_asunto, 'html', v_html,
      'reply_to', nullif(c.responder_a, ''),
      'bcc', case when nullif(c.copia, '') is not null then jsonb_build_array(c.copia) end)),
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || c.resend_key)
  ) into v_req;
  insert into public.mails_enviados (pedido_id, para, req) values (r.id, v_para, v_req);
  return 'enviado';
exception when others then
  begin
    insert into public.mails_enviados (pedido_id, para, error) values (p_id, v_para, sqlerrm);
  exception when others then null; end;
  raise warning 'mail del pedido % no enviado: %', p_id, sqlerrm;   -- nunca frena el pedido
  return 'error: ' || sqlerrm;
end;
$$;
revoke all on function public._mail_pedido(bigint, text) from public, anon, authenticated;

-- Se manda al confirmar la transacción (si pagó con tarjeta, ya con los datos de la autorización).
create or replace function public._mail_pedido_trg()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  perform public._mail_pedido(new.id);
  return null;
end;
$$;
revoke all on function public._mail_pedido_trg() from public, anon, authenticated;

drop trigger if exists pedidos_take_mail on public.pedidos_take;
create constraint trigger pedidos_take_mail after insert on public.pedidos_take
  deferrable initially deferred
  for each row when (new.email is not null)
  execute function public._mail_pedido_trg();

-- =====================================================================
-- PARTE 31 · Mail al local con cada reserva nueva
-- Además del aviso al celular (ntfy, parte 10), cada reserva que entra por la web se manda
-- por mail a la dirección que se guarda en Reservas → Avisos (web_avisos.mail_reservas;
-- nunca en este archivo, que es público). Usa el mismo envío que los comprobantes de pedidos
-- (Resend, mail_config de la parte 30). A diferencia del aviso al celular, el mail sí lleva
-- los datos completos: nombre, teléfono, email y comentario. Si el mail falla, la reserva
-- se guarda igual.
-- =====================================================================

alter table public.web_avisos add column if not exists mail_reservas text;
alter table public.web_avisos drop constraint if exists web_avisos_mail_chk;
alter table public.web_avisos add constraint web_avisos_mail_chk
  check (mail_reservas is null or (char_length(mail_reservas) <= 120
         and mail_reservas ~ '^[A-Za-z0-9._%+''-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$'));

alter table public.mails_enviados add column if not exists reserva_id bigint;
alter table public.mails_enviados add column if not exists asunto text;

-- Manda un mail a la dirección de avisos del local. Devuelve 'enviado', 'mail apagado',
-- 'sin destinatario' o 'error: …'. Nunca lanza un error.
create or replace function public._mail_local(p_asunto text, p_html text, p_responder text default null, p_reserva bigint default null)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare c public.mail_config; v_para text; v_req bigint;
begin
  select * into c from public.mail_config where id = 1;
  if c.id is null or not c.activo or c.resend_key is null then return 'mail apagado'; end if;
  select mail_reservas into v_para from public.web_avisos where id = 1;
  if v_para is null then return 'sin destinatario'; end if;
  select net.http_post(
    url := 'https://api.resend.com/emails',
    body := jsonb_strip_nulls(jsonb_build_object(
      'from', c.remitente, 'to', jsonb_build_array(v_para), 'subject', p_asunto, 'html', p_html,
      'reply_to', nullif(p_responder, ''))),
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || c.resend_key)
  ) into v_req;
  insert into public.mails_enviados (reserva_id, para, req, asunto) values (p_reserva, v_para, v_req, left(p_asunto, 200));
  return 'enviado';
exception when others then
  begin
    insert into public.mails_enviados (reserva_id, para, error, asunto) values (p_reserva, v_para, sqlerrm, left(p_asunto, 200));
  exception when others then null; end;
  raise warning 'mail al local no enviado: %', sqlerrm;
  return 'error: ' || sqlerrm;
end;
$$;
revoke all on function public._mail_local(text, text, text, bigint) from public, anon, authenticated;

-- El mail de una reserva.
create or replace function public._mail_reserva(r public.reservas)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy  date := (now() at time zone 'Europe/Madrid')::date;
  v_dia  text := (array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'])[extract(dow from r.fecha)::int + 1]
                 || ' ' || extract(day from r.fecha)::int || ' de '
                 || (array['enero','febrero','marzo','abril','mayo','junio','julio','agosto','septiembre','octubre','noviembre','diciembre'])[extract(month from r.fecha)::int];
  v_pers text := r.personas || case when r.personas = 1 then ' persona' else ' personas' end;
  v_tel  text := regexp_replace(coalesce(r.telefono, ''), '[^0-9]', '', 'g');
  v_mail text := nullif(btrim(coalesce(r.email, '')), '');
  v_fila text := 'padding:7px 0;border-bottom:1px solid #eee;font-size:15px;vertical-align:top';
  v_asunto text; v_html text;
begin
  if v_tel like '00%' then v_tel := substr(v_tel, 3); end if;
  if length(v_tel) = 9 then v_tel := '34' || v_tel; end if;
  v_asunto := case when r.fecha = v_hoy then 'Reserva nueva para HOY' else 'Reserva nueva' end
              || ' · ' || public._dia_corto(r.fecha) || ' ' || to_char(r.hora, 'HH24:MI') || ' · ' || v_pers || ' · ' || r.nombre;
  v_html :=
    '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"></head><body style="margin:0;padding:0;background:#f2f2f2;font-family:Helvetica,Arial,sans-serif;color:#111">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f2f2f2;padding:24px 12px"><tr><td align="center">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;background:#fff;border-radius:10px;overflow:hidden">'
    || '<tr><td style="background:#111;padding:16px 24px;color:#fff;font-size:18px;font-weight:bold;letter-spacing:1px">TERRY''S BURGERS · RESERVA NUEVA</td></tr>'
    || '<tr><td style="padding:22px 24px 6px">'
    || '<div style="font-size:22px;font-weight:bold;text-transform:capitalize">' || public._html(v_dia) || case when r.fecha = v_hoy then ' · HOY' else '' end || '</div>'
    || '<div style="font-size:20px;margin-top:4px">' || to_char(r.hora, 'HH24:MI') || ' · <b>' || v_pers || '</b></div>'
    || '</td></tr>'
    || '<tr><td style="padding:10px 24px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0">'
    || '<tr><td style="' || v_fila || ';width:110px;color:#777">Nombre</td><td style="' || v_fila || '"><b>' || public._html(r.nombre) || '</b></td></tr>'
    || '<tr><td style="' || v_fila || ';color:#777">Teléfono</td><td style="' || v_fila || '"><a href="tel:' || public._html(r.telefono) || '" style="color:#111">' || public._html(r.telefono) || '</a>'
    || case when length(v_tel) >= 9 then ' · <a href="https://wa.me/' || v_tel || '" style="color:#1a7f37">WhatsApp</a>' else '' end || '</td></tr>'
    || case when v_mail is not null then '<tr><td style="' || v_fila || ';color:#777">Email</td><td style="' || v_fila || '"><a href="mailto:' || public._html(v_mail) || '" style="color:#111">' || public._html(v_mail) || '</a></td></tr>' else '' end
    || case when coalesce(r.comentario, '') <> '' then '<tr><td style="' || v_fila || ';color:#777">Comentario</td><td style="' || v_fila || '">' || public._html(r.comentario) || '</td></tr>' else '' end
    || '<tr><td style="' || v_fila || ';color:#777;border-bottom:0">Estado</td><td style="' || v_fila || ';border-bottom:0">' || public._html(initcap(r.estado)) || '</td></tr>'
    || '</table></td></tr>'
    || '<tr><td style="padding:8px 24px 24px"><a href="https://admin.terrysburgers.com/" style="display:inline-block;background:#111;color:#fff;text-decoration:none;font-weight:bold;font-size:15px;padding:11px 18px;border-radius:8px">Abrir Reservas en el admin</a></td></tr>'
    || '<tr><td style="padding:14px 24px 20px;font-size:12.5px;color:#777;border-top:1px solid #eee">Reserva nº ' || r.id || ' hecha desde terrysburgers.com. Para confirmarla o rechazarla, cambiale el estado en el admin.'
    || case when v_mail is not null then ' Si respondés este mail, la respuesta le llega al cliente.' else '' end || '</td></tr>'
    || '</table></td></tr></table></body></html>';
  return public._mail_local(v_asunto, v_html, v_mail, r.id);
exception when others then
  raise warning 'mail de la reserva % no armado: %', r.id, sqlerrm;
  return 'error: ' || sqlerrm;
end;
$$;
revoke all on function public._mail_reserva(public.reservas) from public, anon, authenticated;

create or replace function public._mail_reserva_trg()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  perform public._mail_reserva(new);
  return null;
exception when others then
  return null;   -- nunca frena la reserva
end;
$$;
revoke all on function public._mail_reserva_trg() from public, anon, authenticated;

drop trigger if exists reservas_mail on public.reservas;
create trigger reservas_mail after insert on public.reservas
  for each row execute function public._mail_reserva_trg();

-- Botón «Probar mail» del admin: manda uno de prueba a la dirección guardada.
create or replace function public.web_probar_mail()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v text;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  v := public._mail_local('Prueba de Terry''s Administración',
    '<div style="font-family:Helvetica,Arial,sans-serif;font-size:16px;color:#111;padding:20px">Si ves este mail, las reservas nuevas te van a llegar a esta dirección. 🍔</div>');
  return jsonb_build_object('estado', v);
end;
$$;
revoke all on function public.web_probar_mail() from public, anon;
grant execute on function public.web_probar_mail() to authenticated;

-- Cómo salió el último mail al local (para avisar en el admin si Resend lo rechazó).
create or replace function public.web_mail_ultimo()
returns jsonb
language plpgsql
security definer
set search_path = public, net
as $$
declare m public.mails_enviados; v_cod int; v_resp text; v_err text;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  select * into m from public.mails_enviados
   where pedido_id is null and (reserva_id is not null or asunto is not null) order by id desc limit 1;
  if m.id is null then return null; end if;
  if m.req is not null then
    begin
      select status_code, left(content, 300), error_msg into v_cod, v_resp, v_err from net._http_response where id = m.req;
    exception when others then null; end;
  end if;
  return jsonb_build_object('creado', m.creado, 'para', m.para, 'asunto', m.asunto, 'error', coalesce(m.error, v_err),
                            'codigo', v_cod, 'respuesta', v_resp);
end;
$$;
revoke all on function public.web_mail_ultimo() from public, anon;
grant execute on function public.web_mail_ultimo() to authenticated;

-- =====================================================================
-- PARTE 32 · Recordatorios de las reservas del día (ntfy)
-- Además del aviso cuando entra la reserva (parte 10), el mismo día llegan al celular:
--   · 5 minutos antes de abrir al mediodía: todas las reservas de hoy (mediodía y noche);
--   · 5 minutos antes de abrir a la noche: las reservas de esa noche;
--   · a la hora de cada reserva: «Reserva ahora».
-- Como los demás avisos, no llevan nombre ni teléfono: solo hora y personas.
-- Lo dispara una tarea de Supabase (pg_cron) cada 5 minutos. Las horas de apertura y el
-- interruptor se cambian en Reservas → Avisos (web_avisos). Cuentan las reservas
-- pendientes y confirmadas; las canceladas y rechazadas no.
-- =====================================================================

create extension if not exists pg_cron with schema pg_catalog;

alter table public.web_avisos add column if not exists recordatorios boolean not null default true;
alter table public.web_avisos add column if not exists abre_mediodia time not null default '13:00';
alter table public.web_avisos add column if not exists abre_noche    time not null default '20:00';

-- Qué recordatorios ya salieron (para no repetirlos) y cuándo corrió la tarea por última vez.
--   'latido'                    última pasada de la tarea
--   'apertura:AAAA-MM-DD:m|n'   resumen de antes de abrir (mediodía / noche)
--   'reserva:<id>'              aviso a la hora de esa reserva
create table if not exists public.reservas_recordatorios (
  clave   text primary key,
  creado  timestamptz not null default now(),
  detalle text
);
alter table public.reservas_recordatorios enable row level security;
revoke all on public.reservas_recordatorios from public, anon, authenticated;

-- Las reservas de un día en texto: cuántas, cuántas personas y la lista por turno
-- (noche = desde las 17:00, igual que en el admin).
create or replace function public._reservas_resumen(p_fecha date, p_solo_noche boolean default false)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  with r as (
    select hora, personas, estado, (hora >= time '17:00') as noche
      from public.reservas
     where fecha = p_fecha and estado in ('pendiente', 'confirmada')
       and (not p_solo_noche or hora >= time '17:00')),
  t as (
    select noche, count(*) as n, sum(personas) as pers,
           string_agg(to_char(hora, 'HH24:MI') || ' · ' || personas || ' p.'
                      || case when estado = 'pendiente' then ' (sin confirmar)' else '' end, E'\n' order by hora) as lista
      from r group by noche)
  select jsonb_build_object(
    'n',        coalesce((select sum(n) from t), 0),
    'personas', coalesce((select sum(pers) from t), 0),
    'texto',    (select string_agg(case when noche then '🌙 Noche' else '☀️ Mediodía' end || ' · ' || pers
                                   || case when pers = 1 then ' persona' else ' personas' end || E'\n' || lista,
                                   E'\n' order by noche) from t));
$$;
revoke all on function public._reservas_resumen(date, boolean) from public, anon, authenticated;

-- La tarea: se llama cada 5 minutos. p_ahora existe para poder probarla con otra hora.
create or replace function public._recordar_reservas(p_ahora timestamptz default now())
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  a        public.web_avisos;
  v_local  timestamp := p_ahora at time zone 'Europe/Madrid';
  v_hoy    date := (p_ahora at time zone 'Europe/Madrid')::date;
  t        record;
  g        record;
  v        jsonb;
  v_abre   timestamp;
  v_hecho  text := '';
begin
  insert into public.reservas_recordatorios (clave, creado) values ('latido', now())
    on conflict (clave) do update set creado = excluded.creado;
  select * into a from public.web_avisos where id = 1;
  if a.ntfy_tema is null then return 'sin avisos al celular'; end if;
  if not coalesce(a.recordatorios, true) then return 'recordatorios apagados'; end if;

  -- 1) Antes de abrir: una sola vez por turno, entre 5 min antes y 10 min después de la apertura.
  for t in select * from (values ('m', a.abre_mediodia), ('n', a.abre_noche)) as x(turno, abre) loop
    v_abre := v_hoy + t.abre;
    if v_local >= v_abre - interval '5 minutes' and v_local < v_abre + interval '10 minutes' then
      insert into public.reservas_recordatorios (clave) values ('apertura:' || v_hoy || ':' || t.turno)
        on conflict (clave) do nothing;
      if found then
        v := public._reservas_resumen(v_hoy, t.turno = 'n');
        if (v ->> 'n')::int > 0 then
          perform public._aviso_ntfy(a.ntfy_tema,
            case when t.turno = 'n' then 'Reservas de esta noche' else 'Reservas de hoy' end
              || ' · ' || (v ->> 'n') || case when (v ->> 'n')::int = 1 then ' reserva' else ' reservas' end
              || ' · ' || (v ->> 'personas') || case when (v ->> 'personas')::int = 1 then ' persona' else ' personas' end,
            v ->> 'texto', 'bell', 4);
          v_hecho := v_hecho || 'apertura ' || t.turno || ': ' || (v ->> 'n') || ' · ';
        end if;
        update public.reservas_recordatorios set detalle = (v ->> 'n') || ' reservas'
         where clave = 'apertura:' || v_hoy || ':' || t.turno;
        delete from public.reservas_recordatorios where creado < now() - interval '40 days' and clave <> 'latido';
      end if;
    end if;
  end loop;

  -- 2) A la hora de la reserva (hasta 10 min después, por si la tarea se atrasó). Un aviso por horario.
  for g in
    select r.hora, count(*) as n, sum(r.personas) as pers, array_agg(r.id) as ids,
           string_agg(r.personas || ' p.', ' + ' order by r.id) as lista,
           bool_or(r.estado = 'pendiente') as pend
      from public.reservas r
     where r.fecha = v_hoy and r.estado in ('pendiente', 'confirmada')
       and (v_hoy + r.hora) <= v_local and (v_hoy + r.hora) > v_local - interval '10 minutes'
       and not exists (select 1 from public.reservas_recordatorios k where k.clave = 'reserva:' || r.id)
     group by r.hora order by r.hora
  loop
    insert into public.reservas_recordatorios (clave, detalle)
      select 'reserva:' || i, to_char(g.hora, 'HH24:MI') from unnest(g.ids) i
      on conflict (clave) do nothing;
    perform public._aviso_ntfy(a.ntfy_tema,
      'Reserva ahora · ' || to_char(g.hora, 'HH24:MI'),
      case when g.n = 1 then g.pers || case when g.pers = 1 then ' persona' else ' personas' end
           else g.n || ' reservas · ' || g.pers || ' personas (' || g.lista || ')' end
        || case when g.pend then ' · sin confirmar' else '' end,
      'alarm_clock', 4);
    v_hecho := v_hecho || 'hora ' || to_char(g.hora, 'HH24:MI') || ': ' || g.n || ' · ';
  end loop;

  return case when v_hecho = '' then 'nada para avisar' else rtrim(v_hecho, ' ·') end;
exception when others then
  raise warning 'recordatorios de reservas: %', sqlerrm;
  return 'error: ' || sqlerrm;
end;
$$;
revoke all on function public._recordar_reservas(timestamptz) from public, anon, authenticated;

-- Botón «Probar recordatorio» del admin: manda ahora el resumen de las reservas de hoy.
create or replace function public.web_probar_recordatorio()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v_tema text; v jsonb;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  select ntfy_tema into v_tema from public.web_avisos where id = 1;
  if v_tema is null then raise exception 'falta activar los avisos al celular' using errcode = '22023'; end if;
  v := public._reservas_resumen((now() at time zone 'Europe/Madrid')::date, false);
  if (v ->> 'n')::int > 0 then
    perform public._aviso_ntfy(v_tema,
      'Prueba · Reservas de hoy · ' || (v ->> 'n') || case when (v ->> 'n')::int = 1 then ' reserva' else ' reservas' end
        || ' · ' || (v ->> 'personas') || case when (v ->> 'personas')::int = 1 then ' persona' else ' personas' end,
      v ->> 'texto', 'bell', 3);
  else
    perform public._aviso_ntfy(v_tema, 'Prueba · Reservas de hoy',
      'Hoy no hay reservas. Cuando haya, acá llega la lista: hora y personas de cada una.', 'bell', 3);
  end if;
  return jsonb_build_object('ok', true, 'reservas', (v ->> 'n')::int);
end;
$$;
revoke all on function public.web_probar_recordatorio() from public, anon;
grant execute on function public.web_probar_recordatorio() to authenticated;

-- Para el admin: si la tarea está programada y cuándo corrió por última vez.
create or replace function public.web_recordatorios_estado()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v_latido timestamptz; v_prog boolean;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  select creado into v_latido from public.reservas_recordatorios where clave = 'latido';
  begin
    select exists (select 1 from cron.job where jobname = 'terrys-recordar-reservas' and active) into v_prog;
  exception when others then v_prog := null; end;
  return jsonb_build_object('latido', v_latido, 'programada', v_prog, 'ahora', now(),
    'ultimos', coalesce((select jsonb_agg(jsonb_build_object('clave', clave, 'creado', creado, 'detalle', detalle) order by creado desc)
                           from (select * from public.reservas_recordatorios where clave <> 'latido' order by creado desc limit 6) u), '[]'::jsonb));
end;
$$;
revoke all on function public.web_recordatorios_estado() from public, anon;
grant execute on function public.web_recordatorios_estado() to authenticated;

-- La tarea programada: cada 5 minutos (la hora de Madrid la calcula la función, así que
-- el cambio de hora de verano/invierno no la afecta). Y una limpieza diaria del historial
-- de pg_cron, para que no crezca sin fin.
do $$
begin
  perform cron.unschedule(jobid) from cron.job where jobname in ('terrys-recordar-reservas', 'terrys-limpiar-cron');
  perform cron.schedule('terrys-recordar-reservas', '*/5 * * * *', 'select public._recordar_reservas()');
  perform cron.schedule('terrys-limpiar-cron', '17 4 * * *',
    'delete from cron.job_run_details where end_time < now() - interval ''7 days''');
end;
$$;

-- Comprobación: tiene que devolver una fila con la tarea «terrys-recordar-reservas».
select jobname, schedule, active from cron.job where jobname like 'terrys-%' order by jobname;

-- =====================================================================
-- PARTE 33 · Stock: productos, cantidades y precios de las facturas
-- De cada factura / albarán / ticket de mercadería se guarda el detalle renglón por renglón
-- (lo lee Claude de los mismos archivos de Drive que alimentan Compras y lo sube con
-- facturas/facturas.py lineas). Con eso la solapa Stock del admin muestra qué se compra,
-- cuánto y a qué precio, y cuándo cambia un precio.
--   stock_facturas   un documento leído (o marcado «sin detalle»: luz, agua, comisiones…)
--   stock_lineas     sus renglones: producto, cantidad, unidad, precio e importe SIN IVA
--   stock_productos  el producto (nombre propio, categoría y unidad, editables en el admin)
--   stock_claves     cómo aparece cada producto en las facturas (proveedor + código, o
--                    proveedor + descripción si no trae código) → producto
-- La relación con la fila de Compras se saca al consultar (mismo archivo de Drive, o mismo
-- importe con fecha a ±5 días), así no importa qué se cargó primero.
-- =====================================================================

create table if not exists public.stock_productos (
  id          bigint generated always as identity primary key,
  empresa     text not null default 'terrys-burgers-sl',
  nombre      text not null check (char_length(nombre) between 1 and 160),
  proveedor   text not null default '',
  categoria   text not null default '',
  unidad      text not null default '',
  nota        text not null default '',
  editado     boolean not null default false,   -- lo cambiaron a mano en el admin: la carga no lo toca
  creado      timestamptz not null default now(),
  actualizado timestamptz not null default now()
);

create table if not exists public.stock_claves (
  clave       text primary key,
  producto_id bigint not null references public.stock_productos(id) on delete cascade
);
create index if not exists stock_claves_producto on public.stock_claves (producto_id);

create table if not exists public.stock_facturas (
  archivo     text primary key,                 -- id del archivo en Drive
  empresa     text not null default 'terrys-burgers-sl',
  ruta        text not null default '',
  link        text not null default '',
  fecha       date not null,
  proveedor   text not null default '',
  numero      text not null default '',
  documento   text not null default '',         -- factura | albaran | ticket
  base        numeric(12,2),                    -- base imponible del documento
  total       numeric(12,2),                    -- total con IVA
  sin_detalle boolean not null default false,   -- no es mercadería: no lleva renglones
  nota        text not null default '',
  creado      timestamptz not null default now(),
  actualizado timestamptz not null default now()
);
create index if not exists stock_facturas_fecha on public.stock_facturas (empresa, fecha);

create table if not exists public.stock_lineas (
  id          bigint generated always as identity primary key,
  archivo     text not null references public.stock_facturas(archivo) on delete cascade on update cascade,
  n           int not null,
  producto_id bigint not null references public.stock_productos(id),
  codigo      text,
  descripcion text not null,
  cantidad    numeric(12,3) not null,
  unidad      text not null default '',
  precio      numeric(14,4) not null,           -- por unidad, sin IVA, con el descuento aplicado
  importe     numeric(12,2) not null,           -- sin IVA
  iva         numeric(5,2),
  nota        text not null default ''
);
create index if not exists stock_lineas_archivo on public.stock_lineas (archivo);
create index if not exists stock_lineas_producto on public.stock_lineas (producto_id);

alter table public.stock_productos enable row level security;
alter table public.stock_claves    enable row level security;
alter table public.stock_facturas  enable row level security;
alter table public.stock_lineas    enable row level security;
revoke all on public.stock_productos, public.stock_claves, public.stock_facturas, public.stock_lineas from public, anon, authenticated;
grant select on public.stock_productos, public.stock_claves, public.stock_facturas, public.stock_lineas to authenticated;
grant update (nombre, categoria, unidad, nota, editado, actualizado) on public.stock_productos to authenticated;
grant delete on public.stock_facturas to authenticated;      -- «Quitar detalle» en el admin (se lleva sus renglones)

drop policy if exists stock_productos_admin on public.stock_productos;
create policy stock_productos_admin on public.stock_productos for all to authenticated using (public.es_admin()) with check (public.es_admin());
drop policy if exists stock_claves_admin on public.stock_claves;
create policy stock_claves_admin on public.stock_claves for all to authenticated using (public.es_admin()) with check (public.es_admin());
drop policy if exists stock_facturas_admin on public.stock_facturas;
create policy stock_facturas_admin on public.stock_facturas for all to authenticated using (public.es_admin()) with check (public.es_admin());
drop policy if exists stock_lineas_admin on public.stock_lineas;
create policy stock_lineas_admin on public.stock_lineas for all to authenticated using (public.es_admin()) with check (public.es_admin());

-- Cómo se reconoce un producto en las facturas: proveedor + código; sin código, proveedor + descripción.
create or replace function public._stock_clave(p_proveedor text, p_codigo text, p_descripcion text)
returns text language sql immutable as $$
  select public._sin_acentos(btrim(coalesce(p_proveedor, ''))) || '|' ||
         case when nullif(btrim(coalesce(p_codigo, '')), '') is not null then 'c:' || upper(btrim(p_codigo))
              else 'd:' || regexp_replace(public._sin_acentos(btrim(coalesce(p_descripcion, ''))), '\s+', ' ', 'g') end;
$$;

-- Sube (o vuelve a subir, reemplazando) el detalle de un documento.
-- p_datos: {archivo, link, ruta, fecha, proveedor, numero, documento, base, total, nota,
--           sin_detalle: true  (sin renglones)   o
--           lineas: [{codigo, descripcion, nombre, categoria, cantidad, unidad, precio, importe, iva, nota}]}
create or replace function public.subir_lineas(p_token text, p_datos jsonb, p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_archivo text := nullif(btrim(p_datos ->> 'archivo'), '');
  v_prov    text := btrim(coalesce(p_datos ->> 'proveedor', ''));
  v_sin     boolean := coalesce((p_datos ->> 'sin_detalle')::boolean, false);
  v_fecha   date;
  v_base    numeric(12,2);
  v_total   numeric(12,2);
  l         record;
  v_clave   text;
  v_pid     bigint;
  v_desc    text;
  v_cant    numeric;
  v_imp     numeric;
  v_precio  numeric;
  v_n       int := 0;
  v_nuevos  int := 0;
  v_suma    numeric := 0;
begin
  if not public._token_valido('facturas', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  begin
    v_fecha := (p_datos ->> 'fecha')::date;
    v_base  := nullif(p_datos ->> 'base', '')::numeric;
    v_total := nullif(p_datos ->> 'total', '')::numeric;
  exception when others then
    raise exception 'datos inválidos: fecha, base o total' using errcode = '22023';
  end;
  if v_archivo is null or v_fecha is null then
    raise exception 'datos inválidos: hacen falta archivo y fecha' using errcode = '22023';
  end if;
  if not v_sin and (v_prov = '' or jsonb_typeof(p_datos -> 'lineas') <> 'array' or jsonb_array_length(p_datos -> 'lineas') = 0) then
    raise exception 'datos inválidos: hacen falta proveedor y lineas (o sin_detalle)' using errcode = '22023';
  end if;

  insert into public.stock_facturas (archivo, empresa, ruta, link, fecha, proveedor, numero, documento, base, total, sin_detalle, nota)
  values (v_archivo, p_empresa, coalesce(p_datos ->> 'ruta', ''), coalesce(p_datos ->> 'link', ''), v_fecha, v_prov,
          coalesce(p_datos ->> 'numero', ''), coalesce(p_datos ->> 'documento', ''), v_base, v_total, v_sin, coalesce(p_datos ->> 'nota', ''))
  on conflict (archivo) do update
    set ruta = excluded.ruta, link = excluded.link, fecha = excluded.fecha, proveedor = excluded.proveedor, numero = excluded.numero,
        documento = excluded.documento, base = excluded.base, total = excluded.total, sin_detalle = excluded.sin_detalle,
        nota = excluded.nota, actualizado = now();

  delete from public.stock_lineas where archivo = v_archivo;

  if not v_sin then
    for l in select x, n from jsonb_array_elements(p_datos -> 'lineas') with ordinality as t(x, n) loop
      v_desc := btrim(coalesce(l.x ->> 'descripcion', ''));
      begin
        v_cant   := (l.x ->> 'cantidad')::numeric;
        v_imp    := (l.x ->> 'importe')::numeric;
        v_precio := nullif(l.x ->> 'precio', '')::numeric;
      exception when others then
        raise exception 'renglón %: cantidad, precio o importe no son números', l.n using errcode = '22023';
      end;
      if v_desc = '' or v_cant is null or v_imp is null then
        raise exception 'renglón %: faltan descripción, cantidad o importe', l.n using errcode = '22023';
      end if;
      if v_precio is null then v_precio := case when v_cant <> 0 then round(v_imp / v_cant, 4) else 0 end; end if;

      v_clave := public._stock_clave(v_prov, l.x ->> 'codigo', v_desc);
      select producto_id into v_pid from public.stock_claves where clave = v_clave;
      if v_pid is null then
        insert into public.stock_productos (empresa, nombre, proveedor, categoria, unidad)
        values (p_empresa, left(coalesce(nullif(btrim(l.x ->> 'nombre'), ''), v_desc), 160), v_prov,
                btrim(coalesce(l.x ->> 'categoria', '')), btrim(coalesce(l.x ->> 'unidad', '')))
        returning id into v_pid;
        insert into public.stock_claves (clave, producto_id) values (v_clave, v_pid);
        v_nuevos := v_nuevos + 1;
      else
        -- completa lo que esté vacío; lo que se editó a mano no se toca
        update public.stock_productos
           set categoria = case when categoria = '' then btrim(coalesce(l.x ->> 'categoria', '')) else categoria end,
               unidad    = case when unidad = '' then btrim(coalesce(l.x ->> 'unidad', '')) else unidad end
         where id = v_pid and not editado and (categoria = '' or unidad = '');
      end if;

      insert into public.stock_lineas (archivo, n, producto_id, codigo, descripcion, cantidad, unidad, precio, importe, iva, nota)
      values (v_archivo, l.n, v_pid, nullif(btrim(coalesce(l.x ->> 'codigo', '')), ''), v_desc, v_cant,
              btrim(coalesce(l.x ->> 'unidad', '')), v_precio, v_imp, nullif(l.x ->> 'iva', '')::numeric, coalesce(l.x ->> 'nota', ''));
      v_n := v_n + 1; v_suma := v_suma + v_imp;
    end loop;
  end if;

  -- productos que quedaron sin ningún renglón (por una lectura corregida) y que nadie tocó
  delete from public.stock_productos p
   where p.empresa = p_empresa and not p.editado
     and not exists (select 1 from public.stock_lineas s where s.producto_id = p.id);

  return jsonb_build_object('estado', case when v_sin then 'sin_detalle' else 'ok' end, 'lineas', v_n, 'productos_nuevos', v_nuevos,
                            'suma', round(v_suma, 2), 'base', v_base,
                            'diferencia', case when v_base is null or v_sin then null else round(v_suma - v_base, 2) end);
end;
$$;
revoke all on function public.subir_lineas(text, jsonb, text) from public;
grant execute on function public.subir_lineas(text, jsonb, text) to anon, authenticated;

-- Para la herramienta de carga: qué archivos ya tienen detalle y qué proveedores existen.
create or replace function public.stock_estado(p_token text, p_archivos text[])
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public._token_valido('facturas', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  return jsonb_build_object(
    'archivos', coalesce((
      select jsonb_object_agg(f.archivo, jsonb_build_object('sin_detalle', f.sin_detalle,
               'lineas', (select count(*) from public.stock_lineas s where s.archivo = f.archivo)))
        from public.stock_facturas f where f.archivo = any(p_archivos)), '{}'::jsonb),
    'proveedores', coalesce((select jsonb_agg(distinct proveedor) from public.stock_productos where proveedor <> ''), '[]'::jsonb));
end;
$$;
revoke all on function public.stock_estado(text, text[]) from public;
grant execute on function public.stock_estado(text, text[]) to anon, authenticated;

-- Todo lo que necesita la solapa Stock, en una sola llamada (sin el tope de 1000 filas).
-- p_desde: desde qué fecha (por defecto, los últimos 24 meses).
create or replace function public.stock_datos(p_desde date default null, p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_desde date := coalesce(p_desde, (now() - interval '24 months')::date);
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  return jsonb_build_object(
    'desde', v_desde,
    'productos', coalesce((
      select jsonb_agg(jsonb_build_object('id', p.id, 'nombre', p.nombre, 'proveedor', p.proveedor, 'categoria', p.categoria,
                                          'unidad', p.unidad, 'nota', p.nota) order by p.id)
        from public.stock_productos p where p.empresa = p_empresa), '[]'::jsonb),
    'facturas', coalesce((
      select jsonb_agg(jsonb_build_object('archivo', f.archivo, 'fecha', f.fecha, 'proveedor', f.proveedor, 'numero', f.numero,
               'documento', f.documento, 'base', f.base, 'total', f.total, 'link', f.link, 'ruta', f.ruta,
               'sin_detalle', f.sin_detalle, 'nota', f.nota,
               'mov', (select m.id from public.movimientos m
                        where m.empresa = p_empresa
                          and (m.archivo = f.archivo
                               or (f.total is not null and m.egreso = f.total and m.fecha between f.fecha - 5 and f.fecha + 5))
                        order by (m.archivo = f.archivo) desc nulls last, abs(m.fecha - f.fecha), m.id limit 1))
             order by f.fecha, f.archivo)
        from public.stock_facturas f where f.empresa = p_empresa and f.fecha >= v_desde), '[]'::jsonb),
    'lineas', coalesce((
      select jsonb_agg(jsonb_build_object('id', s.id, 'a', s.archivo, 'p', s.producto_id, 'f', f.fecha, 'cod', s.codigo, 'd', s.descripcion,
               'c', s.cantidad, 'u', s.unidad, 'pr', s.precio, 'i', s.importe, 'iva', s.iva, 'nota', s.nota) order by f.fecha, s.archivo, s.n)
        from public.stock_lineas s join public.stock_facturas f on f.archivo = s.archivo
       where f.empresa = p_empresa and f.fecha >= v_desde), '[]'::jsonb),
    -- filas de Compras con factura adjunta que todavía no tienen detalle ni están marcadas «sin detalle»
    'sin_leer', coalesce((
      select jsonb_agg(jsonb_build_object('id', m.id, 'fecha', m.fecha, 'hacia', m.hacia, 'detalle', m.detalle, 'egreso', m.egreso) order by m.fecha, m.id)
        from public.movimientos m
       where m.empresa = p_empresa and m.archivo is not null and coalesce(m.egreso, 0) > 0 and m.fecha >= v_desde
         and not exists (select 1 from public.stock_facturas f
                          where f.archivo = m.archivo
                             or (f.empresa = p_empresa and f.total is not null and f.total = m.egreso and f.fecha between m.fecha - 5 and m.fecha + 5))), '[]'::jsonb));
end;
$$;
revoke all on function public.stock_datos(date, text) from public, anon;
grant execute on function public.stock_datos(date, text) to authenticated;

-- Une dos productos que son el mismo (p_de desaparece; sus compras y sus claves pasan a p_a).
create or replace function public.stock_unir(p_de bigint, p_a bigint)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v_n int;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  if p_de is null or p_a is null or p_de = p_a
     or not exists (select 1 from public.stock_productos where id = p_de)
     or not exists (select 1 from public.stock_productos where id = p_a) then
    raise exception 'productos no válidos' using errcode = '22023';
  end if;
  update public.stock_lineas set producto_id = p_a where producto_id = p_de;
  get diagnostics v_n = row_count;
  update public.stock_claves set producto_id = p_a where producto_id = p_de;
  delete from public.stock_productos where id = p_de;
  update public.stock_productos set editado = true, actualizado = now() where id = p_a;
  return jsonb_build_object('ok', true, 'renglones', v_n);
end;
$$;
revoke all on function public.stock_unir(bigint, bigint) from public, anon;
grant execute on function public.stock_unir(bigint, bigint) to authenticated;

-- =====================================================================
-- PARTE 34 · Reservas: cambiar el estado desde update.terrysburgers.com
--             y aviso al celular que abre la reserva
-- · chequeos_reservas() ahora trae también las canceladas y rechazadas (la página
--   las muestra aparte, plegadas) para poder volver atrás un cambio.
-- · chequeos_reserva_estado(id, estado): el usuario de caja (o admin) cambia el
--   estado. Caja, solo de reservas de ayer en adelante. Queda anotado quién y cuándo.
-- · El aviso de ntfy de cada reserva nueva, al tocarlo, abre esa reserva en
--   update.terrysburgers.com (con el botón de WhatsApp para confirmarla). En ntfy
--   sigue sin ir nombre ni teléfono: solo el número interno de la reserva.
-- =====================================================================

alter table public.reservas add column if not exists estado_por text;

-- 1) Las reservas para la página (de hoy en adelante, todas).
create or replace function public.chequeos_reservas(p_dias int default 30)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  hoy date := (now() at time zone 'Europe/Madrid')::date;
  r   jsonb;
begin
  if not public.premios_es_staff() then raise exception 'Sin permiso'; end if;
  if to_regclass('public.reservas') is null then return '[]'::jsonb; end if;
  execute $q$
    select coalesce(jsonb_agg(jsonb_build_object(
        'id', id, 'fecha', fecha, 'hora', to_char(hora, 'HH24:MI'), 'personas', personas,
        'nombre', nombre, 'telefono', telefono, 'comentario', comentario, 'estado', estado,
        'nota', nota, 'creada', creada, 'actualizada', actualizada, 'estado_por', estado_por)
        order by fecha, hora, id), '[]'::jsonb)
      from public.reservas
     where fecha between $1 and $1 + $2
  $q$ into r using hoy, least(greatest(coalesce(p_dias, 30), 1), 90);
  return r;
end $$;
revoke execute on function public.chequeos_reservas(int) from public, anon;
grant  execute on function public.chequeos_reservas(int) to authenticated;

-- 2) Cambiar el estado.
create or replace function public.chequeos_reserva_estado(p_id bigint, p_estado text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  hoy   date := (now() at time zone 'Europe/Madrid')::date;
  quien text := coalesce(auth.jwt() ->> 'email', 'caja');
  r     public.reservas;
begin
  if not public.premios_es_staff() then raise exception 'Sin permiso' using errcode = '42501'; end if;
  if p_estado not in ('pendiente', 'confirmada', 'rechazada', 'cancelada') then
    raise exception 'Estado no válido' using errcode = '22023';
  end if;
  select * into r from public.reservas where id = p_id for update;
  if not found then raise exception 'No existe esa reserva' using errcode = 'P0002'; end if;
  if r.fecha < hoy - 1 and not coalesce(public.premios_es_admin(), false) then
    raise exception 'Esa reserva ya pasó: cambiala desde Administración' using errcode = '42501';
  end if;
  update public.reservas
     set estado = p_estado, actualizada = now(),
         estado_por = left(quien, 120)
   where id = p_id
   returning * into r;
  return jsonb_build_object('id', r.id, 'estado', r.estado, 'actualizada', r.actualizada, 'estado_por', r.estado_por);
end $$;
revoke execute on function public.chequeos_reserva_estado(bigint, text) from public, anon;
grant  execute on function public.chequeos_reserva_estado(bigint, text) to authenticated;

-- 3) Aviso ntfy con dirección propia al tocarlo (sin dirección, sigue abriendo el admin).
drop function if exists public._aviso_ntfy(text, text, text, text, int);
create or replace function public._aviso_ntfy(p_tema text, p_titulo text, p_mensaje text, p_tag text,
                                              p_prioridad int default 3, p_click text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_token text;
begin
  if p_tema is null then return; end if;
  select ntfy_token into v_token from public.web_avisos where id = 1;
  perform net.http_post(
    url  := 'https://ntfy.sh/',
    body := jsonb_build_object(
      'topic', p_tema, 'title', p_titulo, 'message', p_mensaje,
      'tags', jsonb_build_array(p_tag), 'priority', p_prioridad,
      'click', coalesce(p_click, 'https://admin.terrysburgers.com/')),
    headers := case when v_token is null then '{"Content-Type": "application/json"}'::jsonb
                    else jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || v_token) end);
exception when others then
  raise warning 'aviso ntfy no enviado: %', sqlerrm;   -- nunca frena la reserva ni el pedido
end;
$$;
revoke all on function public._aviso_ntfy(text, text, text, text, int, text) from public, anon, authenticated;

-- El aviso de reserva nueva abre la reserva en update.terrysburgers.com.
create or replace function public.web_avisar()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  a public.web_avisos;
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  select * into a from public.web_avisos where id = 1;
  if a.ntfy_tema is null then return new; end if;
  if tg_table_name = 'reservas' and a.reservas then
    perform public._aviso_ntfy(a.ntfy_tema,
      case when new.fecha = v_hoy then 'Reserva nueva para HOY' else 'Reserva nueva' end,
      public._dia_corto(new.fecha) || ' · ' || to_char(new.hora, 'HH24:MI') || ' · ' ||
        new.personas || case when new.personas = 1 then ' persona' else ' personas' end ||
        E'\nTocá para abrirla y confirmar por WhatsApp',
      'hamburger', case when new.fecha = v_hoy then 5 else 4 end,
      'https://update.terrysburgers.com/?reserva=' || new.id);
  elsif tg_table_name = 'eventos_consultas' and a.consultas then
    perform public._aviso_ntfy(a.ntfy_tema, 'Consulta de evento',
      case new.tipo when 'privado' then 'Evento privado' when 'catering' then 'Catering' else 'Otra consulta' end ||
        coalesce(' · ' || public._dia_corto(new.fecha), '') ||
        coalesce(' · ' || new.personas || ' personas', ''),
      'tada', 4);
  elsif tg_table_name = 'pedidos_take' and a.pedidos then
    perform public._aviso_ntfy(a.ntfy_tema,
      case when new.dia = v_hoy then 'Pedido take away para HOY' else 'Pedido take away' end,
      public._dia_corto(new.dia) || ' · retira ' || to_char(new.hora, 'HH24:MI') || ' · ' ||
        new.unidades || case when new.unidades = 1 then ' producto' else ' productos' end || ' · ' ||
        replace(to_char(new.total, 'FM9990.00'), '.', ',') || ' €',
      'takeout_box', 5);
  end if;
  return new;
end;
$$;
revoke all on function public.web_avisar() from public, anon, authenticated;

-- =====================================================================
-- PARTE 35 · El cliente cancela su reserva desde un link
-- · Cada reserva tiene un código propio, difícil de adivinar (reservas.codigo).
-- · El WhatsApp de confirmación (admin y update.terrysburgers.com) lleva el link
--   https://terrysburgers.com/cancelar/?c=<código>.
-- · web_reserva_ver(código): la página muestra la reserva (solo el primer nombre,
--   día, hora, personas y estado; nunca teléfono ni email).
-- · web_cancelar_reserva(código): la pasa a «cancelada» si estaba pendiente o
--   confirmada y todavía no llegó su hora. Queda estado_por = 'cliente (web)'.
--   Avisa al local: ntfy (sin nombre ni teléfono, abre la reserva en update) y mail
--   (con los datos completos, a la dirección de Reservas → Avisos).
-- =====================================================================

-- 1) Código por reserva: 10 caracteres sin letras que se confunden (sin 0/O, 1/I).
create or replace function public._codigo_reserva()
returns text
language plpgsql
volatile
set search_path = public
as $$
declare
  abc constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  b bytea := extensions.gen_random_bytes(10);
  s text := '';
begin
  for i in 0..9 loop
    s := s || substr(abc, (get_byte(b, i) % 32) + 1, 1);
  end loop;
  return s;
end;
$$;

alter table public.reservas add column if not exists codigo text;
update public.reservas set codigo = public._codigo_reserva() where codigo is null;
alter table public.reservas alter column codigo set default public._codigo_reserva();
create unique index if not exists reservas_codigo_uq on public.reservas (codigo);

-- 2) Ver la reserva desde la página de cancelar.
create or replace function public._reserva_publica(r public.reservas)
returns jsonb
language sql
stable
set search_path = public
as $$
  select jsonb_build_object(
    'nombre', split_part(btrim(r.nombre), ' ', 1),
    'fecha', r.fecha,
    'hora', to_char(r.hora, 'HH24:MI'),
    'personas', r.personas,
    'estado', r.estado,
    'puede_cancelar', r.estado in ('pendiente', 'confirmada')
                      and (r.fecha + r.hora) > (now() at time zone 'Europe/Madrid'));
$$;
revoke all on function public._reserva_publica(public.reservas) from public, anon, authenticated;

create or replace function public.web_reserva_ver(p_codigo text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare r public.reservas;
begin
  if p_codigo is null or p_codigo !~ '^[A-Z0-9]{10}$' then
    raise exception 'código inválido' using errcode = '22023';
  end if;
  select * into r from public.reservas where codigo = p_codigo;
  if not found then raise exception 'no existe' using errcode = 'P0002'; end if;
  return public._reserva_publica(r);
end;
$$;
revoke all on function public.web_reserva_ver(text) from public;
grant execute on function public.web_reserva_ver(text) to anon, authenticated;

-- 3) Cancelar.
create or replace function public.web_cancelar_reserva(p_codigo text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  r     public.reservas;
  a     public.web_avisos;
  v_dia text;
  v_pers text;
  v_mail text;
begin
  if p_codigo is null or p_codigo !~ '^[A-Z0-9]{10}$' then
    raise exception 'código inválido' using errcode = '22023';
  end if;
  select * into r from public.reservas where codigo = p_codigo for update;
  if not found then raise exception 'no existe' using errcode = 'P0002'; end if;
  if not (public._reserva_publica(r) ->> 'puede_cancelar')::boolean then
    return public._reserva_publica(r);          -- ya cancelada, rechazada o pasada: no cambia nada
  end if;

  update public.reservas
     set estado = 'cancelada', actualizada = now(), estado_por = 'cliente (web)'
   where id = r.id
   returning * into r;

  -- Avisos al local (si fallan, la cancelación queda igual).
  begin
    v_pers := r.personas || case when r.personas = 1 then ' persona' else ' personas' end;
    select * into a from public.web_avisos where id = 1;
    if a.ntfy_tema is not null and coalesce(a.reservas, true) then
      perform public._aviso_ntfy(a.ntfy_tema, 'Reserva CANCELADA por el cliente',
        public._dia_corto(r.fecha) || ' · ' || to_char(r.hora, 'HH24:MI') || ' · ' || v_pers,
        'x', 4, 'https://update.terrysburgers.com/?reserva=' || r.id);
    end if;
    v_dia := (array['domingo','lunes','martes','miércoles','jueves','viernes','sábado'])[extract(dow from r.fecha)::int + 1]
             || ' ' || extract(day from r.fecha)::int || ' de '
             || (array['enero','febrero','marzo','abril','mayo','junio','julio','agosto','septiembre','octubre','noviembre','diciembre'])[extract(month from r.fecha)::int];
    v_mail := nullif(btrim(coalesce(r.email, '')), '');
    perform public._mail_local(
      'Reserva CANCELADA por el cliente · ' || public._dia_corto(r.fecha) || ' ' || to_char(r.hora, 'HH24:MI') || ' · ' || v_pers || ' · ' || r.nombre,
      '<!doctype html><html><head><meta charset="utf-8"></head><body style="margin:0;padding:24px 12px;background:#f2f2f2;font-family:Helvetica,Arial,sans-serif;color:#111">'
      || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center">'
      || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;background:#fff;border-radius:10px;overflow:hidden">'
      || '<tr><td style="background:#b42318;padding:16px 24px;color:#fff;font-size:18px;font-weight:bold;letter-spacing:1px">RESERVA CANCELADA POR EL CLIENTE</td></tr>'
      || '<tr><td style="padding:22px 24px 6px"><div style="font-size:22px;font-weight:bold;text-transform:capitalize">' || public._html(v_dia) || '</div>'
      || '<div style="font-size:20px;margin-top:4px">' || to_char(r.hora, 'HH24:MI') || ' · <b>' || v_pers || '</b></div></td></tr>'
      || '<tr><td style="padding:10px 24px 4px;font-size:15px"><b>' || public._html(r.nombre) || '</b> · <a href="tel:' || public._html(r.telefono) || '" style="color:#111">' || public._html(r.telefono) || '</a></td></tr>'
      || '<tr><td style="padding:14px 24px 22px;font-size:13px;color:#777">Reserva nº ' || r.id || '. La canceló desde el link del WhatsApp de confirmación; ya figura como Cancelada en el admin y en el iPad.</td></tr>'
      || '</table></td></tr></table></body></html>',
      v_mail, r.id);
  exception when others then
    raise warning 'aviso de cancelación de la reserva % no enviado: %', r.id, sqlerrm;
  end;

  return public._reserva_publica(r);
end;
$$;
revoke all on function public.web_cancelar_reserva(text) from public;
grant execute on function public.web_cancelar_reserva(text) to anon, authenticated;

-- 4) La página del iPad (update.terrysburgers.com) también recibe el código, para el link.
create or replace function public.chequeos_reservas(p_dias int default 30)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  hoy date := (now() at time zone 'Europe/Madrid')::date;
  r   jsonb;
begin
  if not public.premios_es_staff() then raise exception 'Sin permiso'; end if;
  if to_regclass('public.reservas') is null then return '[]'::jsonb; end if;
  execute $q$
    select coalesce(jsonb_agg(jsonb_build_object(
        'id', id, 'fecha', fecha, 'hora', to_char(hora, 'HH24:MI'), 'personas', personas,
        'nombre', nombre, 'telefono', telefono, 'comentario', comentario, 'estado', estado,
        'nota', nota, 'creada', creada, 'actualizada', actualizada, 'estado_por', estado_por,
        'codigo', codigo)
        order by fecha, hora, id), '[]'::jsonb)
      from public.reservas
     where fecha between $1 and $1 + $2
  $q$ into r using hoy, least(greatest(coalesce(p_dias, 30), 1), 90);
  return r;
end $$;
revoke execute on function public.chequeos_reservas(int) from public, anon;
grant  execute on function public.chequeos_reservas(int) to authenticated;

-- Comprobación: tiene que devolver 0 (todas las reservas con código).
select count(*) as reservas_sin_codigo from public.reservas where codigo is null;

-- =====================================================================
-- PARTE 36 · Personal: turnos, fichajes y sueldos (antes Terry's Horarios) en el admin
-- · Todo lo que antes pedía el PIN del dueño (planificar, sueldos, editar fichajes,
--   empleados, festivos, alarmas, dispositivos) se hace desde la solapa Personal,
--   con el usuario del admin (es_admin: lista + código de la app).
-- · La pantalla de fichaje sigue en horarios.terrysburgers.com: entra con un dispositivo
--   aceptado y cada empleado ficha con su PIN, igual que antes.
-- · Un dispositivo nuevo queda «pendiente» con un código de 4 caracteres hasta que se acepta
--   en Personal → Ajustes → Dispositivos (ya no hay PIN de dueño).
-- · Las tablas llevan el prefijo hr_ y nadie las lee directo: todo pasa por funciones.
-- Se puede correr las veces que haga falta: no borra datos.
-- =====================================================================

create table if not exists public.hr_config (
  id         int primary key default 1 check (id = 1),
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create table if not exists public.hr_turnos (
  fecha      date not null,
  emp        text not null,
  shift      text not null check (shift in ('m','n')),
  entry      jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (fecha, emp, shift)
);
create table if not exists public.hr_ajustes_mes (
  mes   text not null,
  emp   text not null,
  min   int not null default 0,
  extra numeric not null default 0,
  nota  text not null default '',
  primary key (mes, emp)
);
create table if not exists public.hr_fotos (
  id         uuid primary key default gen_random_uuid(),
  data       text not null,
  created_at timestamptz not null default now()
);
create table if not exists public.hr_dispositivos (
  id             int generated always as identity primary key,
  token          uuid not null unique,
  nombre         text not null default '',
  codigo         text not null default '',
  estado         text not null default 'pendiente' check (estado in ('pendiente','aceptado')),
  autorizado_por text not null default '',
  agente         text,
  created_at     timestamptz not null default now(),
  aceptado       timestamptz,
  last_seen      timestamptz not null default now()
);
create table if not exists public.hr_registro (
  id        bigint generated always as identity primary key,
  ts        timestamptz not null default now(),
  quien     text not null default '',
  accion    text not null,
  detalle   jsonb,
  origen_id bigint unique          -- id en la base vieja de Horarios (solo lo copiado)
);
create index if not exists hr_registro_ts on public.hr_registro (ts desc);

alter table public.hr_config       enable row level security;
alter table public.hr_turnos       enable row level security;
alter table public.hr_ajustes_mes  enable row level security;
alter table public.hr_fotos        enable row level security;
alter table public.hr_dispositivos enable row level security;
alter table public.hr_registro     enable row level security;
revoke all on public.hr_config, public.hr_turnos, public.hr_ajustes_mes, public.hr_fotos,
              public.hr_dispositivos, public.hr_registro from anon, authenticated;

-- ---------- ayudas internas ----------
create or replace function public._hr_cfg() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce((select data from public.hr_config where id = 1), '{}'::jsonb)
$$;

-- Nombre de quien está en el admin (admin_usuarios.nombre, o lo de antes de la @ del email).
create or replace function public._hr_quien() returns text
language sql stable security definer set search_path = public as $$
  select coalesce(
    nullif((select u.nombre from public.admin_usuarios u where lower(u.email) = lower(coalesce(auth.jwt() ->> 'email', '')) limit 1), ''),
    nullif(split_part(coalesce(auth.jwt() ->> 'email', ''), '@', 1), ''),
    'admin')
$$;

create or replace function public._hr_log(p_accion text, p_detalle jsonb) returns void
language sql security definer set search_path = public as $$
  insert into public.hr_registro (quien, accion, detalle) values (public._hr_quien(), p_accion, p_detalle)
$$;

create or replace function public._hr_sin_permiso() returns jsonb
language sql immutable as $$
  select jsonb_build_object('ok', false, 'code', 'perm', 'error', 'Sin permiso: entrá al admin con tu usuario y el código de la app.')
$$;

create or replace function public._hr_emp_pin(p_emp text) returns text
language sql stable security definer set search_path = public as $$
  select coalesce((select e->>'pin' from jsonb_array_elements(coalesce(public._hr_cfg()->'empleados','[]'::jsonb)) e where e->>'id' = p_emp limit 1), '')
$$;

-- Estado del dispositivo que llama: 'aceptado' | 'pendiente' | null. Si está aceptado anota el último uso.
create or replace function public._hr_device(p jsonb) returns public.hr_dispositivos
language plpgsql security definer set search_path = public as $$
declare t uuid; d public.hr_dispositivos;
begin
  begin t := (p->>'token')::uuid; exception when others then return null; end;
  if t is null then return null; end if;
  select * into d from public.hr_dispositivos where token = t;
  if d.id is not null and d.estado = 'aceptado' then
    update public.hr_dispositivos set last_seen = now() where id = d.id;
  end if;
  return d;
end $$;

create or replace function public._hr_device_ok(p jsonb) returns boolean
language sql security definer set search_path = public as $$
  select coalesce((public._hr_device(p)).estado = 'aceptado', false)
$$;

create or replace function public._hr_no_device(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare d public.hr_dispositivos := public._hr_device(p);
begin
  if d.id is not null and d.estado = 'pendiente' then
    return jsonb_build_object('ok', false, 'code', 'device', 'pendiente', true, 'codigo', d.codigo,
      'error', 'Este dispositivo está esperando que lo acepten en el admin.');
  end if;
  return jsonb_build_object('ok', false, 'code', 'device', 'error', 'Dispositivo no autorizado');
end $$;

create or replace function public._hr_clean_entry(e jsonb) returns jsonb
language sql immutable as $$
  select case when e is null or e = 'null'::jsonb then null else jsonb_strip_nulls(e) end
$$;

create or replace function public._hr_upsert_turno(f date, e text, s text, en jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if public._hr_clean_entry(en) is null then
    delete from public.hr_turnos where fecha = f and emp = e and shift = s;
  else
    insert into public.hr_turnos (fecha, emp, shift, entry) values (f, e, s, public._hr_clean_entry(en))
      on conflict (fecha, emp, shift) do update set entry = excluded.entry, updated_at = now();
  end if;
end $$;

-- =================== pantalla de fichaje (horarios.terrysburgers.com) ===================
create or replace function public.hr_ping(p jsonb default '{}'::jsonb) returns jsonb
language sql as $$ select jsonb_build_object('ok', true, 'data', 'pong') $$;

-- Un dispositivo nuevo pide permiso: la página inventa su clave (token) y la guarda.
-- Queda pendiente con un código de 4 caracteres que se ve en la pantalla y en el admin.
create or replace function public.hr_pedir_dispositivo(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t uuid; d public.hr_dispositivos; nom text := left(btrim(coalesce(p->>'nombre','')), 60);
begin
  begin t := (p->>'token')::uuid; exception when others then t := null; end;
  if t is null then return jsonb_build_object('ok', false, 'code', 'bad', 'error', 'Actualizá la página y probá de nuevo.'); end if;
  select * into d from public.hr_dispositivos where token = t;
  if d.id is null then
    delete from public.hr_dispositivos where estado = 'pendiente' and created_at < now() - interval '2 days';
    if (select count(*) from public.hr_dispositivos where estado = 'pendiente') >= 20 then
      return jsonb_build_object('ok', false, 'code', 'bad', 'error', 'Hay demasiados dispositivos esperando. Revisá el admin.');
    end if;
    insert into public.hr_dispositivos (token, nombre, codigo, agente)
    values (t, coalesce(nullif(nom,''), 'Sin nombre'), upper(substr(encode(extensions.digest(t::text, 'sha256'), 'hex'), 1, 4)), left(p->>'agente', 120))
    returning * into d;
  elsif d.estado = 'pendiente' and nom <> '' then
    update public.hr_dispositivos set nombre = nom where id = d.id returning * into d;
  end if;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object('estado', d.estado, 'codigo', d.codigo));
end $$;

create or replace function public.hr_check_pin(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public._hr_device_ok(p) then return public._hr_no_device(p); end if;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object('ok',
    public._hr_emp_pin(p->>'emp') = '' or public._hr_emp_pin(p->>'emp') = coalesce(p->>'pin','')));
end $$;

-- Lo que necesita la pantalla de fichaje: nombres, roles, horarios, alarmas y los fichajes del día.
create or replace function public.hr_kiosk_data(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c jsonb := public._hr_cfg(); f date := coalesce((p->>'fecha')::date, (now() at time zone 'Europe/Madrid')::date);
begin
  if not public._hr_device_ok(p) then return public._hr_no_device(p); end if;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'empleados', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', e->>'id', 'nombre', coalesce(e->>'nombre',''), 'rol', coalesce(e->>'rol','camarero'),
        'activo', coalesce((e->>'activo')::boolean, true), 'pinLen', length(coalesce(e->>'pin',''))) order by ord), '[]'::jsonb)
      from jsonb_array_elements(coalesce(c->'empleados','[]'::jsonb)) with ordinality as t(e, ord)),
    'turnos', c->'turnos',
    'fotos', coalesce((c->>'fotos')::boolean, true),
    'feriados', coalesce(c->'feriados','{}'::jsonb),
    'alarmas', c->'alarmas',
    'fecha', to_char(f,'YYYY-MM-DD'),
    'entradas', (select coalesce(jsonb_object_agg(emp, ent), '{}'::jsonb)
                 from (select emp, jsonb_object_agg(shift, entry) ent from public.hr_turnos where fecha = f group by emp) x)
  ));
end $$;

-- Fichaje de un empleado (verifica SU pin). tipo = 'in' | 'out'. foto = jpeg en base64 (opcional).
create or replace function public.hr_fichar(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  e text := p->>'emp'; f date := (p->>'fecha')::date; s text := p->>'shift'; h text := p->>'hora'; t text := p->>'tipo';
  pin text; actual jsonb; nuevo jsonb; fid uuid; mins int;
begin
  if not public._hr_device_ok(p) then return public._hr_no_device(p); end if;
  if e is null or f is null or s not in ('m','n') or coalesce(h,'') !~ '^\d{2}:\d{2}$' then
    return jsonb_build_object('ok', false, 'code', 'bad', 'error', 'Datos incompletos');
  end if;
  pin := public._hr_emp_pin(e);
  if pin <> '' and pin <> coalesce(p->>'pin','') then
    return jsonb_build_object('ok', false, 'code', 'pin', 'error', 'PIN incorrecto');
  end if;
  if coalesce(p->>'foto','') <> '' then
    insert into public.hr_fotos (data) values (p->>'foto') returning id into fid;
  end if;
  select entry into actual from public.hr_turnos where fecha = f and emp = e and shift = s;
  if t = 'in' then
    nuevo := jsonb_build_object('src', 'fichaje', 'in', h) || case when fid is null then '{}'::jsonb else jsonb_build_object('fin', fid::text) end;
  elsif t = 'out' then
    if actual is null or actual->>'in' is null then
      return jsonb_build_object('ok', false, 'code', 'bad', 'error', 'No hay entrada fichada para este turno');
    end if;
    mins := ((extract(epoch from (h::time - (actual->>'in')::time)) / 60)::int + 1440) % 1440;
    nuevo := actual || jsonb_build_object('src', 'fichaje', 'out', h, 'min', mins) || case when fid is null then '{}'::jsonb else jsonb_build_object('fout', fid::text) end;
  else
    return jsonb_build_object('ok', false, 'code', 'bad', 'error', 'Tipo inválido');
  end if;
  perform public._hr_upsert_turno(f, e, s, nuevo);
  return jsonb_build_object('ok', true, 'data', jsonb_build_object('entry', nuevo));
end $$;

-- Cierre automático: ficha la salida a todos los que siguen «dentro» en ese turno.
create or replace function public.hr_auto_close(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare f date := (p->>'fecha')::date; s text := p->>'shift'; h text := p->>'hora'; r record; mins int; n int := 0;
begin
  if not public._hr_device_ok(p) then return public._hr_no_device(p); end if;
  if f is null or s not in ('m','n') or coalesce(h,'') !~ '^\d{2}:\d{2}$' then return jsonb_build_object('ok', false, 'code', 'bad', 'error', 'Datos incompletos'); end if;
  for r in select emp, entry from public.hr_turnos where fecha = f and shift = s and entry->>'in' is not null and coalesce(entry->>'out','') = '' loop
    mins := ((extract(epoch from (h::time - (r.entry->>'in')::time)) / 60)::int + 1440) % 1440;
    perform public._hr_upsert_turno(f, r.emp, s, r.entry || jsonb_build_object('src', 'fichaje', 'out', h, 'min', mins, 'auto', true));
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object('cerrados', n));
end $$;

-- =================== admin: solapa Personal ===================
-- Todo (config con los PIN de los empleados y sueldos, turnos de los últimos 15 meses, ajustes).
create or replace function public.hr_load(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare desde date := coalesce((p->>'desde')::date, (current_date - interval '15 months')::date);
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object(
    'config', public._hr_cfg(),
    'turnos', (select coalesce(jsonb_agg(jsonb_build_object('fecha', to_char(fecha,'YYYY-MM-DD'), 'emp', emp, 'shift', shift, 'entry', entry)), '[]'::jsonb)
               from public.hr_turnos where fecha >= desde),
    'ajustes', (select coalesce(jsonb_agg(jsonb_build_object('key', mes, 'emp', emp, 'min', min, 'extra', extra, 'nota', nota)), '[]'::jsonb) from public.hr_ajustes_mes),
    'pendientes', (select count(*) from public.hr_dispositivos where estado = 'pendiente')
  ));
end $$;

create or replace function public.hr_save_config(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare nueva jsonb; vieja jsonb := public._hr_cfg();
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  if jsonb_typeof(p->'config') is distinct from 'object' then return jsonb_build_object('ok', false, 'code', 'bad', 'error', 'Config inválida'); end if;
  nueva := (p->'config') - 'duenos' - 'pinAdmin';
  perform public._hr_log('config', jsonb_build_object('cambios', (select coalesce(jsonb_agg(k), '[]'::jsonb)
    from (select key k from jsonb_each(nueva) union select key from jsonb_each(vieja)) x where nueva->k is distinct from vieja->k)));
  insert into public.hr_config (id, data) values (1, nueva)
    on conflict (id) do update set data = excluded.data, updated_at = now();
  return jsonb_build_object('ok', true, 'data', true);
end $$;

create or replace function public.hr_set_turno(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  perform public._hr_upsert_turno((p->>'fecha')::date, p->>'emp', p->>'shift',
    case when public._hr_clean_entry(p->'entry') is null then null else public._hr_clean_entry(p->'entry') || jsonb_build_object('por', public._hr_quien()) end);
  perform public._hr_log('turno', jsonb_build_object('fecha', p->>'fecha', 'emp', p->>'emp', 'turno', p->>'shift', 'entry', public._hr_clean_entry(p->'entry')));
  return jsonb_build_object('ok', true, 'data', true);
end $$;

-- changes = { "2026-09-13": { "e1": { "m": entry|null, "n": entry|null } } }
create or replace function public.hr_set_turnos(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare d record; e record; s record; n int := 0; q text := public._hr_quien();
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  for d in select * from jsonb_each(coalesce(p->'changes','{}'::jsonb)) loop
    for e in select * from jsonb_each(d.value) loop
      for s in select * from jsonb_each(e.value) loop
        perform public._hr_upsert_turno(d.key::date, e.key, s.key,
          case when public._hr_clean_entry(s.value) is null then null else public._hr_clean_entry(s.value) || jsonb_build_object('por', q) end);
        n := n + 1;
      end loop;
    end loop;
  end loop;
  perform public._hr_log('turnos_lote', jsonb_build_object('n', n,
    'desde', (select min(key) from jsonb_each(coalesce(p->'changes','{}'::jsonb))),
    'hasta', (select max(key) from jsonb_each(coalesce(p->'changes','{}'::jsonb)))));
  return jsonb_build_object('ok', true, 'data', n);
end $$;

create or replace function public.hr_set_ajuste(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  insert into public.hr_ajustes_mes (mes, emp, min, extra, nota)
    values (p->>'key', p->>'emp', coalesce((p->'data'->>'min')::int, 0), coalesce((p->'data'->>'extra')::numeric, 0), coalesce(p->'data'->>'nota',''))
    on conflict (mes, emp) do update set min = excluded.min, extra = excluded.extra, nota = excluded.nota;
  perform public._hr_log('ajuste_sueldo', jsonb_build_object('mes', p->>'key', 'emp', p->>'emp', 'min', p->'data'->'min', 'extra', p->'data'->'extra'));
  return jsonb_build_object('ok', true, 'data', true);
end $$;

create or replace function public.hr_get_foto(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare b text;
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  begin select data into b from public.hr_fotos where id = (p->>'id')::uuid; exception when others then b := null; end;
  return jsonb_build_object('ok', true, 'data', jsonb_build_object('b64', b));
end $$;

-- Corregir, agregar o borrar un fichaje (las fotos se conservan; queda en el registro).
create or replace function public.hr_edit_fichaje(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare f date := (p->>'fecha')::date; e text := p->>'emp'; s text := p->>'shift'; hin text := coalesce(p->>'in',''); hout text := coalesce(p->>'out','');
  actual jsonb; nuevo jsonb; mins int;
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  if f is null or coalesce(e,'') = '' or s not in ('m','n') then return jsonb_build_object('ok', false, 'code', 'bad', 'error', 'Datos incompletos'); end if;
  select entry into actual from public.hr_turnos where fecha = f and emp = e and shift = s;
  if coalesce((p->>'borrar')::boolean, false) then
    perform public._hr_log('fichaje_borrado', jsonb_build_object('fecha', p->>'fecha', 'emp', e, 'turno', s, 'antes', jsonb_build_object('in', actual->>'in', 'out', actual->>'out')));
    delete from public.hr_turnos where fecha = f and emp = e and shift = s;
    return jsonb_build_object('ok', true, 'data', jsonb_build_object('entry', null));
  end if;
  if hin !~ '^\d{2}:\d{2}$' or (hout <> '' and hout !~ '^\d{2}:\d{2}$') then return jsonb_build_object('ok', false, 'code', 'bad', 'error', 'Hora inválida'); end if;
  nuevo := (coalesce(actual, '{}'::jsonb) - 'out' - 'min' - 'auto') || jsonb_build_object('src', 'fichaje', 'in', hin, 'edit', public._hr_quien());
  if hout <> '' then
    mins := ((extract(epoch from (hout::time - hin::time)) / 60)::int + 1440) % 1440;
    nuevo := nuevo || jsonb_build_object('out', hout, 'min', mins);
  end if;
  perform public._hr_upsert_turno(f, e, s, nuevo);
  perform public._hr_log('fichaje_edit', jsonb_build_object('fecha', p->>'fecha', 'emp', e, 'turno', s,
    'antes', jsonb_build_object('in', actual->>'in', 'out', actual->>'out'), 'despues', jsonb_build_object('in', hin, 'out', nullif(hout,''))));
  return jsonb_build_object('ok', true, 'data', jsonb_build_object('entry', nuevo));
end $$;

create or replace function public.hr_get_log(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare lim int := least(greatest(coalesce((p->>'limit')::int, 150), 1), 500);
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  return jsonb_build_object('ok', true, 'data', (select coalesce(jsonb_agg(jsonb_build_object(
      'ts', to_char(ts at time zone 'Europe/Madrid','DD/MM/YYYY HH24:MI'), 'dueno', quien, 'accion', accion, 'detalle', detalle) order by ts desc, id desc), '[]'::jsonb)
    from (select * from public.hr_registro order by ts desc, id desc limit lim) r));
end $$;

create or replace function public.hr_dispositivos(p jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  return jsonb_build_object('ok', true, 'data', (select coalesce(jsonb_agg(jsonb_build_object(
    'id', id, 'nombre', nombre, 'codigo', codigo, 'estado', estado, 'por', autorizado_por, 'agente', agente,
    'creado', to_char(created_at at time zone 'Europe/Madrid','DD/MM/YYYY HH24:MI'),
    'visto', to_char(last_seen at time zone 'Europe/Madrid','DD/MM/YYYY HH24:MI'))
    order by (estado = 'pendiente') desc, created_at), '[]'::jsonb) from public.hr_dispositivos));
end $$;

-- Aceptar un dispositivo pendiente y/o cambiarle el nombre.
create or replace function public.hr_dispositivo_guardar(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare d public.hr_dispositivos; nom text := left(btrim(coalesce(p->>'nombre','')), 60); acepta boolean := coalesce((p->>'aceptar')::boolean, false);
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  select * into d from public.hr_dispositivos where id = (p->>'id')::int;
  if d.id is null then return jsonb_build_object('ok', false, 'code', 'bad', 'error', 'Ese dispositivo ya no existe'); end if;
  update public.hr_dispositivos set
      nombre = coalesce(nullif(nom,''), nombre),
      estado = case when acepta then 'aceptado' else estado end,
      aceptado = case when acepta and estado <> 'aceptado' then now() else aceptado end,
      autorizado_por = case when acepta and estado <> 'aceptado' then public._hr_quien() else autorizado_por end,
      last_seen = case when acepta and estado <> 'aceptado' then now() else last_seen end
    where id = d.id;
  if acepta and d.estado <> 'aceptado' then
    perform public._hr_log('dispositivo_alta', jsonb_build_object('nombre', coalesce(nullif(nom,''), d.nombre)));
  elsif nom <> '' and nom <> d.nombre then
    perform public._hr_log('dispositivo_nombre', jsonb_build_object('antes', d.nombre, 'nombre', nom));
  end if;
  return jsonb_build_object('ok', true, 'data', true);
end $$;

-- Rechazar un pendiente o dar de baja uno aceptado (deja de poder fichar al instante).
create or replace function public.hr_dispositivo_borrar(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare d public.hr_dispositivos;
begin
  if not public.es_admin() then return public._hr_sin_permiso(); end if;
  delete from public.hr_dispositivos where id = (p->>'id')::int returning * into d;
  if d.id is not null then
    perform public._hr_log(case when d.estado = 'aceptado' then 'dispositivo_baja' else 'dispositivo_rechazo' end, jsonb_build_object('nombre', d.nombre));
  end if;
  return jsonb_build_object('ok', true, 'data', true);
end $$;

-- ---------- permisos ----------
revoke execute on function public._hr_cfg(), public._hr_quien(), public._hr_log(text, jsonb), public._hr_emp_pin(text),
  public._hr_device(jsonb), public._hr_device_ok(jsonb), public._hr_no_device(jsonb), public._hr_upsert_turno(date, text, text, jsonb)
  from public, anon, authenticated;
revoke execute on function public.hr_ping(jsonb), public.hr_pedir_dispositivo(jsonb), public.hr_check_pin(jsonb),
  public.hr_kiosk_data(jsonb), public.hr_fichar(jsonb), public.hr_auto_close(jsonb) from public;
grant execute on function public.hr_ping(jsonb), public.hr_pedir_dispositivo(jsonb), public.hr_check_pin(jsonb),
  public.hr_kiosk_data(jsonb), public.hr_fichar(jsonb), public.hr_auto_close(jsonb) to anon, authenticated;
revoke execute on function public.hr_load(jsonb), public.hr_save_config(jsonb), public.hr_set_turno(jsonb), public.hr_set_turnos(jsonb),
  public.hr_set_ajuste(jsonb), public.hr_get_foto(jsonb), public.hr_edit_fichaje(jsonb), public.hr_get_log(jsonb),
  public.hr_dispositivos(jsonb), public.hr_dispositivo_guardar(jsonb), public.hr_dispositivo_borrar(jsonb) from public, anon;
grant execute on function public.hr_load(jsonb), public.hr_save_config(jsonb), public.hr_set_turno(jsonb), public.hr_set_turnos(jsonb),
  public.hr_set_ajuste(jsonb), public.hr_get_foto(jsonb), public.hr_edit_fichaje(jsonb), public.hr_get_log(jsonb),
  public.hr_dispositivos(jsonb), public.hr_dispositivo_guardar(jsonb), public.hr_dispositivo_borrar(jsonb) to authenticated;

notify pgrst, 'reload schema';



-- =====================================================================
-- PARTE 37 · Compras: ordenar a mano los renglones de un mismo día
-- ---------------------------------------------------------------------
-- movimientos.orden: posición dentro del día (vacío = por orden de carga).
-- mov_ordenar(ids): recibe los ids de un día en el orden nuevo y los numera
-- 1, 2, 3… (incluye la fila de ventas de Ágora, que no se edita a mano).
-- Cambiar solo el orden no deja registro en movimientos_log ni toca
-- «actualizado».
-- =====================================================================

alter table public.movimientos add column if not exists orden integer;

create or replace function public.movimientos_auditar()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  quien text := auth.jwt() ->> 'email';
begin
  if tg_op = 'UPDATE' then
    -- solo cambió el orden dentro del día: sin registro
    if (to_jsonb(old) - 'orden') = (to_jsonb(new) - 'orden') then
      return new;
    end if;
    new.actualizado := now();
    new.actualizado_por := coalesce(quien, new.actualizado_por);
    insert into public.movimientos_log (mov_id, accion, quien, antes, despues)
    values (old.id, 'editar', new.actualizado_por, to_jsonb(old), to_jsonb(new));
    return new;
  elsif tg_op = 'DELETE' then
    insert into public.movimientos_log (mov_id, accion, quien, antes)
    values (old.id, 'borrar', quien, to_jsonb(old));
    return old;
  end if;
  return new;
end;
$$;

create or replace function public.mov_ordenar(p_ids bigint[])
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  n_dias int;
  n_filas int;
begin
  if not public.es_admin() then
    raise exception 'Sin permiso';
  end if;
  select count(distinct (empresa, fecha)), count(*) into n_dias, n_filas
    from public.movimientos where id = any(p_ids);
  if n_filas <> coalesce(array_length(p_ids, 1), 0) or n_dias <> 1 then
    raise exception 'Los renglones tienen que ser todos del mismo día';
  end if;
  update public.movimientos m
     set orden = array_position(p_ids, m.id)
   where m.id = any(p_ids)
     and m.orden is distinct from array_position(p_ids, m.id);
end;
$$;
revoke all on function public.mov_ordenar(bigint[]) from public, anon;
grant execute on function public.mov_ordenar(bigint[]) to authenticated;

notify pgrst, 'reload schema';

-- =====================================================================
-- PARTE 38 · Aviso impreso en el local (independiente de Ágora)
-- El TPV pregunta cada pocos segundos qué pedidos take away de la web y qué reservas
-- nuevas todavía no se imprimieron, imprime un ticket de aviso en la impresora de la
-- barra y los marca. No depende de que el pedido haya entrado a Ágora ni de la jornada.
-- Al correr esta parte, todo lo que ya existe queda como impreso (no imprime lo viejo).
-- =====================================================================

alter table public.pedidos_take add column if not exists impreso_tpv timestamptz;
alter table public.reservas     add column if not exists impreso_tpv timestamptz;

update public.pedidos_take set impreso_tpv = now() where impreso_tpv is null;
update public.reservas     set impreso_tpv = now() where impreso_tpv is null;

-- Pendientes de imprimir: take away de la web (no terraza ni camareros) y reservas,
-- de las últimas 24 horas. Datos completos: el ticket queda en el local, no viaja a ntfy.
create or replace function public.tpv_imprimir_pendientes(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  return jsonb_build_object(
    'pedidos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'dia', p.dia, 'hora', to_char(p.hora, 'HH24:MI'),
               'nombre', p.nombre, 'telefono', p.telefono, 'comentario', p.comentario,
               'lineas', p.items, 'total', p.total, 'pagado', coalesce(p.pagado, false),
               'creado', to_char(p.creado at time zone 'Europe/Madrid', 'DD/MM HH24:MI'))
             order by p.id)
        from public.pedidos_take p
       where p.impreso_tpv is null and p.mesa is null and p.agora_centro is null
         and p.estado <> 'cancelado' and p.creado > now() - interval '24 hours'), '[]'::jsonb),
    'reservas', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', r.id, 'fecha', r.fecha, 'hora', to_char(r.hora, 'HH24:MI'), 'personas', r.personas,
               'nombre', r.nombre, 'telefono', r.telefono, 'comentario', r.comentario, 'estado', r.estado,
               'creada', to_char(r.creada at time zone 'Europe/Madrid', 'DD/MM HH24:MI'))
             order by r.id)
        from public.reservas r
       where r.impreso_tpv is null and r.estado in ('pendiente', 'confirmada')
         and r.creada > now() - interval '24 hours'), '[]'::jsonb));
end;
$$;
revoke all on function public.tpv_imprimir_pendientes(text) from public;
grant execute on function public.tpv_imprimir_pendientes(text) to anon, authenticated;

create or replace function public.tpv_imprimir_marcar(p_token text, p_pedidos bigint[], p_reservas bigint[])
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public._token_valido('agora', p_token) then
    raise exception 'token inválido' using errcode = '28000';
  end if;
  update public.pedidos_take set impreso_tpv = now()
   where id = any(coalesce(p_pedidos, '{}')) and impreso_tpv is null;
  update public.reservas set impreso_tpv = now()
   where id = any(coalesce(p_reservas, '{}')) and impreso_tpv is null;
end;
$$;
revoke all on function public.tpv_imprimir_marcar(text, bigint[], bigint[]) from public;
grant execute on function public.tpv_imprimir_marcar(text, bigint[], bigint[]) to anon, authenticated;

-- =====================================================================
-- PARTE 39 · Pedidos take away de la web en update.terrysburgers.com
-- Para los usuarios del local (premios_staff: caja o admin), como las reservas.
-- Solo los take away de la web (sin terraza ni camareros), de hoy en adelante.
-- =====================================================================

create or replace function public.chequeos_pedidos(p_dias int default 2)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  if not public.premios_es_staff() then raise exception 'Sin permiso' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', p.id, 'dia', p.dia, 'hora', to_char(p.hora, 'HH24:MI'),
             'nombre', p.nombre, 'telefono', p.telefono, 'comentario', p.comentario,
             'items', p.items, 'total', p.total, 'pagado', coalesce(p.pagado, false),
             'estado', p.estado, 'creado', p.creado,
             'agora', case when p.agora_estado = 'enviado' then 'WEB-' || p.agora_numero end)
           order by p.dia, p.hora, p.id)
      from public.pedidos_take p
     where p.mesa is null and p.agora_centro is null
       and p.dia between v_hoy and v_hoy + least(greatest(coalesce(p_dias, 2), 1), 7)), '[]'::jsonb);
end;
$$;
revoke execute on function public.chequeos_pedidos(int) from public, anon;
grant  execute on function public.chequeos_pedidos(int) to authenticated;

-- Cambiar el estado desde el iPad (Nuevo / Preparando / Listo / Entregado / Cancelado).
create or replace function public.chequeos_pedido_estado(p_id bigint, p_estado text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  r public.pedidos_take;
begin
  if not public.premios_es_staff() then raise exception 'Sin permiso' using errcode = '42501'; end if;
  if p_estado not in ('nuevo', 'preparando', 'listo', 'entregado', 'cancelado') then
    raise exception 'Estado no válido';
  end if;
  update public.pedidos_take set estado = p_estado, actualizado = now()
   where id = p_id and mesa is null and agora_centro is null
     and dia >= (now() at time zone 'Europe/Madrid')::date - 1
  returning * into r;
  if r.id is null then raise exception 'No existe ese pedido'; end if;
  return jsonb_build_object('id', r.id, 'estado', r.estado);
end;
$$;
revoke execute on function public.chequeos_pedido_estado(bigint, text) from public, anon;
grant  execute on function public.chequeos_pedido_estado(bigint, text) to authenticated;

-- =====================================================================
-- PARTE 40 · Compras: gastos fijos que se cargan solos el mes siguiente
-- ---------------------------------------------------------------------
-- gastos_fijos: la lista (alquiler, gestoría, seguros… y las nóminas).
--   clase 'fijo'    → importe fijo.
--   clase 'nominas' → el importe sale del total de Personal → Sueldos del
--                     mes anterior (lo calcula la página y lo manda).
--   En el detalle, {mes} se cambia por el mes del gasto y {mes_anterior}
--   por el anterior («Nóminas {mes_anterior}» → «Nóminas diciembre 2026»).
--   ultimo_mes: último mes ya cargado ('AAAA-MM'); si se borra la fila de
--   Compras no se vuelve a crear.
-- movimientos.fijo_id / fijo_mes: de qué gasto fijo y mes salió la fila.
-- movimientos.fijo_auto: último importe puesto solo. Mientras la fila de
--   nóminas siga con ese importe y sin pagar, se actualiza con el total de
--   Sueldos (si se cambia a mano o se paga, ya no se toca).
-- fijos_generar(empresa, mes, nominas, solo_actualizar): la llama la página
--   del admin desde 5 días antes de fin de mes para el mes siguiente.
-- =====================================================================

create table if not exists public.gastos_fijos (
  id          bigint generated always as identity primary key,
  empresa     text not null default 'terrys-burgers-sl',
  clase       text not null default 'fijo' check (clase in ('fijo', 'nominas')),
  detalle     text not null default '',
  importe     numeric(12,2),
  dia         integer not null default 1 check (dia between 1 and 31),
  tipo        text not null default '',
  desde       text not null default '',
  hacia       text not null default '',
  estado      text not null default 'Pendiente',
  comentarios text not null default '',
  activo      boolean not null default true,
  orden       integer,
  ultimo_mes  text,
  creado      timestamptz not null default now(),
  actualizado timestamptz not null default now()
);
alter table public.gastos_fijos enable row level security;
revoke all on public.gastos_fijos from anon, authenticated;
grant select, insert, update, delete on public.gastos_fijos to authenticated;
drop policy if exists gastos_fijos_admin on public.gastos_fijos;
create policy gastos_fijos_admin on public.gastos_fijos for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

alter table public.movimientos add column if not exists fijo_id bigint;
alter table public.movimientos add column if not exists fijo_mes text;
alter table public.movimientos add column if not exists fijo_auto numeric(12,2);

create or replace function public._mes_nombre(p_mes text)
returns text language sql immutable as $$
  select (array['enero','febrero','marzo','abril','mayo','junio','julio','agosto','septiembre','octubre','noviembre','diciembre'])
         [substr(p_mes, 6, 2)::int] || ' ' || substr(p_mes, 1, 4)
$$;

create or replace function public.fijos_generar(p_empresa text, p_mes text, p_nominas numeric default null, p_solo_actualizar boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ini   date;
  v_ant   text;
  v_fin   int;
  v_imp   numeric(12,2);
  v_nom   numeric(12,2) := round(p_nominas, 2);
  v_crea  jsonb := '[]'::jsonb;
  v_act   jsonb := '[]'::jsonb;
  v_id    bigint;
  g       public.gastos_fijos%rowtype;
  m       public.movimientos%rowtype;
begin
  if not public.es_admin() then
    raise exception 'sin permiso' using errcode = '42501';
  end if;
  if p_mes !~ '^\d{4}-(0[1-9]|1[0-2])$' then
    raise exception 'mes inválido' using errcode = '22023';
  end if;
  v_ini := (p_mes || '-01')::date;
  v_ant := to_char(v_ini - 1, 'YYYY-MM');
  v_fin := extract(day from (v_ini + interval '1 month' - interval '1 day'))::int;

  -- nóminas ya cargadas de ese mes: se ponen al día con el total de Sueldos
  if v_nom is not null and v_nom > 0 then
    for m in
      select mv.* from public.movimientos mv join public.gastos_fijos gf on gf.id = mv.fijo_id
       where mv.empresa = p_empresa and mv.fijo_mes = p_mes and gf.clase = 'nominas'
         and not mv.pagado and mv.egreso = mv.fijo_auto and mv.egreso <> v_nom
       for update of mv
    loop
      update public.movimientos set egreso = v_nom, fijo_auto = v_nom where id = m.id;
      v_act := v_act || jsonb_build_object('id', m.id, 'detalle', m.detalle, 'antes', m.egreso, 'ahora', v_nom);
    end loop;
  end if;

  if p_solo_actualizar then
    return jsonb_build_object('mes', p_mes, 'creados', v_crea, 'actualizados', v_act);
  end if;

  for g in
    select * from public.gastos_fijos
     where empresa = p_empresa and activo and (ultimo_mes is null or ultimo_mes < p_mes)
     order by orden nulls last, id
     for update skip locked
  loop
    v_imp := case when g.clase = 'nominas' then v_nom else g.importe end;
    continue when v_imp is null or v_imp <= 0;   -- sin importe (o sin sueldos): queda para la próxima
    insert into public.movimientos (empresa, fecha, egreso, detalle, tipo, desde, hacia, estado, comentarios, fijo_id, fijo_mes, fijo_auto)
    values (p_empresa, v_ini + (least(g.dia, v_fin) - 1), v_imp,
            replace(replace(g.detalle, '{mes_anterior}', public._mes_nombre(v_ant)), '{mes}', public._mes_nombre(p_mes)),
            g.tipo, g.desde, g.hacia, g.estado, g.comentarios, g.id, p_mes, v_imp)
    returning id into v_id;
    update public.gastos_fijos set ultimo_mes = p_mes where id = g.id;
    v_crea := v_crea || jsonb_build_object('id', v_id, 'detalle', g.detalle, 'importe', v_imp);
  end loop;

  return jsonb_build_object('mes', p_mes, 'creados', v_crea, 'actualizados', v_act);
end;
$$;
revoke all on function public.fijos_generar(text, text, numeric, boolean) from public;
grant execute on function public.fijos_generar(text, text, numeric, boolean) to authenticated;

notify pgrst, 'reload schema';

-- =====================================================================
-- PARTE 41 · Gastos fijos: mes en el detalle y nóminas por empleado
-- ---------------------------------------------------------------------
-- gastos_fijos.mes_detalle: qué mes se agrega solo al final del detalle.
--   'actual'   → el mes del gasto      («Alquiler» → «Alquiler enero 2027»)
--   'anterior' → el mes anterior        («Nómina Agustín» → «Nómina Agustín diciembre 2026»)
--   ''         → ninguno. Si el detalle tiene {mes} o {mes_anterior}, se usa eso.
-- gastos_fijos.empleado: id del empleado de Personal (vacío = total de todos).
-- fijos_generar ahora recibe las nóminas como jsonb:
--   {"total": 2650.5, "emp": {"e1": 1400, "e2": 1250.5}}
-- fijos_rehacer(empresa, mes): borra las filas de gastos fijos de ese mes que
--   no están pagadas, no tienen factura y siguen con el importe automático
--   (o no son nóminas), y deja que se vuelvan a cargar.
-- =====================================================================

alter table public.gastos_fijos add column if not exists mes_detalle text not null default '';
alter table public.gastos_fijos add column if not exists empleado text;
update public.gastos_fijos set mes_detalle = case when clase = 'nominas' then 'anterior' else 'actual' end
 where mes_detalle = '' and detalle !~ '\{mes(_anterior)?\}';

drop function if exists public.fijos_generar(text, text, numeric, boolean);

create or replace function public._fijo_detalle(g public.gastos_fijos, p_mes text)
returns text language plpgsql stable as $$
declare
  v_ant text := to_char((p_mes || '-01')::date - 1, 'YYYY-MM');
  d text := btrim(g.detalle);
begin
  if d ~ '\{mes(_anterior)?\}' then
    return replace(replace(d, '{mes_anterior}', public._mes_nombre(v_ant)), '{mes}', public._mes_nombre(p_mes));
  end if;
  return btrim(d || case g.mes_detalle when 'actual' then ' ' || public._mes_nombre(p_mes)
                                       when 'anterior' then ' ' || public._mes_nombre(v_ant) else '' end);
end;
$$;

create or replace function public._fijo_importe(g public.gastos_fijos, p_nominas jsonb)
returns numeric language sql immutable as $$
  select case when g.clase <> 'nominas' then g.importe
              when nullif(g.empleado, '') is null then round((p_nominas ->> 'total')::numeric, 2)
              else round((p_nominas -> 'emp' ->> g.empleado)::numeric, 2) end
$$;

create or replace function public.fijos_generar(p_empresa text, p_mes text, p_nominas jsonb default null, p_solo_actualizar boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ini  date;
  v_fin  int;
  v_imp  numeric(12,2);
  v_crea jsonb := '[]'::jsonb;
  v_act  jsonb := '[]'::jsonb;
  v_id   bigint;
  g      public.gastos_fijos%rowtype;
  m      record;
begin
  if not public.es_admin() then
    raise exception 'sin permiso' using errcode = '42501';
  end if;
  if p_mes !~ '^\d{4}-(0[1-9]|1[0-2])$' then
    raise exception 'mes inválido' using errcode = '22023';
  end if;
  v_ini := (p_mes || '-01')::date;
  v_fin := extract(day from (v_ini + interval '1 month' - interval '1 day'))::int;

  -- nóminas ya cargadas de ese mes: al día con Sueldos (si nadie cambió el importe ni la pagó)
  if p_nominas is not null then
    for m in
      select mv.id, mv.detalle, mv.egreso, public._fijo_importe(gf, p_nominas) as nuevo
        from public.movimientos mv join public.gastos_fijos gf on gf.id = mv.fijo_id
       where mv.empresa = p_empresa and mv.fijo_mes = p_mes and gf.clase = 'nominas'
         and not mv.pagado and mv.egreso = mv.fijo_auto
    loop
      continue when m.nuevo is null or m.nuevo <= 0 or m.nuevo = m.egreso;
      update public.movimientos set egreso = m.nuevo, fijo_auto = m.nuevo where id = m.id;
      v_act := v_act || jsonb_build_object('id', m.id, 'detalle', m.detalle, 'antes', m.egreso, 'ahora', m.nuevo);
    end loop;
  end if;

  if not p_solo_actualizar then
    for g in
      select * from public.gastos_fijos
       where empresa = p_empresa and activo and (ultimo_mes is null or ultimo_mes < p_mes)
       order by orden nulls last, id
       for update skip locked
    loop
      v_imp := public._fijo_importe(g, coalesce(p_nominas, '{}'::jsonb));
      continue when v_imp is null or v_imp <= 0;   -- sin importe (o sin sueldos): queda para la próxima
      insert into public.movimientos (empresa, fecha, egreso, detalle, tipo, desde, hacia, estado, comentarios, fijo_id, fijo_mes, fijo_auto)
      values (p_empresa, v_ini + (least(g.dia, v_fin) - 1), v_imp, public._fijo_detalle(g, p_mes),
              g.tipo, g.desde, g.hacia, g.estado, g.comentarios, g.id, p_mes, v_imp)
      returning id into v_id;
      update public.gastos_fijos set ultimo_mes = p_mes where id = g.id;
      v_crea := v_crea || jsonb_build_object('id', v_id, 'detalle', g.detalle, 'importe', v_imp);
    end loop;
  end if;

  return jsonb_build_object('mes', p_mes, 'creados', v_crea, 'actualizados', v_act);
end;
$$;
revoke all on function public.fijos_generar(text, text, jsonb, boolean) from public;
grant execute on function public.fijos_generar(text, text, jsonb, boolean) to authenticated;

create or replace function public.fijos_rehacer(p_empresa text, p_mes text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_borr int; v_quedan int;
begin
  if not public.es_admin() then
    raise exception 'sin permiso' using errcode = '42501';
  end if;
  if p_mes !~ '^\d{4}-(0[1-9]|1[0-2])$' then
    raise exception 'mes inválido' using errcode = '22023';
  end if;
  with b as (
    delete from public.movimientos mv
     where mv.empresa = p_empresa and mv.fijo_mes = p_mes and mv.fijo_id is not null
       and not mv.pagado and mv.archivo is null
       and coalesce(mv.informacion, '') !~ 'https?://'
       and (mv.egreso = mv.fijo_auto)
    returning 1)
  select count(*) into v_borr from b;
  select count(*) into v_quedan from public.movimientos where empresa = p_empresa and fijo_mes = p_mes and fijo_id is not null;
  -- los gastos que ya no tienen fila ese mes se vuelven a cargar
  update public.gastos_fijos gf set ultimo_mes = to_char((p_mes || '-01')::date - 1, 'YYYY-MM')
   where gf.empresa = p_empresa and gf.ultimo_mes >= p_mes
     and not exists (select 1 from public.movimientos mv where mv.fijo_id = gf.id and mv.fijo_mes = p_mes);
  return jsonb_build_object('borrados', v_borr, 'quedan', v_quedan);
end;
$$;
revoke all on function public.fijos_rehacer(text, text) from public;
grant execute on function public.fijos_rehacer(text, text) to authenticated;

notify pgrst, 'reload schema';

-- =====================================================================
-- PARTE 42 · Reservas: días cerrados, llenos o con cupo
-- ---------------------------------------------------------------------
-- reservas_dias: una fila por día marcado desde Administración → Reservas.
--   Mediodía y noche van por separado: abierto / cerrado / lleno y, si hace
--   falta, un cupo (tope de personas sumando las reservas pendientes y
--   confirmadas de ese turno). Un día sin fila está abierto y sin tope.
-- web_reservas_dias(): lo que ve la web para armar el calendario. No dice
--   cuántas reservas hay: solo el estado y, si hay cupo, los lugares libres.
-- web_reservar(): además de lo de antes, rechaza los turnos cerrados,
--   llenos o sin lugar suficiente. Desde el admin se puede cargar y editar igual.
-- Marcar un día NO cancela las reservas que ya estaban.
-- =====================================================================

create table if not exists public.reservas_dias (
  dia           date primary key,
  mediodia      text not null default 'abierto' check (mediodia in ('abierto', 'cerrado', 'lleno')),
  noche         text not null default 'abierto' check (noche in ('abierto', 'cerrado', 'lleno')),
  cupo_mediodia int check (cupo_mediodia between 1 and 500),
  cupo_noche    int check (cupo_noche between 1 and 500),
  motivo        text check (char_length(motivo) <= 80),
  actualizada   timestamptz not null default now()
);
alter table public.reservas_dias enable row level security;
revoke all on public.reservas_dias from anon, authenticated;
grant select, insert, update, delete on public.reservas_dias to authenticated;
drop policy if exists reservas_dias_admin on public.reservas_dias;
create policy reservas_dias_admin on public.reservas_dias for all to authenticated
  using (public.es_admin()) with check (public.es_admin());

-- Estado de un turno: {"e": "abierto|cerrado|lleno", "libres": n o null}.
-- Antes de las 17:00 es mediodía (igual que en el calendario del admin).
create or replace function public._reservas_turno(p_dia date, p_noche boolean)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  d public.reservas_dias;
  v_e text; v_cupo int; v_libres int;
begin
  select * into d from public.reservas_dias where dia = p_dia;
  if not found then return jsonb_build_object('e', 'abierto', 'libres', null); end if;
  v_e    := case when p_noche then d.noche else d.mediodia end;
  v_cupo := case when p_noche then d.cupo_noche else d.cupo_mediodia end;
  if v_e = 'abierto' and v_cupo is not null then
    select greatest(0, v_cupo - coalesce(sum(personas), 0)) into v_libres
      from public.reservas
     where fecha = p_dia and estado in ('pendiente', 'confirmada')
       and (hora >= time '17:00') = p_noche;
    if v_libres = 0 then v_e := 'lleno'; end if;
  end if;
  return jsonb_build_object('e', v_e, 'libres', case when v_e = 'abierto' then v_libres end);
end;
$$;
revoke all on function public._reservas_turno(date, boolean) from public, anon, authenticated;

create or replace function public.web_reservas_dias()
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'dia', dia, 'm', public._reservas_turno(dia, false), 'n', public._reservas_turno(dia, true),
           'motivo', motivo) order by dia), '[]'::jsonb)
    from public.reservas_dias
   where dia between (now() at time zone 'Europe/Madrid')::date
                 and (now() at time zone 'Europe/Madrid')::date + 90;
$$;
revoke all on function public.web_reservas_dias() from public;
grant execute on function public.web_reservas_dias() to anon, authenticated;

-- Reserva desde la web (igual que en la parte 9/11, más el control del día).
create or replace function public.web_reservar(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy   date := (now() at time zone 'Europe/Madrid')::date;
  v_ahora time := (now() at time zone 'Europe/Madrid')::time;
  v_fecha date;
  v_hora  time;
  v_pers  int;
  v_tel   text := public._txt(p ->> 'telefono', 30);
  v_id    bigint;
  v_t     jsonb;
begin
  if public._txt(p ->> 'web', 200) is not null then          -- campo trampa para bots
    return jsonb_build_object('ok', true);
  end if;
  begin
    v_fecha := (p ->> 'fecha')::date;
    v_hora  := (p ->> 'hora')::time;
    v_pers  := (p ->> 'personas')::int;
  exception when others then
    raise exception 'datos inválidos' using errcode = '22023';
  end;
  if v_fecha is null or v_fecha < v_hoy or v_fecha > v_hoy + 90 then
    raise exception 'fecha fuera de rango' using errcode = '22023';
  end if;
  if v_hora is null or extract(minute from v_hora)::int % 15 <> 0
     or not (v_hora between time '13:00' and time '15:00' or v_hora between time '20:00' and time '22:30') then
    raise exception 'horario sin reserva' using errcode = '22023';
  end if;
  if v_fecha = v_hoy and v_hora <= v_ahora + interval '30 minutes' then
    raise exception 'horario pasado' using errcode = '22023';
  end if;
  if v_pers is null or v_pers not between 1 and 30 then
    raise exception 'personas fuera de rango' using errcode = '22023';
  end if;
  if v_tel is null or v_tel !~ '^[0-9 +().-]{6,30}$' then
    raise exception 'teléfono inválido' using errcode = '22023';
  end if;
  if (select count(*) from public.reservas where telefono = v_tel and creada > now() - interval '1 day') >= 3
     or (select count(*) from public.reservas where creada > now() - interval '1 day') >= 200 then
    raise exception 'demasiadas reservas, llamanos' using errcode = '54000';
  end if;
  -- De a una por día: dos reservas a la vez no pueden pasarse del cupo.
  perform pg_advisory_xact_lock(hashtext('reservas:' || v_fecha));
  v_t := public._reservas_turno(v_fecha, v_hora >= time '17:00');
  if v_t ->> 'e' = 'cerrado' then
    raise exception 'turno cerrado' using errcode = '22023';
  elsif v_t ->> 'e' = 'lleno' then
    raise exception 'turno completo' using errcode = '22023';
  elsif (v_t ->> 'libres')::int < v_pers then
    raise exception 'sin lugar: quedan %', v_t ->> 'libres' using errcode = '22023';
  end if;
  insert into public.reservas (fecha, hora, personas, nombre, telefono, email, comentario)
  values (v_fecha, v_hora, v_pers, public._txt(p ->> 'nombre', 80), v_tel,
          public._txt(p ->> 'email', 120), public._txt(p ->> 'comentario', 500))
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;
revoke all on function public.web_reservar(jsonb) from public;
grant execute on function public.web_reservar(jsonb) to anon, authenticated;

-- Fin de año: 31 de diciembre y 1 de enero, cerrado todo el día.
insert into public.reservas_dias (dia, mediodia, noche, motivo) values
  ('2026-12-31', 'cerrado', 'cerrado', 'Cerrado por Fin de Año'),
  ('2027-01-01', 'cerrado', 'cerrado', 'Cerrado por Año Nuevo')
on conflict (dia) do nothing;

notify pgrst, 'reload schema';

-- Comprobación: los días marcados y si ya había reservas activas (para avisarles).
select d.dia, d.mediodia, d.noche, d.motivo,
       (select count(*) from public.reservas r where r.fecha = d.dia and r.estado in ('pendiente', 'confirmada')) as reservas_activas
  from public.reservas_dias d order by d.dia;

-- =====================================================================
-- PARTE 43 · Pedidos take away: no se aceptan en los turnos cerrados
-- ---------------------------------------------------------------------
-- Usa los mismos días de la parte 42 (Administración → Reservas → Calendario).
-- El control está en _pedido_take_datos(), que usan web_pedir() (pagar al
-- retirar) y web_pagar() (tarjeta): un turno cerrado se rechaza ANTES de ir
-- al pago. «Lleno» y el cupo no frenan los pedidos: son de las mesas.
-- La terraza (pedidos de mesa) y la página de camareros no cambian.
-- =====================================================================

do $$ begin if to_regclass('public.reservas_dias') is null then raise exception 'Falta correr antes la parte 42'; end if; end $$;

create or replace function public._pedido_take_datos(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hoy   date := (now() at time zone 'Europe/Madrid')::date;
  v_ahora time := (now() at time zone 'Europe/Madrid')::time;
  v_dia date; v_hora time;
  v_tel text := public._txt(p ->> 'telefono', 30);
  v_l jsonb;
begin
  begin
    v_dia  := (p ->> 'dia')::date;
    v_hora := (p ->> 'hora')::time;
  exception when others then
    raise exception 'datos inválidos' using errcode = '22023';
  end;
  if v_dia is null or v_dia < v_hoy or v_dia > v_hoy + 1 then
    raise exception 'día fuera de rango' using errcode = '22023';
  end if;
  if v_hora is null or extract(minute from v_hora)::int % 15 <> 0
     or not (v_hora between time '13:15' and time '15:30' or v_hora between time '20:15' and time '23:00') then
    raise exception 'horario sin pedidos' using errcode = '22023';
  end if;
  if v_dia = v_hoy and v_hora < v_ahora + interval '30 minutes' then
    raise exception 'horario pasado' using errcode = '22023';
  end if;
  -- turno cerrado en Reservas → Calendario («lleno» y el cupo son solo para las mesas)
  if exists (select 1 from public.reservas_dias
              where dia = v_dia and case when v_hora >= time '17:00' then noche else mediodia end = 'cerrado') then
    raise exception 'horario cerrado ese día' using errcode = '22023';
  end if;
  if v_tel is null or v_tel !~ '^[0-9 +().-]{6,30}$' then
    raise exception 'teléfono inválido' using errcode = '22023';
  end if;
  if public._txt(p ->> 'nombre', 80) is null or char_length(public._txt(p ->> 'nombre', 80)) < 2 then
    raise exception 'falta el nombre' using errcode = '22023';
  end if;
  v_l := public._pedido_lineas(p -> 'items', false, v_dia, v_hora);
  if (select count(*) from public.pedidos_take where telefono = v_tel and creado > now() - interval '1 day') >= 5
     or (select count(*) from public.pedidos_take where creado > now() - interval '1 day') >= 300 then
    raise exception 'demasiados pedidos, llamanos' using errcode = '54000';
  end if;
  return jsonb_build_object(
    'dia', v_dia, 'hora', to_char(v_hora, 'HH24:MI'), 'nombre', public._txt(p ->> 'nombre', 80), 'telefono', v_tel,
    'comentario', public._txt(p ->> 'comentario', 500), 'lineas', v_l -> 'lineas',
    'unidades', (v_l ->> 'unidades')::int, 'total', (v_l ->> 'total')::numeric, 'mesa', null, 'email', public._email(p ->> 'email'));
end;
$$;
revoke all on function public._pedido_take_datos(jsonb) from public, anon, authenticated;

notify pgrst, 'reload schema';

-- =====================================================================
-- PARTE 44 · Cargar reservas a mano desde update.terrysburgers.com
-- ---------------------------------------------------------------------
-- chequeos_reserva_nueva(p): la usa el iPad del local (usuario de caja o admin)
--   al tocar un día del calendario. p: {fecha, hora, personas, nombre, telefono,
--   comentario, estado}. El teléfono es opcional (queda «sin teléfono»).
--   A diferencia de la web, el local puede cargar en un día cerrado, lleno o sin
--   cupo (la página avisa) y a cualquier hora; igual cuenta para el cupo.
-- reservas.origen: 'web' o 'local'. Las del local no mandan aviso al celular,
--   mail ni ticket impreso: las acaba de cargar alguien que está ahí. Sí entran
--   en los recordatorios del día, el calendario y el admin.
-- =====================================================================

alter table public.reservas add column if not exists origen text not null default 'web';
alter table public.reservas drop constraint if exists reservas_origen_check;
alter table public.reservas add constraint reservas_origen_check check (origen in ('web', 'local'));

-- Los avisos de reserva nueva, solo para las que entran por la web.
drop trigger if exists reservas_avisar on public.reservas;
create trigger reservas_avisar after insert on public.reservas
  for each row when (new.origen = 'web') execute function public.web_avisar();
drop trigger if exists reservas_mail on public.reservas;
create trigger reservas_mail after insert on public.reservas
  for each row when (new.origen = 'web') execute function public._mail_reserva_trg();

create or replace function public.chequeos_reserva_nueva(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  hoy    date := (now() at time zone 'Europe/Madrid')::date;
  v_f    date; v_h time; v_p int;
  v_nom  text := public._txt(p ->> 'nombre', 80);
  v_tel  text := coalesce(public._txt(p ->> 'telefono', 30), 'sin teléfono');
  v_est  text := coalesce(p ->> 'estado', 'confirmada');
  r      public.reservas;
begin
  if not public.premios_es_staff() then raise exception 'Sin permiso' using errcode = '42501'; end if;
  begin
    v_f := (p ->> 'fecha')::date; v_h := (p ->> 'hora')::time; v_p := (p ->> 'personas')::int;
  exception when others then raise exception 'Revisá la hora y las personas' using errcode = '22023'; end;
  if v_f is null or v_f < hoy or v_f > hoy + 365 then raise exception 'Ese día ya pasó' using errcode = '22023'; end if;
  if v_h is null then raise exception 'Falta la hora' using errcode = '22023'; end if;
  if v_p is null or v_p not between 1 and 30 then raise exception 'Las personas van de 1 a 30' using errcode = '22023'; end if;
  if v_nom is null or char_length(v_nom) < 2 then raise exception 'Falta el nombre' using errcode = '22023'; end if;
  if v_tel <> 'sin teléfono' and v_tel !~ '^[0-9 +().-]{6,30}$' then raise exception 'Revisá el teléfono' using errcode = '22023'; end if;
  if v_est not in ('pendiente', 'confirmada') then raise exception 'Estado no válido' using errcode = '22023'; end if;
  insert into public.reservas (fecha, hora, personas, nombre, telefono, comentario, estado, estado_por, origen, impreso_tpv)
  values (v_f, v_h, v_p, v_nom, v_tel, public._txt(p ->> 'comentario', 500), v_est,
          left(coalesce(auth.jwt() ->> 'email', 'caja'), 120), 'local', now())
  returning * into r;
  return jsonb_build_object('id', r.id, 'fecha', r.fecha, 'hora', to_char(r.hora, 'HH24:MI'), 'personas', r.personas,
    'nombre', r.nombre, 'telefono', r.telefono, 'comentario', r.comentario, 'estado', r.estado, 'codigo', r.codigo);
end $$;
revoke execute on function public.chequeos_reserva_nueva(jsonb) from public, anon;
grant  execute on function public.chequeos_reserva_nueva(jsonb) to authenticated;

notify pgrst, 'reload schema';


-- =====================================================================
-- PARTE 45 · Visitas de la web, anónimas y sin cookies
-- ---------------------------------------------------------------------
-- web_visitas: una fila por cada vez que se abre una página (inicio, pedido o
--   terraza). NO guarda IP, nombre, teléfono, navegador ni nada que sirva para
--   reconocer a alguien: el id se inventa al abrir la página y se pierde al
--   cerrarla. Por eso cuenta visitas, no personas: quien entra dos veces suma dos.
-- web_visita(p): la llama la web (visitas.js) al entrar, al salir y al reservar
--   o pedir. Valida todo, no devuelve nada y tiene un tope por día.
-- visitas_datos(desde, hasta): el resumen de Administración → Visitas (solo admin).
-- Se borran solas a los 13 meses.
-- =====================================================================

create table if not exists public.web_visitas (
  id          uuid primary key,
  creada      timestamptz not null default now(),
  dia         date not null default (now() at time zone 'Europe/Madrid')::date,
  pagina      text not null check (pagina in ('inicio', 'pedido', 'terraza')),
  origen      text not null default 'directo' check (char_length(origen) <= 60),
  campana     text check (char_length(campana) <= 40),
  dispositivo text not null check (dispositivo in ('celular', 'tablet', 'compu')),
  idioma      text check (idioma ~ '^[a-z]{2}$'),
  segundos    int not null default 0,
  secciones   jsonb not null default '{}'::jsonb,   -- {"carta": 12} segundos a la vista
  ultima      text,                                  -- última sección que miró
  eventos     jsonb not null default '{}'::jsonb    -- {"reservar": 1, "reserva": 1} toques e hitos
);
create index if not exists web_visitas_dia on public.web_visitas (dia);
alter table public.web_visitas enable row level security;
revoke all on public.web_visitas from anon, authenticated;

-- Deja solo claves cortas con números razonables (hasta 40).
create or replace function public._visita_nums(j jsonb, tope int)
returns jsonb language sql immutable set search_path = public as $$
  select coalesce(jsonb_object_agg(key, least(tope, greatest(0, value::numeric))::int), '{}'::jsonb)
    from (select key, value from jsonb_each_text(case when jsonb_typeof(j) = 'object' then j else '{}'::jsonb end)
           where key ~ '^[a-z0-9:_-]{1,30}$' and value ~ '^[0-9]{1,6}$' order by key limit 40) x;
$$;
revoke all on function public._visita_nums(jsonb, int) from public, anon, authenticated;

create or replace function public.web_visita(p jsonb)
returns void
language plpgsql
volatile
security definer
set search_path = public
as $$
declare v_id uuid; v_hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  if p is null or pg_column_size(p) > 4000 or coalesce(p ->> 'id', '') !~ '^[0-9a-f-]{36}$' then return; end if;
  v_id := (p ->> 'id')::uuid;
  update public.web_visitas set
      segundos  = greatest(segundos, case when p ->> 'seg' ~ '^[0-9]{1,5}$' then least(7200, (p ->> 'seg')::int) else 0 end),
      secciones = secciones || public._visita_nums(p -> 'sec', 7200),
      eventos   = eventos   || public._visita_nums(p -> 'ev', 99),
      ultima    = case when p ->> 'ult' ~ '^[a-z0-9:_-]{1,30}$' then p ->> 'ult' else ultima end
    where id = v_id and creada > now() - interval '6 hours';
  if found then return; end if;
  if p ->> 'pag' not in ('inicio', 'pedido', 'terraza') or p ->> 'pag' is null
     or (select count(*) from public.web_visitas where dia = v_hoy) >= 5000 then return; end if;
  insert into public.web_visitas (id, pagina, origen, campana, dispositivo, idioma, segundos, secciones, ultima, eventos)
  values (v_id, p ->> 'pag',
    coalesce(nullif(left(regexp_replace(lower(coalesce(p ->> 'ori', '')), '[^a-z0-9.-]', '', 'g'), 60), ''), 'directo'),
    nullif(left(regexp_replace(lower(coalesce(p ->> 'cam', '')), '[^a-z0-9._-]', '', 'g'), 40), ''),
    case when p ->> 'dis' in ('celular', 'tablet', 'compu') then p ->> 'dis' else 'compu' end,
    case when p ->> 'idi' ~ '^[a-z]{2}$' then p ->> 'idi' end,
    case when p ->> 'seg' ~ '^[0-9]{1,5}$' then least(7200, (p ->> 'seg')::int) else 0 end,
    public._visita_nums(p -> 'sec', 7200),
    case when p ->> 'ult' ~ '^[a-z0-9:_-]{1,30}$' then p ->> 'ult' end,
    public._visita_nums(p -> 'ev', 99))
  on conflict (id) do nothing;
exception when others then return;   -- contar visitas nunca molesta a la página
end;
$$;
revoke all on function public.web_visita(jsonb) from public;
grant execute on function public.web_visita(jsonb) to anon, authenticated;

create or replace function public.visitas_datos(p_desde date, p_hasta date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare r jsonb; v_n int := p_hasta - p_desde + 1;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  if p_desde is null or p_hasta is null or v_n not between 1 and 400 then raise exception 'fechas inválidas' using errcode = '22023'; end if;
  with v as materialized (select * from public.web_visitas where dia between p_desde and p_hasta),
       i as (select * from v where pagina = 'inicio')
  select jsonb_build_object(
    'desde_cuando', (select min(dia) from public.web_visitas),
    'paginas', (select coalesce(jsonb_object_agg(pagina, n), '{}') from (select pagina, count(*) n from v group by 1) x),
    'antes', (select jsonb_build_object('inicio', count(*) filter (where pagina = 'inicio'), 'pedido', count(*) filter (where pagina = 'pedido'))
                from public.web_visitas where dia between p_desde - v_n and p_desde - 1),
    'mediana', (select round(percentile_cont(0.5) within group (order by segundos))::int from i),
    'rapidas', (select count(*) from i where segundos < 10 and eventos = '{}'::jsonb),
    'dias', (select coalesce(jsonb_object_agg(dia, n), '{}') from (select dia, count(*) n from i group by 1) x),
    'horas', (select coalesce(jsonb_object_agg(h, n), '{}') from (select extract(hour from creada at time zone 'Europe/Madrid')::int h, count(*) n from i group by 1) x),
    'dispositivos', (select coalesce(jsonb_object_agg(dispositivo, n), '{}') from (select dispositivo, count(*) n from i group by 1) x),
    'idiomas', (select coalesce(jsonb_object_agg(coalesce(idioma, '?'), n), '{}') from (select idioma, count(*) n from i group by 1) x),
    'origenes', (select coalesce(jsonb_agg(jsonb_build_object('o', origen, 'c', campana, 'n', n)), '[]') from (select origen, campana, count(*) n from i group by 1, 2 order by 3 desc limit 60) x),
    'secciones', (select coalesce(jsonb_object_agg(k, jsonb_build_object('n', n, 'seg', seg)), '{}') from (
        select s.key k, count(*) n, round(percentile_cont(0.5) within group (order by s.value::int))::int seg
          from i, jsonb_each_text(i.secciones) s where s.value::int >= 2 group by 1) x),
    'ultimas', (select coalesce(jsonb_object_agg(ultima, n), '{}') from (select ultima, count(*) n from i where ultima is not null group by 1) x),
    'eventos', (select coalesce(jsonb_object_agg(k, n), '{}') from (select e.key k, count(*) n from i, jsonb_each_text(i.eventos) e group by 1) x),
    'pedido', (select coalesce(jsonb_object_agg(k, n), '{}') from (select e.key k, count(*) n from v, jsonb_each_text(v.eventos) e where v.pagina = 'pedido' group by 1) x),
    -- lo que de verdad entró en la base esos días
    'reales', jsonb_build_object(
      'reservas', (select count(*) from public.reservas where origen = 'web' and (creada at time zone 'Europe/Madrid')::date between p_desde and p_hasta),
      'pedidos', (select count(*) from public.pedidos_take where mesa is null and agora_centro is null and (creado at time zone 'Europe/Madrid')::date between p_desde and p_hasta),
      'consultas', (select count(*) from public.eventos_consultas where (creada at time zone 'Europe/Madrid')::date between p_desde and p_hasta))
  ) into r;
  return r;
end;
$$;
revoke all on function public.visitas_datos(date, date) from public, anon;
grant execute on function public.visitas_datos(date, date) to authenticated;

-- Limpieza diaria: nada de más de 13 meses.
do $$
begin
  perform cron.unschedule(jobid) from cron.job where jobname = 'terrys-limpiar-visitas';
  perform cron.schedule('terrys-limpiar-visitas', '27 4 * * *',
    'delete from public.web_visitas where dia < current_date - interval ''13 months''');
end;
$$;

notify pgrst, 'reload schema';


-- =====================================================================
-- Parte 46 · A los 12 meses se borran los datos personales de las reservas
-- y de las consultas de eventos (2026-12-30)
-- Queda lo que sirve para las cuentas del local: día, hora, cantidad de
-- personas, estado y de dónde vino. Se borran nombre, teléfono, email,
-- comentario, nota interna y el código para cancelar.
-- Corre sola todas las noches. Lo borrado no se puede recuperar.
-- Se puede correr más de una vez.
-- =====================================================================

create or replace function public._borrar_datos_viejos()
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_corte date := ((now() at time zone 'Europe/Madrid')::date - interval '12 months')::date;
  v_res int; v_con int;
begin
  -- Los 12 meses de una reserva cuentan desde el día de la mesa.
  update public.reservas
     set nombre = 'Datos borrados', telefono = 'sin teléfono', email = null,
         comentario = null, nota = null, codigo = null
   where fecha < v_corte and nombre <> 'Datos borrados';
  get diagnostics v_res = row_count;

  -- El asunto del aviso por mail al local puede llevar el nombre.
  update public.mails_enviados m
     set asunto = null
    from public.reservas r
   where m.reserva_id = r.id and r.fecha < v_corte and m.asunto is not null;

  -- Los de una consulta, desde que se hizo o desde el día del evento, lo que sea más tarde.
  update public.eventos_consultas
     set nombre = 'Datos borrados', telefono = 'sin teléfono', email = null,
         mensaje = null, nota = null
   where greatest((creada at time zone 'Europe/Madrid')::date, fecha) < v_corte
     and nombre <> 'Datos borrados';
  get diagnostics v_con = row_count;

  return jsonb_build_object('reservas', v_res, 'consultas', v_con);
end;
$$;
revoke all on function public._borrar_datos_viejos() from public, anon, authenticated;

do $$
begin
  perform cron.unschedule(jobid) from cron.job where jobname = 'terrys-borrar-datos-viejos';
  perform cron.schedule('terrys-borrar-datos-viejos', '37 4 * * *', 'select public._borrar_datos_viejos()');
end;
$$;

-- Comprobación: «programada» tiene que dar true. Las otras dos dicen a cuántas les toca hoy
-- (se borran esta noche; lo normal ahora es 0 y 0).
select exists (select 1 from cron.job where jobname = 'terrys-borrar-datos-viejos' and active) as programada,
       (select count(*) from public.reservas
         where fecha < (now() at time zone 'Europe/Madrid')::date - interval '12 months' and nombre <> 'Datos borrados') as reservas_a_limpiar,
       (select count(*) from public.eventos_consultas
         where greatest((creada at time zone 'Europe/Madrid')::date, fecha) < (now() at time zone 'Europe/Madrid')::date - interval '12 months'
           and nombre <> 'Datos borrados') as consultas_a_limpiar;

-- =====================================================================
-- PARTE 47 · Aviso al celular si el TPV deja de mirar los pedidos
-- El programa del TPV (enviar-pedidos.ps1) consulta a Supabase cada pocos segundos y deja la
-- hora en integraciones.ultimo_uso. Una tarea de Supabase la mira cada 2 minutos: si pasaron
-- 4 minutos sin noticias manda un aviso por ntfy. No depende del TPV: avisa aunque esté
-- apagado, sin internet o con el programa cortado.
--   · Cuándo: desde 1 hora antes de abrir hasta el cierre de cada turno (16:00 y 23:30), salvo
--     turnos marcados «cerrado» en el calendario. Fuera de eso, entre las 9:00 y las 24:00,
--     solo si entró un pedido que el TPV todavía no vio.
--   · Repite cada 10 minutos mientras siga caído, y enseguida si entra otro pedido.
--   · Cuando vuelve, avisa que ya anda.
-- =====================================================================

create table if not exists public.tpv_vigia (
  id       int primary key default 1 check (id = 1),
  revisado timestamptz,            -- última pasada de la tarea
  avisado  timestamptz,            -- último aviso de la caída en curso (null = todo bien)
  pedidos  int not null default 0  -- pedidos sin atender que decía ese aviso
);
insert into public.tpv_vigia (id) values (1) on conflict (id) do nothing;
alter table public.tpv_vigia enable row level security;
revoke all on public.tpv_vigia from public, anon, authenticated;

-- p_ahora existe para poder probarla con otra hora.
create or replace function public._vigilar_tpv(p_ahora timestamptz default now())
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  a       public.web_avisos;
  v       public.tpv_vigia;
  v_uso   timestamptz;
  v_loc   timestamp := p_ahora at time zone 'Europe/Madrid';
  v_hoy   date := v_loc::date;
  v_hora  time := v_loc::time;
  v_med   text; v_noc text;
  v_turno boolean;
  v_ped   int;
begin
  update public.tpv_vigia set revisado = now() where id = 1 returning * into v;
  select * into a from public.web_avisos where id = 1;
  if a.ntfy_tema is null then return 'sin avisos al celular'; end if;
  select ultimo_uso into v_uso from public.integraciones where nombre = 'agora';
  if v_uso is null then return 'el TPV nunca se conectó'; end if;

  if v_uso > p_ahora - interval '4 minutes' then
    if v.avisado is not null then
      update public.tpv_vigia set avisado = null, pedidos = 0 where id = 1;
      perform public._aviso_ntfy(a.ntfy_tema, 'El TPV volvió a funcionar',
        'Los pedidos de la web entran otra vez.', 'white_check_mark', 3);
      return 'volvió';
    end if;
    return 'bien';
  end if;

  select mediodia, noche into v_med, v_noc from public.reservas_dias where dia = v_hoy;
  v_turno := (v_hora >= a.abre_mediodia - interval '1 hour' and v_hora < time '16:00' and coalesce(v_med, 'abierto') <> 'cerrado')
          or (v_hora >= a.abre_noche    - interval '1 hour' and v_hora < time '23:30' and coalesce(v_noc, 'abierto') <> 'cerrado');
  select count(*) into v_ped from public.pedidos_take
   where creado > v_uso and creado <= p_ahora and estado <> 'cancelado';

  if not v_turno and not (v_ped > 0 and v_hora >= time '09:00') then return 'caído, fuera de horario'; end if;
  if v.avisado is not null and v.avisado > p_ahora - interval '10 minutes' and v_ped <= v.pedidos then
    return 'caído, ya avisado';
  end if;

  update public.tpv_vigia set avisado = p_ahora, pedidos = v_ped where id = 1;
  perform public._aviso_ntfy(a.ntfy_tema,
    case when v_ped > 0 then 'HAY ' || v_ped || case when v_ped = 1 then ' PEDIDO' else ' PEDIDOS' end || ' SIN ATENDER · el TPV no responde'
         else 'El TPV no está recibiendo pedidos' end,
    'Sin noticias desde el ' || to_char(v_uso at time zone 'Europe/Madrid', 'DD/MM') || ' a las '
      || to_char(v_uso at time zone 'Europe/Madrid', 'HH24:MI')
      || '. Los pedidos de la web no llegan a Ágora ni se imprimen.' || E'\n'
      || 'Mirá que el TPV esté prendido, con la sesión iniciada y con internet.',
    'rotating_light', 5);
  return 'avisado';
exception when others then
  raise warning 'vigilar TPV: %', sqlerrm;
  return 'error: ' || sqlerrm;
end;
$$;
revoke all on function public._vigilar_tpv(timestamptz) from public, anon, authenticated;

do $$
begin
  perform cron.unschedule(jobid) from cron.job where jobname = 'terrys-vigilar-tpv';
  perform cron.schedule('terrys-vigilar-tpv', '*/2 * * * *', 'select public._vigilar_tpv()');
end;
$$;

-- Prueba: al correr esta parte tiene que llegar este aviso al celular.
select public._aviso_ntfy(ntfy_tema, 'Vigilancia del TPV activada',
         'Si el TPV deja de recibir los pedidos de la web, te llega un aviso como este.', 'eyes', 3)
  from public.web_avisos where id = 1 and ntfy_tema is not null;

-- Comprobación: «programada» = true, y «ultima_vez_tpv» tiene que ser de hace unos segundos.
select exists (select 1 from cron.job where jobname = 'terrys-vigilar-tpv' and active) as programada,
       (select to_char(ultimo_uso at time zone 'Europe/Madrid', 'DD/MM HH24:MI:SS') from public.integraciones where nombre = 'agora') as ultima_vez_tpv;


-- =====================================================================
-- PARTE 48 · Visitas: Eventos y Trabajá con nosotros en su propia página
-- ---------------------------------------------------------------------
-- Eventos y Trabajá con nosotros salieron de la portada. Se cuentan aparte, sin
-- sumar visitas a la portada; en Administración → Visitas siguen apareciendo en
-- «Qué miran» y «Qué tocan». Se puede correr más de una vez.
-- =====================================================================
alter table public.web_visitas drop constraint if exists web_visitas_pagina_check;
alter table public.web_visitas add constraint web_visitas_pagina_check
  check (pagina in ('inicio', 'pedido', 'terraza', 'eventos', 'trabaja'));

create or replace function public.web_visita(p jsonb)
returns void
language plpgsql
volatile
security definer
set search_path = public
as $$
declare v_id uuid; v_hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  if p is null or pg_column_size(p) > 4000 or coalesce(p ->> 'id', '') !~ '^[0-9a-f-]{36}$' then return; end if;
  v_id := (p ->> 'id')::uuid;
  update public.web_visitas set
      segundos  = greatest(segundos, case when p ->> 'seg' ~ '^[0-9]{1,5}$' then least(7200, (p ->> 'seg')::int) else 0 end),
      secciones = secciones || public._visita_nums(p -> 'sec', 7200),
      eventos   = eventos   || public._visita_nums(p -> 'ev', 99),
      ultima    = case when p ->> 'ult' ~ '^[a-z0-9:_-]{1,30}$' then p ->> 'ult' else ultima end
    where id = v_id and creada > now() - interval '6 hours';
  if found then return; end if;
  if p ->> 'pag' not in ('inicio', 'pedido', 'terraza', 'eventos', 'trabaja') or p ->> 'pag' is null
     or (select count(*) from public.web_visitas where dia = v_hoy) >= 5000 then return; end if;
  insert into public.web_visitas (id, pagina, origen, campana, dispositivo, idioma, segundos, secciones, ultima, eventos)
  values (v_id, p ->> 'pag',
    coalesce(nullif(left(regexp_replace(lower(coalesce(p ->> 'ori', '')), '[^a-z0-9.-]', '', 'g'), 60), ''), 'directo'),
    nullif(left(regexp_replace(lower(coalesce(p ->> 'cam', '')), '[^a-z0-9._-]', '', 'g'), 40), ''),
    case when p ->> 'dis' in ('celular', 'tablet', 'compu') then p ->> 'dis' else 'compu' end,
    case when p ->> 'idi' ~ '^[a-z]{2}$' then p ->> 'idi' end,
    case when p ->> 'seg' ~ '^[0-9]{1,5}$' then least(7200, (p ->> 'seg')::int) else 0 end,
    public._visita_nums(p -> 'sec', 7200),
    case when p ->> 'ult' ~ '^[a-z0-9:_-]{1,30}$' then p ->> 'ult' end,
    public._visita_nums(p -> 'ev', 99))
  on conflict (id) do nothing;
exception when others then return;   -- contar visitas nunca molesta a la página
end;
$$;

create or replace function public.visitas_datos(p_desde date, p_hasta date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare r jsonb; v_n int := p_hasta - p_desde + 1;
begin
  if not public.es_admin() then raise exception 'sin permiso' using errcode = '42501'; end if;
  if p_desde is null or p_hasta is null or v_n not between 1 and 400 then raise exception 'fechas inválidas' using errcode = '22023'; end if;
  with v as materialized (select * from public.web_visitas where dia between p_desde and p_hasta),
       i as (select * from v where pagina = 'inicio'),
       w as (select * from v where pagina in ('inicio', 'eventos', 'trabaja'))   -- secciones y toques: también las páginas que salieron de la portada
  select jsonb_build_object(
    'desde_cuando', (select min(dia) from public.web_visitas),
    'paginas', (select coalesce(jsonb_object_agg(pagina, n), '{}') from (select pagina, count(*) n from v group by 1) x),
    'antes', (select jsonb_build_object('inicio', count(*) filter (where pagina = 'inicio'), 'pedido', count(*) filter (where pagina = 'pedido'))
                from public.web_visitas where dia between p_desde - v_n and p_desde - 1),
    'mediana', (select round(percentile_cont(0.5) within group (order by segundos))::int from i),
    'rapidas', (select count(*) from i where segundos < 10 and eventos = '{}'::jsonb),
    'dias', (select coalesce(jsonb_object_agg(dia, n), '{}') from (select dia, count(*) n from i group by 1) x),
    'horas', (select coalesce(jsonb_object_agg(h, n), '{}') from (select extract(hour from creada at time zone 'Europe/Madrid')::int h, count(*) n from i group by 1) x),
    'dispositivos', (select coalesce(jsonb_object_agg(dispositivo, n), '{}') from (select dispositivo, count(*) n from i group by 1) x),
    'idiomas', (select coalesce(jsonb_object_agg(coalesce(idioma, '?'), n), '{}') from (select idioma, count(*) n from i group by 1) x),
    'origenes', (select coalesce(jsonb_agg(jsonb_build_object('o', origen, 'c', campana, 'n', n)), '[]') from (select origen, campana, count(*) n from i group by 1, 2 order by 3 desc limit 60) x),
    'secciones', (select coalesce(jsonb_object_agg(k, jsonb_build_object('n', n, 'seg', seg)), '{}') from (
        select s.key k, count(*) n, round(percentile_cont(0.5) within group (order by s.value::int))::int seg
          from w, jsonb_each_text(w.secciones) s where s.value::int >= 2 group by 1) x),
    'ultimas', (select coalesce(jsonb_object_agg(ultima, n), '{}') from (select ultima, count(*) n from i where ultima is not null group by 1) x),
    'eventos', (select coalesce(jsonb_object_agg(k, n), '{}') from (select e.key k, count(*) n from w, jsonb_each_text(w.eventos) e group by 1) x),
    'pedido', (select coalesce(jsonb_object_agg(k, n), '{}') from (select e.key k, count(*) n from v, jsonb_each_text(v.eventos) e where v.pagina = 'pedido' group by 1) x),
    -- lo que de verdad entró en la base esos días
    'reales', jsonb_build_object(
      'reservas', (select count(*) from public.reservas where origen = 'web' and (creada at time zone 'Europe/Madrid')::date between p_desde and p_hasta),
      'pedidos', (select count(*) from public.pedidos_take where mesa is null and agora_centro is null and (creado at time zone 'Europe/Madrid')::date between p_desde and p_hasta),
      'consultas', (select count(*) from public.eventos_consultas where (creada at time zone 'Europe/Madrid')::date between p_desde and p_hasta))
  ) into r;
  return r;
end;
$$;

notify pgrst, 'reload schema';


-- =====================================================================
-- PARTE 49 · Movimientos de CaixaBank → marcar pagados en Compras
-- ---------------------------------------------------------------------
-- Lo usa la tarea diaria «banco-compras» de la Mac (con el mismo token que las facturas).
-- banco_revisados: cada aviso del banco que ya se miró (no se vuelve a revisar).
--   resultado: marcado | dudoso | faltante | ignorado | abono
-- banco_datos(token, ids, desde, hasta): SOLO LEE. Dice qué avisos ya se revisaron y
--   trae los gastos de Compras SIN pagar entre esas fechas, para comparar.
-- banco_anotar(token, datos): anota un aviso. Con resultado «marcado» pone Pagado en
--   ese gasto, pero solo si sigue sin pagar y el importe es exactamente el del banco.
--   No borra nada. El cambio queda en el registro de cambios como «Claude (banco)».
-- =====================================================================

create table if not exists public.banco_revisados (
  id         text primary key,                 -- id del correo del banco
  empresa    text not null default 'terrys-burgers-sl',
  fecha      date,
  tipo       text,                             -- cargo | abono
  concepto   text,
  importe    numeric(12,2),
  resultado  text not null check (resultado in ('marcado', 'dudoso', 'faltante', 'ignorado', 'abono')),
  mov_id     bigint,
  nota       text,
  cuando     timestamptz not null default now()
);
alter table public.banco_revisados enable row level security;
revoke all on public.banco_revisados from anon, authenticated;
grant select on public.banco_revisados to authenticated;
drop policy if exists banco_revisados_ver on public.banco_revisados;
create policy banco_revisados_ver on public.banco_revisados for select to authenticated using (public.es_admin());

create or replace function public.banco_datos(p_token text, p_ids text[], p_desde date, p_hasta date, p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public._token_valido('facturas', p_token) then raise exception 'token inválido' using errcode = '28000'; end if;
  if p_desde is null or p_hasta is null or p_hasta - p_desde > 200 then raise exception 'fechas inválidas' using errcode = '22023'; end if;
  return jsonb_build_object(
    'revisados', (select coalesce(jsonb_object_agg(id, jsonb_build_object('resultado', resultado, 'mov_id', mov_id)), '{}')
                    from public.banco_revisados where id = any(coalesce(p_ids, '{}'))),
    'esperando', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'fecha', fecha, 'concepto', concepto, 'importe', importe, 'resultado', resultado, 'nota', nota) order by fecha), '[]')
                    from public.banco_revisados where empresa = p_empresa and resultado in ('dudoso', 'faltante')),
    'egresos', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'fecha', fecha, 'egreso', egreso, 'detalle', detalle, 'tipo', tipo,
                   'desde', desde, 'hacia', hacia, 'estado', estado, 'factura', factura, 'revisar', revisar) order by fecha, id), '[]')
                  from public.movimientos
                 where empresa = p_empresa and not pagado and coalesce(egreso, 0) > 0 and fecha between p_desde and p_hasta));
end;
$$;
revoke all on function public.banco_datos(text, text[], date, date, text) from public;
grant execute on function public.banco_datos(text, text[], date, date, text) to anon, authenticated;

-- p: {id, fecha, tipo, concepto, importe, resultado, mov_id, nota}
create or replace function public.banco_anotar(p_token text, p jsonb, p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare v_id text := nullif(btrim(p ->> 'id'), ''); v_res text := p ->> 'resultado'; v_mov bigint; v_imp numeric(12,2);
        ya public.banco_revisados; m public.movimientos;
begin
  if not public._token_valido('facturas', p_token) then raise exception 'token inválido' using errcode = '28000'; end if;
  if v_id is null or v_res is null or v_res not in ('marcado', 'dudoso', 'faltante', 'ignorado', 'abono') then
    raise exception 'datos inválidos' using errcode = '22023'; end if;
  select * into ya from public.banco_revisados where id = v_id;
  -- lo ya resuelto no se toca; lo que esperaba respuesta (dudoso / faltante) sí se puede resolver
  if ya.id is not null and ya.resultado not in ('dudoso', 'faltante') then
    return jsonb_build_object('estado', 'ya revisado', 'resultado', ya.resultado, 'mov_id', ya.mov_id);
  end if;
  v_imp := round((p ->> 'importe')::numeric, 2);
  if v_res = 'marcado' then
    v_mov := (p ->> 'mov_id')::bigint;
    select * into m from public.movimientos where id = v_mov and empresa = p_empresa for update;
    if m.id is null then return jsonb_build_object('estado', 'error', 'error', 'ese gasto no existe'); end if;
    if m.pagado then return jsonb_build_object('estado', 'error', 'error', 'ese gasto ya estaba pagado'); end if;
    if coalesce(m.egreso, 0) <> v_imp then return jsonb_build_object('estado', 'error', 'error', 'el importe no coincide'); end if;
    update public.movimientos set pagado = true, actualizado_por = 'Claude (banco)' where id = v_mov;
  end if;
  insert into public.banco_revisados (id, empresa, fecha, tipo, concepto, importe, resultado, mov_id, nota)
  values (v_id, p_empresa, (p ->> 'fecha')::date, p ->> 'tipo', left(p ->> 'concepto', 200), v_imp, v_res, v_mov, left(p ->> 'nota', 500))
  on conflict (id) do update set resultado = excluded.resultado, mov_id = excluded.mov_id, nota = excluded.nota, cuando = now();
  return jsonb_build_object('estado', 'ok', 'resultado', v_res, 'mov_id', v_mov);
end;
$$;
revoke all on function public.banco_anotar(text, jsonb, text) from public;
grant execute on function public.banco_anotar(text, jsonb, text) to anon, authenticated;

notify pgrst, 'reload schema';


-- =====================================================================
-- PARTE 49b · banco_datos también trae los gastos YA pagados de las fechas pedidas
-- ---------------------------------------------------------------------
-- Sirve para distinguir «este cargo ya estaba marcado como pagado» de «este cargo
-- no está en Compras». Solo lee, no cambia nada.
-- =====================================================================
create or replace function public.banco_datos(p_token text, p_ids text[], p_desde date, p_hasta date, p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public._token_valido('facturas', p_token) then raise exception 'token inválido' using errcode = '28000'; end if;
  if p_desde is null or p_hasta is null or p_hasta - p_desde > 200 then raise exception 'fechas inválidas' using errcode = '22023'; end if;
  return jsonb_build_object(
    'revisados', (select coalesce(jsonb_object_agg(id, jsonb_build_object('resultado', resultado, 'mov_id', mov_id)), '{}')
                    from public.banco_revisados where id = any(coalesce(p_ids, '{}'))),
    'esperando', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'fecha', fecha, 'concepto', concepto, 'importe', importe, 'resultado', resultado, 'nota', nota) order by fecha), '[]')
                    from public.banco_revisados where empresa = p_empresa and resultado in ('dudoso', 'faltante')),
    'egresos', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'fecha', fecha, 'egreso', egreso, 'detalle', detalle, 'tipo', tipo,
                   'desde', desde, 'hacia', hacia, 'estado', estado, 'factura', factura, 'revisar', revisar) order by fecha, id), '[]')
                  from public.movimientos
                 where empresa = p_empresa and not pagado and coalesce(egreso, 0) > 0 and fecha between p_desde and p_hasta),
    'pagados', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'fecha', fecha, 'egreso', egreso, 'detalle', detalle, 'tipo', tipo,
                   'desde', desde, 'hacia', hacia) order by fecha, id), '[]')
                  from public.movimientos
                 where empresa = p_empresa and pagado and coalesce(egreso, 0) > 0 and fecha between greatest(p_desde, p_hasta - 45) and p_hasta));
end;
$$;
notify pgrst, 'reload schema';


-- =====================================================================
-- PARTE 49c · Agregar a Compras un cargo del banco que no estaba (con tu OK)
-- ---------------------------------------------------------------------
-- banco_agregar(token, datos): crea la fila en Compras YA PAGADA, sin factura y sin
--   archivo, para que después la tarea de facturas de Drive la encuentre y la vincule
--   sola (mismo importe, fecha ± 5 días). Anota el aviso del banco como «agregado».
--   Si ese aviso ya estaba resuelto, no hace nada.
-- datos: {id, fecha, importe, concepto, hacia, detalle, tipo, desde, nota}
-- =====================================================================
alter table public.banco_revisados drop constraint if exists banco_revisados_resultado_check;
alter table public.banco_revisados add constraint banco_revisados_resultado_check
  check (resultado in ('marcado', 'agregado', 'dudoso', 'faltante', 'ignorado', 'abono'));

create or replace function public.banco_agregar(p_token text, p jsonb, p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare v_id text := nullif(btrim(p ->> 'id'), ''); v_imp numeric(12,2); v_fecha date; v_mov bigint; ya public.banco_revisados;
begin
  if not public._token_valido('facturas', p_token) then raise exception 'token inválido' using errcode = '28000'; end if;
  v_imp := round((p ->> 'importe')::numeric, 2); v_fecha := (p ->> 'fecha')::date;
  if v_id is null or v_fecha is null or v_imp is null or v_imp <= 0 or coalesce(btrim(p ->> 'hacia'), '') = '' then
    raise exception 'datos inválidos: hacen falta id, fecha, importe y hacia' using errcode = '22023'; end if;
  select * into ya from public.banco_revisados where id = v_id;
  if ya.id is not null and ya.resultado not in ('dudoso', 'faltante') then
    return jsonb_build_object('estado', 'ya revisado', 'resultado', ya.resultado, 'mov_id', ya.mov_id);
  end if;
  insert into public.movimientos (empresa, fecha, egreso, detalle, tipo, desde, hacia, estado, informacion, factura, pagado, comentarios, creado_por)
  values (p_empresa, v_fecha, v_imp, left(coalesce(p ->> 'detalle', ''), 200), left(coalesce(p ->> 'tipo', ''), 60),
          left(coalesce(nullif(p ->> 'desde', ''), 'CAIXA'), 60), left(p ->> 'hacia', 100), 'Pendiente',
          'Banco: ' || left(coalesce(p ->> 'concepto', ''), 150), '', true, left(coalesce(p ->> 'nota', ''), 300), 'Claude (banco)')
  returning id into v_mov;
  insert into public.banco_revisados (id, empresa, fecha, tipo, concepto, importe, resultado, mov_id, nota)
  values (v_id, p_empresa, v_fecha, 'cargo', left(p ->> 'concepto', 200), v_imp, 'agregado', v_mov, left(p ->> 'nota', 500))
  on conflict (id) do update set resultado = 'agregado', mov_id = excluded.mov_id, cuando = now();
  return jsonb_build_object('estado', 'ok', 'mov_id', v_mov);
end;
$$;
revoke all on function public.banco_agregar(text, jsonb, text) from public;
grant execute on function public.banco_agregar(text, jsonb, text) to anon, authenticated;

notify pgrst, 'reload schema';


-- =====================================================================
-- PARTE 49d · Los cargos del banco se cargan con Información vacía
-- ---------------------------------------------------------------------
-- En Información solo va el link de la factura (lo pone la tarea de facturas de Drive).
-- Arregla además las 7 filas cargadas el 01/01/2027 desde el banco:
--   · comisiones del TPV virtual (3130, 3131, 3132): comentario «COMISION BANCO»
--   · TGSS (3128, 3129): Hacia «Hacienda»
--   · todas (3126 a 3132): Información vacía
-- =====================================================================
create or replace function public.banco_agregar(p_token text, p jsonb, p_empresa text default 'terrys-burgers-sl')
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare v_id text := nullif(btrim(p ->> 'id'), ''); v_imp numeric(12,2); v_fecha date; v_mov bigint; ya public.banco_revisados;
begin
  if not public._token_valido('facturas', p_token) then raise exception 'token inválido' using errcode = '28000'; end if;
  v_imp := round((p ->> 'importe')::numeric, 2); v_fecha := (p ->> 'fecha')::date;
  if v_id is null or v_fecha is null or v_imp is null or v_imp <= 0 or coalesce(btrim(p ->> 'hacia'), '') = '' then
    raise exception 'datos inválidos: hacen falta id, fecha, importe y hacia' using errcode = '22023'; end if;
  select * into ya from public.banco_revisados where id = v_id;
  if ya.id is not null and ya.resultado not in ('dudoso', 'faltante') then
    return jsonb_build_object('estado', 'ya revisado', 'resultado', ya.resultado, 'mov_id', ya.mov_id);
  end if;
  insert into public.movimientos (empresa, fecha, egreso, detalle, tipo, desde, hacia, estado, informacion, factura, pagado, comentarios, creado_por)
  values (p_empresa, v_fecha, v_imp, left(coalesce(p ->> 'detalle', ''), 200), left(coalesce(p ->> 'tipo', ''), 60),
          left(coalesce(nullif(p ->> 'desde', ''), 'CAIXA'), 60), left(p ->> 'hacia', 100), 'Pendiente',
          '', '', true, left(coalesce(p ->> 'nota', ''), 300), 'Claude (banco)')
  returning id into v_mov;
  insert into public.banco_revisados (id, empresa, fecha, tipo, concepto, importe, resultado, mov_id, nota)
  values (v_id, p_empresa, v_fecha, 'cargo', left(p ->> 'concepto', 200), v_imp, 'agregado', v_mov, left(p ->> 'nota', 500))
  on conflict (id) do update set resultado = 'agregado', mov_id = excluded.mov_id, cuando = now();
  return jsonb_build_object('estado', 'ok', 'mov_id', v_mov);
end;
$$;

update public.movimientos set informacion = '', actualizado_por = 'Claude (banco)'
 where id between 3126 and 3132 and creado_por = 'Claude (banco)' and informacion like 'Banco:%';
update public.movimientos set comentarios = 'COMISION BANCO', actualizado_por = 'Claude (banco)'
 where id in (3130, 3131, 3132) and creado_por = 'Claude (banco)';
update public.movimientos set hacia = 'Hacienda', actualizado_por = 'Claude (banco)'
 where id in (3128, 3129) and creado_por = 'Claude (banco)';

notify pgrst, 'reload schema';
