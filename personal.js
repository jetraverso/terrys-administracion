/* Terry's Administración · solapa Personal (antes Terry's Horarios, horarios.terrysburgers.com)
   Semana, Planificar, Mes, Sueldos, Fichajes y Ajustes del personal. Lo que antes pedía el PIN
   del dueño ahora se hace acá con el usuario del admin; la pantalla de fichaje sigue en
   horarios.terrysburgers.com (dispositivo aceptado + PIN de cada empleado).
   Datos: funciones hr_* de Supabase (schema.sql parte 36). Sin Supabase (modo demo) guarda en
   este navegador. Todo vive dentro de un shadow root para que sus estilos no se mezclen con los
   del resto del admin. */
(function(){
'use strict';

const CSS=`
:host{display:block;
  --cocina:#e0693f; --cocina-soft:#40221a; --cocina-ink:#f4b9a1;
  --camarero:#5c9fc4; --camarero-soft:#1b2f3b; --camarero-ink:#b6d6e8;
  --dueno:#9d8bd6; --dueno-soft:#2a2440; --dueno-ink:#cfc4f0;
  --festivo:#e8c14a; --festivo-soft:#3a3010; --festivo-ink:#f1dc8f;
  --pill-off:#221f1b; --pill-off-ink:#5d574d; --hr-shadow:0 12px 30px rgba(0,0,0,.5);
  color:var(--ink);font-family:var(--body);font-size:15px;line-height:1.4}
*{box-sizing:border-box}
button,input,select{font:inherit;color:inherit}
button{cursor:pointer;touch-action:manipulation;-webkit-tap-highlight-color:transparent}
button:focus-visible,input:focus-visible,select:focus-visible{outline:2px solid var(--camarero);outline-offset:2px}
h1,h2,h3{margin:0;font-weight:400;text-wrap:balance}
.num{font-variant-numeric:tabular-nums}
[hidden]{display:none!important}

/* ---------- subsolapas ---------- */
.subnav{display:flex;gap:6px;flex-wrap:wrap;align-items:center;margin-bottom:16px}
.subnav button{background:var(--surface);border:1px solid var(--line-2);border-radius:999px;padding:7px 15px;font-weight:600}
.subnav button.on{background:var(--ink);color:var(--paper);border-color:var(--ink)}
.subnav button .n{display:inline-block;min-width:18px;padding:0 5px;margin-left:5px;border-radius:9px;background:var(--warn);color:#141311;font-size:12px;line-height:18px;text-align:center}
.subnav .sync{margin-left:auto;font-size:12px;letter-spacing:.06em;text-transform:uppercase;color:var(--muted)}
.subnav .sync.err{color:var(--danger)}
.aviso-disp{background:var(--warn-soft,#3a3010);color:var(--warn);border-radius:10px;padding:10px 14px;font-weight:600;font-size:14px;margin-bottom:14px;display:flex;gap:12px;align-items:center;flex-wrap:wrap}
.aviso-disp button{background:none;border:1px solid currentColor;color:inherit;border-radius:8px;padding:5px 10px;font-weight:700}

/* ---------- layout ---------- */
.view{display:none}.view.on{display:block}
.toolbar{display:flex;align-items:center;gap:12px;flex-wrap:wrap;margin-bottom:16px}
.period{font-family:var(--display);font-size:38px;letter-spacing:.03em;line-height:1}
.period small{font-family:var(--body);font-size:14px;letter-spacing:.02em;color:var(--muted);margin-left:10px}
.nav{display:flex;gap:4px}
.nav button,.btn{background:var(--surface);border:1px solid var(--line-2);border-radius:8px;padding:7px 12px;font-weight:600}
.nav button:hover,.btn:hover{border-color:var(--ink-2)}
.btn.primary{background:var(--ink);color:var(--paper);border-color:var(--ink)}
.btn.danger{color:var(--danger)}
.legend{margin-left:auto;display:flex;gap:14px;font-size:13px;color:var(--ink-2);flex-wrap:wrap;align-items:center}
.legend span{display:flex;align-items:center;gap:6px}
.sw{width:12px;height:12px;border-radius:3px}
.hint{color:var(--muted);font-size:13px;margin-top:10px}

/* ---------- semana ---------- */
.gridwrap{overflow-x:auto;background:var(--surface);border:1px solid var(--line);border-radius:12px}
table.grid{border-collapse:separate;border-spacing:0;width:100%;min-width:800px;table-layout:fixed}
.grid th,.grid td{border-bottom:1px solid var(--line);padding:0;vertical-align:top}
.grid thead th{position:sticky;top:0;background:var(--surface);z-index:2;text-align:left;padding:8px 6px 6px;font-weight:500}
.grid th.day .dow{font-size:12px;letter-spacing:.14em;text-transform:uppercase;color:var(--muted)}
.grid th.day .dn{font-family:var(--display);font-size:24px;line-height:1;margin-top:2px;display:flex;align-items:center;gap:6px;flex-wrap:wrap}
.grid th.day.hoy .dn{color:var(--camarero)}
.grid th.day.festivo{background:var(--festivo-soft)}
.fbadge{font-family:var(--body);font-size:10px;letter-spacing:.12em;text-transform:uppercase;background:var(--festivo);color:#1a1400;padding:2px 6px;border-radius:4px;font-weight:700}
.fname{font-size:12px;color:var(--festivo-ink);margin-top:2px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;max-width:120px}
.grid th.day button.fest{margin-top:4px;background:none;border:0;padding:0;font-size:11px;color:var(--muted);text-decoration:underline dotted;text-underline-offset:3px}
.grid th.emp,.grid td.emp{position:sticky;left:0;background:var(--surface);z-index:3;width:112px;padding:8px 10px;border-right:1px solid var(--line);overflow:hidden}
.emp .name{white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-weight:700;font-size:16px}
.grid thead th.emp{z-index:4}
.rol{display:inline-block;font-size:11px;letter-spacing:.12em;text-transform:uppercase;font-weight:700;padding:2px 7px;border-radius:4px;margin-top:3px}
.rol.cocina{background:var(--cocina-soft);color:var(--cocina-ink)}
.rol.camarero{background:var(--camarero-soft);color:var(--camarero-ink)}
.rol.dueno{background:var(--dueno-soft);color:var(--dueno-ink)}
.grid td.day{padding:5px 4px}
.grid td.day.festivo{background:var(--festivo-soft)}
.grid td.day.hoy{box-shadow:inset 2px 0 0 var(--camarero)}
.pill{display:flex;align-items:center;justify-content:space-between;gap:4px;flex-wrap:wrap;width:100%;border:1px solid transparent;border-radius:7px;padding:5px 7px;margin-bottom:4px;font-size:12px;font-weight:600;background:var(--pill-off);color:var(--pill-off-ink);text-align:left;user-select:none;-webkit-user-select:none;transition:transform .08s}
.pill:last-child{margin-bottom:0}
.pill:active{transform:scale(.97)}
.pill .lab{letter-spacing:.05em;text-transform:uppercase;font-size:10px}
.pill .hs{font-size:11px;font-weight:500;opacity:.85}
.pill.on.cocina{background:var(--cocina);color:#fff}
.pill.on.camarero{background:var(--camarero);color:#fff}
.pill.on.dueno{background:var(--dueno);color:#fff}
.pill.on.fich{outline:2px solid var(--ok);outline-offset:-2px}
.pill.on.fich .hs::before{content:"✓ "}
.pill.on.abierto{outline:2px dashed var(--warn);outline-offset:-2px}
.pill.on.manual .hs::before{content:"✎ "}
.pill.on.falta{background:var(--pill-off);color:var(--danger);outline:2px dashed var(--danger);outline-offset:-2px}
.pill.on.falta .lab{text-decoration:line-through}
.pill.on.extra{box-shadow:inset 0 0 0 2px rgba(255,255,255,.75)}
.mini.on.falta{background:var(--pill-off);color:var(--danger);outline:2px dashed var(--danger);outline-offset:-2px;text-decoration:line-through}
.mini.on.extra{box-shadow:inset 0 0 0 2px rgba(255,255,255,.75)}
.seg{display:flex;gap:4px}
.seg button{flex:1;background:var(--paper);border:1px solid var(--line-2);border-radius:7px;padding:6px 4px;font-size:12px;font-weight:600}
.seg button.on{background:var(--ink);color:var(--paper);border-color:var(--ink)}
.seg button[data-m="falta"].on{background:var(--danger);border-color:var(--danger);color:#fff}
.grid td.tot{padding:8px 8px;border-left:1px solid var(--line);background:var(--surface-2)}
.grid th.tot{background:var(--surface-2);border-left:1px solid var(--line);width:108px}
.tot .big{font-family:var(--display);font-size:22px;line-height:1}
.tot .sub{font-size:11px;color:var(--muted);margin-top:3px}
.tot .fest{font-size:12px;color:var(--festivo-ink);font-weight:600}
.tot .real{font-size:12px;color:var(--ok);font-weight:700;margin-top:2px}
.grid tfoot td{background:var(--surface-2);padding:6px 4px;font-size:11px;color:var(--ink-2);border-bottom:0}
.grid tfoot td.emp{font-weight:600;color:var(--muted);letter-spacing:.1em;text-transform:uppercase;font-size:11px}
.cov{display:flex;flex-direction:column;gap:3px}
.cov div{display:flex;gap:4px;align-items:center;flex-wrap:wrap}
.cov .k{width:12px;color:var(--muted);font-weight:700}
.cov b.c{color:var(--cocina)}.cov b.s{color:var(--camarero)}.cov b.d{color:var(--dueno)}
.cov .zero{color:var(--danger);font-weight:700}

/* ---------- popover ---------- */
.pop{position:fixed;z-index:50;background:var(--surface);border:1px solid var(--line-2);border-radius:12px;box-shadow:var(--hr-shadow);padding:14px;width:280px;display:none}
.pop.on{display:block}
.pop h3{font-family:var(--display);font-size:22px;letter-spacing:.03em}
.pop .meta{font-size:13px;color:var(--muted);margin-bottom:10px}
.pop label{display:block;font-size:12px;color:var(--muted);margin:8px 0 4px;letter-spacing:.06em;text-transform:uppercase}
.pop input{width:100%;padding:7px 9px;border:1px solid var(--line-2);border-radius:7px;background:var(--paper)}
.pop .row{display:flex;gap:6px;margin-top:12px}
.pop .row .btn{flex:1;padding:7px 8px;font-size:13px}
.fichinfo{background:var(--ok-soft);color:var(--ok);border-radius:7px;padding:7px 9px;font-size:13px;font-weight:600}
.fotos{display:flex;gap:8px;margin:8px 0 2px}
.fotos figure{margin:0;flex:1;text-align:center;font-size:11px;color:var(--muted)}
.fotos img{width:100%;height:150px;object-fit:cover;border-radius:8px;display:block;margin-bottom:3px;cursor:zoom-in;background:var(--surface-2);transform:scaleX(-1)}

/* ---------- mes ---------- */
.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:10px;margin-bottom:18px}
.card{background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:12px 14px}
.card .k{font-size:11px;letter-spacing:.14em;text-transform:uppercase;color:var(--muted)}
.card .v{font-family:var(--display);font-size:34px;line-height:1;margin-top:4px}
.card .s{font-size:12px;color:var(--muted);margin-top:4px}
.card.fest{background:var(--festivo-soft);border-color:transparent}
.card.fest .v{color:var(--festivo-ink)}
table.tbl{width:100%;border-collapse:collapse;background:var(--surface);border:1px solid var(--line);border-radius:12px;overflow:hidden;min-width:600px}
.tblwrap{overflow-x:auto;border-radius:12px}
.tbl th,.tbl td{padding:8px 8px;border-bottom:1px solid var(--line);text-align:right}
.tbl th{font-size:10px;letter-spacing:.07em;text-transform:uppercase;color:var(--muted);font-weight:600;background:var(--surface-2)}
.tbl th:first-child,.tbl td:first-child{text-align:left}
.tbl td.h{font-family:var(--display);font-size:19px;line-height:1}
.tbl td.fh{color:var(--festivo-ink);font-weight:600}
.tbl td.rh{color:var(--ok);font-weight:700}
.tbl td.rh small{color:var(--muted);font-weight:500}
.tbl tfoot td{font-weight:700;background:var(--surface-2);border-bottom:0}
.wk{display:flex;gap:3px;align-items:flex-end;height:26px;justify-content:flex-end}
.wk i{display:block;width:14px;background:var(--line-2);border-radius:2px 2px 0 0;min-height:2px}
.wk i.c{background:var(--cocina)}.wk i.s{background:var(--camarero)}.wk i.d{background:var(--dueno)}
.festlist{margin-top:18px;font-size:14px;color:var(--ink-2)}
.festlist b{color:var(--festivo-ink)}

/* ---------- planificar ---------- */
.plantilla{background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:14px 16px;margin-bottom:16px}
.plantilla h2{font-family:var(--display);font-size:24px;letter-spacing:.03em}
.plantilla p{margin:4px 0 12px;color:var(--ink-2);font-size:14px}
.plantilla table{border-collapse:collapse}
.plantilla th{font-size:11px;letter-spacing:.12em;text-transform:uppercase;color:var(--muted);font-weight:600;padding:4px 6px;text-align:center}
.plantilla th:first-child{text-align:left}
.plantilla td{padding:3px 6px;text-align:center}
.plantilla td:first-child{text-align:left;font-weight:700;white-space:nowrap;padding-right:14px}
.tcell{display:flex;gap:3px;justify-content:center}
.mini{width:30px;height:24px;border-radius:5px;border:1px solid transparent;background:var(--pill-off);color:var(--pill-off-ink);font-size:11px;font-weight:700;padding:0;line-height:1}
.mini.on.cocina{background:var(--cocina);color:#fff}.mini.on.camarero{background:var(--camarero);color:#fff}.mini.on.dueno{background:var(--dueno);color:#fff}
.mini.on.fich{outline:2px solid var(--ok);outline-offset:-2px}.mini.on.abierto{outline:2px dashed var(--warn);outline-offset:-2px}
.pl-actions{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-top:10px}
.pl-actions .msg{color:var(--ok);font-weight:600;font-size:14px}
table.pgrid{border-collapse:separate;border-spacing:0;width:100%;table-layout:fixed;min-width:820px}
.pgrid th,.pgrid td{border-bottom:1px solid var(--line);padding:0}
.pgrid thead th{position:sticky;top:0;background:var(--surface);z-index:2;padding:6px 0 5px;text-align:center;font-weight:500}
.pgrid th.d .dow{font-size:9px;letter-spacing:.04em;text-transform:uppercase;color:var(--muted)}
.pgrid th.d .dn{font-family:var(--display);font-size:16px;line-height:1}
.pgrid th.d.fin .dow{color:var(--camarero)}
.pgrid th.d.festivo,.pgrid td.d.festivo{background:var(--festivo-soft)}
.pgrid th.d.hoy .dn{color:var(--camarero)}
.pgrid th.emp,.pgrid td.emp{position:sticky;left:0;background:var(--surface);z-index:3;width:100px;padding:6px 8px;text-align:left;border-right:1px solid var(--line);overflow:hidden}
.pgrid td.emp .name{font-size:14px}
.pgrid thead th.emp{z-index:4}
.pgrid td.d{padding:3px 1px;vertical-align:top}
.pgrid td.d .mini{width:100%;min-width:0;height:20px;font-size:10px;border-radius:4px;display:block;margin-bottom:2px}
.pgrid td.tot{padding:6px 6px;border-left:1px solid var(--line);background:var(--surface-2);text-align:right;overflow:hidden}
.pgrid th.tot{background:var(--surface-2);border-left:1px solid var(--line);width:74px}
.pgrid tfoot td{background:var(--surface-2);padding:6px 2px;font-size:11px;color:var(--ink-2);text-align:center;border-bottom:0}
.pgrid tfoot td.emp{font-weight:600;color:var(--muted);letter-spacing:.1em;text-transform:uppercase;font-size:11px}
.pgrid tfoot .zero{color:var(--danger);font-weight:700}

/* ---------- sueldos ---------- */
.sopts{display:flex;gap:16px;flex-wrap:wrap;align-items:center;background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:12px 16px;margin-bottom:16px;font-size:14px}
.sopts label{display:flex;align-items:center;gap:8px}
.sopts select,.sopts input{padding:6px 8px;border:1px solid var(--line-2);border-radius:7px;background:var(--paper)}
.sopts input{width:70px;text-align:right}
.tbl input.pi,.tbl select.ps{padding:6px 8px;border:1px solid var(--line-2);border-radius:7px;background:var(--paper);font-variant-numeric:tabular-nums}
.tbl input.pi{width:68px;text-align:right;padding:5px 6px}
.tbl select.ps{width:98px;padding:5px 4px}
.tbl td.eur{font-family:var(--display);font-size:20px;line-height:1;white-space:nowrap}
.tbl td .eq{font-size:12px;color:var(--muted);display:block;margin-top:3px;font-family:var(--body)}
.tbl td.dim{color:var(--muted)}
.tbl input.pi.neg{color:var(--danger)}
.sfoot{display:flex;gap:10px;align-items:center;margin-top:12px;flex-wrap:wrap}
.sfoot .msg{color:var(--ok);font-weight:600;font-size:14px}

/* ---------- fichajes ---------- */
.ffil{display:flex;gap:10px;flex-wrap:wrap;align-items:center;margin-left:auto}
.ffil select{padding:7px 9px;border:1px solid var(--line-2);border-radius:8px;background:var(--surface)}
.tbl tr.dia td{background:var(--surface-2);font-weight:700;text-align:left;padding:8px 12px;font-size:13px;letter-spacing:.04em}
.tbl tr.dia td .fb{margin-left:8px}
.tbl tr.dia.festivo td{background:var(--festivo-soft);color:var(--festivo-ink)}
.tbl td.tl{text-align:left}
.tpill{display:inline-block;font-size:11px;letter-spacing:.1em;text-transform:uppercase;font-weight:700;padding:3px 8px;border-radius:5px;background:var(--surface-2);color:var(--ink-2)}
.tpill.m{background:#3d2c0c;color:#f5c778}.tpill.n{background:#26243d;color:#c9c3f2}
.th{width:45px;height:60px;object-fit:cover;border-radius:7px;background:var(--surface-2);display:inline-block;cursor:zoom-in;transform:scaleX(-1);vertical-align:middle}
.th.none{cursor:default;opacity:.35;background:repeating-linear-gradient(45deg,var(--surface-2),var(--surface-2) 6px,var(--line) 6px,var(--line) 8px)}
.tbl td.abierto{color:var(--warn);font-weight:700}
.tbl td.hreal{font-family:var(--display);font-size:19px;line-height:1}
.auto-tag{display:inline-block;font-size:10px;letter-spacing:.1em;text-transform:uppercase;font-weight:700;padding:2px 5px;border-radius:4px;background:var(--surface-2);color:var(--warn);margin-left:4px;vertical-align:middle}
.btn.mini2{padding:4px 9px;font-size:12px}

/* ---------- editar fichaje ---------- */
#fEdit{position:fixed;inset:0;z-index:60;background:rgba(0,0,0,.55);display:none;align-items:center;justify-content:center;padding:20px}
#fEdit.on{display:flex}
.fe-box{background:var(--surface);color:var(--ink);border-radius:16px;padding:22px;width:min(420px,100%);box-shadow:var(--hr-shadow)}
.fe-box h2{font-family:var(--display);font-size:28px;letter-spacing:.03em;margin-bottom:4px}
.fe-box .sub{color:var(--muted);font-size:13px;margin-bottom:12px}
.fe-grid{display:grid;grid-template-columns:1fr 1fr;gap:10px}
.fe-grid label{display:flex;flex-direction:column;gap:4px;font-size:12px;letter-spacing:.06em;text-transform:uppercase;color:var(--muted)}
.fe-grid label.full{grid-column:1 / -1}
.fe-grid input,.fe-grid select{padding:9px 10px;border:1px solid var(--line-2);border-radius:8px;background:var(--paper);font-size:15px;text-transform:none;letter-spacing:0;color:var(--ink);width:100%;min-width:0}
.fe-act{display:flex;gap:8px;margin-top:16px;flex-wrap:wrap}
.fe-act .btn{flex:1}
.fe-err{color:var(--danger);font-weight:600;font-size:13px;min-height:18px;margin-top:8px}
#fotoBig{position:fixed;inset:0;z-index:120;background:rgba(0,0,0,.85);display:none;align-items:center;justify-content:center;cursor:zoom-out}
#fotoBig.on{display:flex}
#fotoBig img{max-width:92vw;max-height:92vh;border-radius:12px;transform:scaleX(-1)}

/* ---------- ajustes ---------- */
.set{display:grid;grid-template-columns:1fr 1fr;gap:18px}
@media (max-width:860px){.set{grid-template-columns:1fr}}
.panel{background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:16px 18px}
.panel h2{font-family:var(--display);font-size:26px;letter-spacing:.03em;margin-bottom:10px}
.panel p{margin:0 0 10px;color:var(--ink-2);font-size:14px}
.panel .row{display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin-bottom:8px}
.panel input,.panel select{padding:7px 9px;border:1px solid var(--line-2);border-radius:7px;background:var(--paper)}
.panel input[type=text]{min-width:120px}
.panel input.pin{width:80px;letter-spacing:.2em}
.panel input.short{width:80px}
.panel a{color:var(--camarero)}
.emprow{display:grid;grid-template-columns:24px minmax(110px,1fr) 118px 78px auto 22px;gap:8px;align-items:center;margin-bottom:8px}
.emprow input[type=text],.emprow select{width:100%;min-width:0}
.emprow input.pin{width:78px}
@media (max-width:520px){.emprow{grid-template-columns:24px 1fr 1fr;grid-template-rows:auto auto}.emprow .tog{grid-column:3}}
.emprow .idx{font-family:var(--display);font-size:18px;color:var(--muted)}
.emprow .tog{display:flex;align-items:center;gap:5px;font-size:13px;color:var(--ink-2);white-space:nowrap}
.emprow.off input[type=text]{color:var(--muted)}
.emprow .x{font-size:15px;padding:0}
#empBorr h3{font-family:var(--display);font-size:20px;letter-spacing:.03em;margin:16px 0 4px;color:var(--ink-2)}
#empBorr p{font-size:13px;color:var(--muted);margin:0 0 6px}
.borr-item{display:flex;justify-content:space-between;align-items:center;padding:6px 0;border-bottom:1px dashed var(--line);color:var(--ink-2)}
.fest-item{display:flex;justify-content:space-between;align-items:center;padding:6px 0;border-bottom:1px dashed var(--line)}
.fest-item .x,.dev-item .x,.emprow .x{background:none;border:0;color:var(--danger);font-weight:700}
.savebar{position:sticky;bottom:0;background:var(--surface);border:1px solid var(--line);border-radius:12px;margin-top:18px;padding:12px 16px;display:flex;gap:10px;align-items:center;z-index:5}
.savebar .msg{color:var(--ok);font-weight:600;font-size:14px}
.note{background:var(--surface-2);border-radius:8px;padding:10px 12px;font-size:13px;color:var(--ink-2)}
.log-item{display:grid;grid-template-columns:110px 90px 1fr;gap:10px;padding:7px 0;border-bottom:1px dashed var(--line);font-size:13px;align-items:baseline}
.log-item .ts{color:var(--muted);font-variant-numeric:tabular-nums;white-space:nowrap}
.log-item .who{font-weight:700;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.log-item .what{color:var(--ink-2)}
#logList{max-height:420px;overflow:auto}
.dev-item{display:flex;justify-content:space-between;align-items:center;gap:10px;padding:9px 0;border-bottom:1px dashed var(--line);font-size:14px;flex-wrap:wrap}
.dev-item small{display:block;color:var(--muted);font-size:12px}
.dev-item .acc{display:flex;gap:6px;align-items:center}
.dev-item.pend{background:var(--warn-soft,#3a3010);border-radius:10px;padding:10px 12px;border-bottom:0;margin-bottom:8px}
.dev-item .cod{font-family:var(--display);font-size:26px;letter-spacing:.12em;color:var(--warn);line-height:1}
.dev-item input{padding:6px 8px;border:1px solid var(--line-2);border-radius:7px;background:var(--paper);min-width:0;width:170px}
@media (max-width:640px){ .period{font-size:28px} }
@media (prefers-reduced-motion:reduce){*{transition:none!important}}
`;

const HTML=`
<nav class="subnav" id="subnav">
  <button data-v="semana" class="on">Semana</button>
  <button data-v="plan">Planificar</button>
  <button data-v="mes">Mes</button>
  <button data-v="sueldos">Sueldos</button>
  <button data-v="fichajes">Fichajes</button>
  <button data-v="ajustes">Ajustes<span class="n" id="nPend" hidden></span></button>
  <span class="sync" id="sync"></span>
</nav>
<div class="aviso-disp" id="avisoDisp" hidden><span id="avisoDispTxt"></span><button type="button" id="avisoDispIr">Ver dispositivos</button></div>

<section class="view on" id="v-semana">
  <div class="toolbar">
    <div class="nav"><button id="wPrev" aria-label="Semana anterior">‹</button><button id="wHoy">Hoy</button><button id="wNext" aria-label="Semana siguiente">›</button></div>
    <h1 class="period" id="wTitle"></h1>
    <div class="legend">
      <span><i class="sw" style="background:var(--cocina)"></i>Cocina</span>
      <span><i class="sw" style="background:var(--camarero)"></i>Camarero</span>
      <span><i class="sw" style="background:var(--dueno)"></i>Dueño</span>
      <span><i class="sw" style="background:var(--festivo)"></i>Festivo</span>
      <span><i class="sw" style="border:2px solid var(--ok)"></i>Fichado</span>
    </div>
  </div>
  <div class="gridwrap"><table class="grid" id="wGrid"></table></div>
  <p class="hint">Tocá un turno para marcarlo o quitarlo. Doble clic (o mantener apretado) para marcarlo como turno extra o «Faltó», ajustar las horas o ver el fichaje y la foto. Tocá "festivo" debajo de un día para marcarlo.</p>
</section>

<section class="view" id="v-plan">
  <div class="toolbar">
    <div class="nav"><button id="pPrev" aria-label="Mes anterior">‹</button><button id="pHoy">Este mes</button><button id="pNext" aria-label="Mes siguiente">›</button></div>
    <h1 class="period" id="pTitle"></h1>
  </div>
  <div class="plantilla">
    <h2>Horario habitual</h2>
    <p>Marcá los turnos que cada uno hace normalmente cada semana. Después aplicalo al mes con un clic y ajustá a mano lo que cambie.</p>
    <div style="overflow-x:auto"><table id="plTbl"></table></div>
    <div class="pl-actions">
      <button class="btn primary" id="plApply">Aplicar al mes</button>
      <button class="btn" id="plSave">Guardar horario habitual</button>
      <button class="btn danger" id="plClear">Borrar lo planificado del mes</button>
      <span class="msg" id="plMsg"></span>
    </div>
  </div>
  <div class="gridwrap"><table class="pgrid" id="pGrid"></table></div>
  <p class="hint">Un toque marca o quita el turno planificado. Los turnos ya fichados (✓) no se tocan desde acá: se editan en Semana o en Fichajes.</p>
</section>

<section class="view" id="v-mes">
  <div class="toolbar">
    <div class="nav"><button id="mPrev" aria-label="Mes anterior">‹</button><button id="mHoy">Este mes</button><button id="mNext" aria-label="Mes siguiente">›</button></div>
    <h1 class="period" id="mTitle"></h1>
    <div class="legend"><button class="btn" id="btnCsv">Exportar CSV</button></div>
  </div>
  <div class="cards" id="mCards"></div>
  <div class="tblwrap"><table class="tbl" id="mTbl"></table></div>
  <div class="festlist" id="mFest"></div>
</section>

<section class="view" id="v-sueldos">
  <div class="toolbar">
    <div class="nav"><button id="sPrev" aria-label="Mes anterior">‹</button><button id="sHoy">Este mes</button><button id="sNext" aria-label="Mes siguiente">›</button></div>
    <h1 class="period" id="sTitle"></h1>
    <div class="legend"><button class="btn" id="btnCsvS">Exportar CSV</button></div>
  </div>
  <div class="sopts">
    <label>Horas que se pagan <select id="sBase"><option value="turno">Las del turno (planificadas o ajustadas)</option><option value="mixto">Las reales cuando hay fichaje, si no las del turno</option><option value="real">Solo las reales fichadas</option></select></label>
    <label>Recargo en festivo <input type="text" inputmode="decimal" id="sRec"> %</label>
  </div>
  <div class="cards" id="sCards"></div>
  <div class="tblwrap"><table class="tbl" id="sTbl"></table></div>
  <div class="sfoot"><span class="msg" id="sMsg"></span></div>
  <p class="hint">Con sueldo mensual, «€/turno» se suma por cada turno marcado como extra y se resta por cada «Faltó» (se marcan en Semana con doble clic o manteniendo apretado el turno). El modo, la tarifa y el sueldo valen desde el mes en que los cambiás: los meses anteriores quedan como estaban. Por hora: se paga la tarifa por cada hora del mes. Sueldo mensual: se paga el sueldo fijo y se muestra a cuánto sale la hora según lo trabajado. "Ajuste de horas" suma o resta horas (por ejemplo, -2 o 3,5). "Extra €" suma o resta un importe fijo (un adelanto en negativo, un plus en positivo). Todo se guarda solo.</p>
</section>

<section class="view" id="v-fichajes">
  <div class="toolbar">
    <h1 class="period">Fichajes<small id="fSub"></small></h1>
    <div class="ffil">
      <select id="fPer"><option value="hoy">Hoy</option><option value="7" selected>Últimos 7 días</option><option value="mes">Este mes</option><option value="mesant">Mes anterior</option><option value="30">Últimos 30 días</option></select>
      <select id="fEmp"><option value="">Todos</option></select>
      <button class="btn" id="fAddBtn" type="button">Agregar fichaje</button>
    </div>
  </div>
  <div class="cards" id="fCards"></div>
  <div class="tblwrap"><table class="tbl" id="fTbl"></table></div>
  <p class="hint">Se muestran los turnos fichados desde la pantalla de fichaje (horarios.terrysburgers.com). Tocá una foto para verla grande. "En curso" significa que fichó la entrada pero todavía no la salida.</p>
</section>

<section class="view" id="v-ajustes">
  <div class="set">
    <div>
      <div class="panel" style="margin-bottom:18px">
        <h2>Empleados</h2>
        <p>Los lugares sin nombre no aparecen en la grilla. El PIN es el que usan para fichar (dejalo vacío si no querés pedirlo). Sin «activo» no puede fichar y deja de aparecer en lo que viene (en semanas y meses donde trabajó sigue apareciendo). ✕ borra a quien ya no trabaja, sin tocar lo que fichó.</p>
        <div id="empList"></div>
        <div class="row"><button class="btn" id="empAdd" type="button">+ Agregar lugar</button></div>
        <div id="empBorr"></div>
      </div>
      <div class="panel" id="panelDev" style="margin-bottom:18px">
        <h2>Dispositivos para fichar</h2>
        <p>Solo estos dispositivos pueden abrir la pantalla de fichaje (<a href="https://horarios.terrysburgers.com/" target="_blank" rel="noopener">horarios.terrysburgers.com</a>). Para sumar uno nuevo, abrí la página ahí, poné un nombre y aceptalo acá: tiene que coincidir el código que muestra.</p>
        <div id="devList"><p style="color:var(--muted)">Cargando…</p></div>
      </div>
    </div>
    <div>
      <div class="panel" style="margin-bottom:18px">
        <h2>Festivos</h2>
        <p>Las horas trabajadas en festivo se cuentan aparte en los totales.</p>
        <div class="row"><input type="date" id="fDate"><input type="text" id="fName" placeholder="Nombre (opcional)"><button class="btn" id="fAdd">Agregar</button></div>
        <div id="festList"></div>
      </div>
      <div class="panel" style="margin-bottom:18px">
        <h2>Turnos</h2>
        <div class="row">Mañana <input type="time" id="tMi"> a <input type="time" id="tMf"> <span class="num" id="tMd" style="color:var(--muted)"></span></div>
        <div class="row">Noche <input type="time" id="tNi"> a <input type="time" id="tNf"> <span class="num" id="tNd" style="color:var(--muted)"></span></div>
        <div class="row"><label><input type="checkbox" id="cReal"> Contar las horas reales del fichaje (entrada a salida) en vez de las del turno</label></div>
        <div class="row"><label><input type="checkbox" id="cFoto"> Sacar una foto con la cámara al fichar (queda guardada con el turno)</label></div>
      </div>
      <div class="panel" style="margin-bottom:18px">
        <h2>Alarmas de fichaje</h2>
        <p>En la pantalla de fichaje suena una alarma y aparece un cartel con quiénes faltan fichar. Si pasado el margen alguien sigue sin fichar la salida, se le ficha automáticamente. El sonido se prueba en el iPad, con «Tocá para activar el sonido».</p>
        <div class="row"><label><input type="checkbox" id="alOn"> Activar alarmas</label></div>
        <div class="row">Mañana: aviso de entrada <input type="time" id="alMe"> · aviso de salida <input type="time" id="alMs"></div>
        <div class="row">Noche: aviso de entrada <input type="time" id="alNe"> · aviso de salida <input type="time" id="alNs"></div>
        <div class="row">Fichar la salida automáticamente <input type="text" class="short" inputmode="numeric" id="alGr"> minutos después del aviso de salida</div>
      </div>
      <div class="panel" id="panelLog">
        <h2>Registro de cambios</h2>
        <p>Quién hizo qué, con fecha y hora. Los fichajes de los empleados se ven en la solapa Fichajes.</p>
        <div id="logList"><p style="color:var(--muted)">Cargando…</p></div>
      </div>
    </div>
  </div>
  <div class="savebar"><button class="btn primary" id="btnSave">Guardar cambios</button><span class="msg" id="saveMsg"></span></div>
</section>

<div class="pop" id="pop">
  <h3 id="popTitle"></h3>
  <div class="meta" id="popMeta"></div>
  <div id="popFich"></div>
  <label>Este turno</label>
  <div class="seg" id="popMarca"><button type="button" data-m="">Normal</button><button type="button" data-m="extra">Turno extra</button><button type="button" data-m="falta">Faltó</button></div>
  <label>Horas contadas (h:mm)</label>
  <input type="text" id="popHoras" placeholder="1:50" inputmode="numeric">
  <div class="row"><button class="btn primary" id="popOk">Guardar</button><button class="btn danger" id="popDel">Quitar turno</button><button class="btn" id="popClose">Cerrar</button></div>
</div>
<div id="fEdit"><div class="fe-box">
  <h2 id="feTitle">Editar fichaje</h2><div class="sub" id="feSub"></div>
  <div class="fe-grid">
    <label class="full">Persona<select id="feEmp"></select></label>
    <label>Fecha<input type="date" id="feFecha"></label>
    <label>Turno<select id="feShift"><option value="m">Mañana</option><option value="n">Noche</option></select></label>
    <label>Entrada<input type="time" id="feIn"></label>
    <label>Salida<input type="time" id="feOut"></label>
  </div>
  <div class="fe-err" id="feErr"></div>
  <div class="fe-act"><button class="btn primary" id="feSave" type="button">Guardar</button><button class="btn danger" id="feDel" type="button">Borrar fichaje</button><button class="btn" id="feCancel" type="button">Cancelar</button></div>
</div></div>
<div id="fotoBig"><img alt="Foto del fichaje"></div>
`;

/* ======================= utilidades ======================= */
const DOW=['Lunes','Martes','Miércoles','Jueves','Viernes','Sábado','Domingo'];
const DOWS=['Lun','Mar','Mié','Jue','Vie','Sáb','Dom'];
const MESES=['Enero','Febrero','Marzo','Abril','Mayo','Junio','Julio','Agosto','Septiembre','Octubre','Noviembre','Diciembre'];
const clon=o=>JSON.parse(JSON.stringify(o));
const pad=n=>String(n).padStart(2,'0');
const iso=d=>`${d.getFullYear()}-${pad(d.getMonth()+1)}-${pad(d.getDate())}`;
const fromIso=s=>{const [y,m,d]=s.split('-').map(Number);return new Date(y,m-1,d);};
const mk=d=>d.slice(0,7);
const addDays=(d,n)=>{const x=new Date(d);x.setDate(x.getDate()+n);return x;};
const monday=d=>{const x=new Date(d);x.setHours(0,0,0,0);const w=(x.getDay()+6)%7;return addDays(x,-w);};
const hm2min=s=>{if(!s)return 0;const [h,m]=s.split(':').map(Number);return h*60+(m||0);};
const fmt=min=>{min=Math.round(min||0);const h=Math.floor(min/60),m=min%60;return m?`${h}h ${pad(m)}m`:`${h}h`;};
const fmtShort=min=>{min=Math.round(min||0);return `${Math.floor(min/60)}:${pad(min%60)}`;};
const parseHoras=s=>{s=(s||'').trim().replace(',','.');if(!s)return null;if(s.includes(':')){const [h,m]=s.split(':');return (Number(h)||0)*60+(Number(m)||0);}const f=Number(s);return isNaN(f)?null:Math.round(f*60);};
const nowHM=()=>{const d=new Date();return `${pad(d.getHours())}:${pad(d.getMinutes())}`;};
const ROLES={cocina:{label:'Cocina',cls:'c'},camarero:{label:'Camarero',cls:'s'},dueno:{label:'Dueño',cls:'d'}};
const rolLabel=r=>(ROLES[r]||ROLES.camarero).label; const rolCls=r=>(ROLES[r]||ROLES.camarero).cls;
const esc=s=>String(s==null?'':s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));

let R=null, ctx=null, host=null;
const $=id=>R.getElementById(id);
const qa=sel=>[...R.querySelectorAll(sel)];

/* ======================= datos ======================= */
const DEF_EMP=[
  {id:'e1',nombre:'',rol:'cocina',pin:'',activo:true},{id:'e2',nombre:'',rol:'cocina',pin:'',activo:true},
  {id:'e3',nombre:'',rol:'cocina',pin:'',activo:true},{id:'e4',nombre:'',rol:'camarero',pin:'',activo:true},
  {id:'e5',nombre:'',rol:'camarero',pin:'',activo:true},{id:'e6',nombre:'',rol:'camarero',pin:'',activo:true},
  {id:'e7',nombre:'',rol:'camarero',pin:'',activo:true},{id:'e8',nombre:'',rol:'cocina',pin:'',activo:true}];
const DEF_CONFIG={
  empleados:DEF_EMP, feriados:{}, plantilla:{}, marcas:{},
  turnos:{m:{nombre:'Mañana',ini:'12:00',fin:'13:50'},n:{nombre:'Noche',ini:'19:30',fin:'23:30'}},
  contarReales:false, fotos:true,
  pagos:{base:'turno',recargo:0,emp:{}},
  alarmas:{on:false,m:{ent:'12:00',sal:'13:50'},n:{ent:'19:30',sal:'23:30'},gracia:15}
};
let config=clon(DEF_CONFIG);
const meses={};            // 'YYYY-MM' -> {turnos:{fecha:{empId:{m:entry,n:entry}}}, ajustes:{}}
let mode='local';          // 'sb' (Supabase del admin) | 'local' (demo: solo este navegador)
let cargado=false, pendientes=0;

const FN={load:'hr_load',saveConfig:'hr_save_config',setTurno:'hr_set_turno',setTurnos:'hr_set_turnos',setAjuste:'hr_set_ajuste',foto:'hr_get_foto',editFichaje:'hr_edit_fichaje',log:'hr_get_log',devices:'hr_dispositivos',devGuardar:'hr_dispositivo_guardar',devBorrar:'hr_dispositivo_borrar'};
async function sb(action,data){
  const c=ctx.sbc(); if(!c) throw Object.assign(new Error('Sin conexión con Supabase'),{code:'http'});
  const {data:j,error}=await c.rpc(FN[action],{p:data||{}});
  if(error){ const m=error.message||String(error); throw Object.assign(new Error(/hr_|function|schema cache|PGRST202/i.test(m)?'Falta correr la parte 36 del schema en Supabase.':m),{code:'http'}); }
  if(!j||typeof j!=='object') throw Object.assign(new Error('Respuesta inválida de Supabase'),{code:'bad'});
  if(!j.ok) throw Object.assign(new Error(j.error||'Error'),{code:j.code||'error'});
  return j.data;
}
function setSync(t,err){ const s=$('sync'); if(!s) return; s.textContent=t; s.classList.toggle('err',!!err); }
function sbErr(e){ console.error(e); setSync('error al guardar',true); if(ctx&&ctx.toast) ctx.toast('Personal: no se pudo guardar · '+(e.message||e)); }

const fotoCache={};
async function cargarFoto(im){
  const id=im.dataset.id; if(!id||im.dataset.ok) return;
  if(fotoCache[id]){ im.src=fotoCache[id]; im.dataset.ok='1'; return; }
  if(mode!=='sb'){ im.alt='Sin foto'; return; }
  try{ const d=await sb('foto',{id}); if(d&&d.b64){ fotoCache[id]='data:image/jpeg;base64,'+d.b64; im.src=fotoCache[id]; im.dataset.ok='1'; } else im.alt='Sin foto'; }catch(e){ im.alt='Sin foto'; }
}
let fotoObs=null;
function cargarFotos(root){
  const ims=[...root.querySelectorAll('img[data-id]')];
  if(window.IntersectionObserver){
    if(!fotoObs) fotoObs=new IntersectionObserver(es=>{ es.forEach(e=>{ if(e.isIntersecting){ fotoObs.unobserve(e.target); cargarFoto(e.target); } }); },{rootMargin:'200px'});
    ims.forEach(im=>fotoObs.observe(im));
  } else ims.forEach(cargarFoto);
}
function fotoOpen(src){ const ov=$('fotoBig'); ov.querySelector('img').src=src; ov.classList.add('on'); }

const LS='terrys-admin-personal-demo';
function lsLoad(){try{return JSON.parse(localStorage.getItem(LS)||'{}');}catch(e){return {};}}
function lsSave(){try{localStorage.setItem(LS,JSON.stringify({config,meses}));}catch(e){}}

function normEntry(v){ if(!v||typeof v!=='object'||!v.src) return null; const e={src:v.src}; if(v.in)e.in=v.in; if(v.out)e.out=v.out; if(typeof v.min==='number')e.min=v.min; if(typeof v.fin==='string'&&v.fin)e.fin=v.fin; if(typeof v.fout==='string'&&v.fout)e.fout=v.fout; if(v.auto===true)e.auto=true; if(typeof v.por==='string'&&v.por)e.por=v.por; if(typeof v.edit==='string'&&v.edit)e.edit=v.edit; return e; }
const fullEntry=en=>en?{src:en.src,in:en.in||null,out:en.out||null,min:typeof en.min==='number'?en.min:null,fin:en.fin||null,fout:en.fout||null,auto:en.auto===true?true:null,edit:en.edit||null}:null;
function cleanMes(raw){const out={turnos:{},ajustes:{}};const aj=(raw&&raw.ajustes)||{};for(const e in aj){const a=aj[e];if(a&&typeof a==='object')out.ajustes[e]={min:typeof a.min==='number'?a.min:0,extra:typeof a.extra==='number'?a.extra:0,nota:typeof a.nota==='string'?a.nota:''};}const t=(raw&&raw.turnos)||{};for(const f in t){for(const e in t[f]){for(const s of ['m','n']){const v=normEntry(t[f][e]&&t[f][e][s]);if(v){((out.turnos[f]=out.turnos[f]||{})[e]=out.turnos[f][e]||{})[s]=v;}}}}return out;}
const mesDe=key=>meses[key]=meses[key]||{turnos:{},ajustes:{}};

const store={
  async setTurno(fecha,emp,shift,entry){
    const m=mesDe(mk(fecha));
    const cel=(m.turnos[fecha]=m.turnos[fecha]||{}); cel[emp]=cel[emp]||{};
    if(entry) cel[emp][shift]=entry; else delete cel[emp][shift];
    const quitarMarca=!entry&&config.marcas&&config.marcas[marcaKey(fecha,emp,shift)];
    if(quitarMarca) delete config.marcas[marcaKey(fecha,emp,shift)];
    renderAll();
    if(mode==='sb'){ try{ await sb('setTurno',{fecha,emp,shift,entry:fullEntry(entry)}); setSync('guardado'); }catch(e){ sbErr(e); } }
    else lsSave();
    if(quitarMarca) await store.saveConfig();
  },
  async setTurnosBatch(key,changes){ // changes: {fecha:{emp:{shift:entry|null}}}
    const m=mesDe(key); const full={};
    for(const f in changes){for(const e in changes[f]){for(const s in changes[f][e]){
      const en=changes[f][e][s]; const cel=(m.turnos[f]=m.turnos[f]||{}); cel[e]=cel[e]||{};
      if(en) cel[e][s]=en; else delete cel[e][s];
      ((full[f]=full[f]||{})[e]=full[f][e]||{})[s]=fullEntry(en);
    }}}
    renderAll();
    if(mode==='sb'){ try{ await sb('setTurnos',{changes:full}); setSync('guardado'); }catch(e){ sbErr(e); } }
    else lsSave();
  },
  async setAjuste(key,emp,data){
    const m=mesDe(key); m.ajustes=m.ajustes||{};
    m.ajustes[emp]=Object.assign({min:0,extra:0,nota:''},m.ajustes[emp]||{},data);
    if(mode==='sb'){ try{ await sb('setAjuste',{key,emp,data:m.ajustes[emp]}); setSync('guardado'); }catch(e){ sbErr(e); } }
    else lsSave();
  },
  async saveConfig(){
    if(mode==='sb'){ try{ await sb('saveConfig',{config}); setSync('guardado'); }catch(e){ sbErr(e); } }
    else lsSave();
    renderAll();
  }
};

async function sbLoad(){
  const d=await sb('load',{});
  aplicarDatos(d);
  setPendientes(Number(d.pendientes)||0);
  cargado=true; setSync('al día · '+new Date().toLocaleTimeString('es-ES',{hour:'2-digit',minute:'2-digit'}));
  renderAll();
}
function aplicarDatos(d){
  config=mergeConfig(d.config||{});
  const nm={};
  for(const r of (d.turnos||[])){ const key=mk(r.fecha); const m=nm[key]=nm[key]||{turnos:{},ajustes:{}}; const en=normEntry(r.entry); if(en) ((m.turnos[r.fecha]=m.turnos[r.fecha]||{})[r.emp]=m.turnos[r.fecha][r.emp]||{})[r.shift]=en; }
  for(const a of (d.ajustes||[])){ const m=nm[a.key]=nm[a.key]||{turnos:{},ajustes:{}}; m.ajustes[a.emp]={min:Number(a.min)||0,extra:Number(a.extra)||0,nota:a.nota||''}; }
  for(const k in meses) delete meses[k]; Object.assign(meses,nm);
}
function setPendientes(n){
  pendientes=n;
  const b=$('nPend'); b.hidden=!n; b.textContent=n;
  $('avisoDisp').hidden=!n || vista==='ajustes';
  $('avisoDispTxt').textContent=n===1?'Hay un dispositivo nuevo esperando permiso para fichar.':`Hay ${n} dispositivos nuevos esperando permiso para fichar.`;
  if(ctx&&ctx.onPendientes) ctx.onPendientes(n);
}

function mergeConfig(c){
  const out=clon(DEF_CONFIG);
  if(Array.isArray(c.empleados)&&c.empleados.length){
    const n=Math.max(out.empleados.length,c.empleados.length);
    out.empleados=[...Array(n)].map((_,i)=>Object.assign({id:'e'+(i+1),nombre:'',rol:'camarero',pin:'',activo:true},out.empleados[i]||{},clon(c.empleados[i]||{})));
  }
  if(c.feriados&&typeof c.feriados==='object') out.feriados=clon(c.feriados);
  if(c.marcas&&typeof c.marcas==='object') out.marcas=clon(c.marcas);
  if(c.plantilla&&typeof c.plantilla==='object') out.plantilla=clon(c.plantilla);
  out.empleados.forEach(e=>{if(!ROLES[e.rol])e.rol='camarero'; e.nombre=e.nombre||''; e.pin=e.pin||'';});
  if(c.turnos){ for(const s of ['m','n']) if(c.turnos[s]) Object.assign(out.turnos[s],c.turnos[s]); }
  out.contarReales=!!c.contarReales;
  out.fotos=c.fotos!==false;
  if(c.alarmas&&typeof c.alarmas==='object'){ out.alarmas.on=!!c.alarmas.on; for(const s of ['m','n']) if(c.alarmas[s]) Object.assign(out.alarmas[s],c.alarmas[s]); if(typeof c.alarmas.gracia==='number') out.alarmas.gracia=c.alarmas.gracia; }
  if(c.pagos&&typeof c.pagos==='object'){ out.pagos=Object.assign({base:'turno',recargo:0,emp:{}},clon(c.pagos)); if(!out.pagos.emp||typeof out.pagos.emp!=='object') out.pagos.emp={}; if(!out.pagos.hist||typeof out.pagos.hist!=='object') out.pagos.hist={}; }
  return out;
}

/* ======================= cálculo ======================= */
const nominal=s=>{const t=config.turnos[s];let d=hm2min(t.fin)-hm2min(t.ini);if(d<0)d+=1440;return d;};
function minutosDe(entry,shift){
  if(!entry) return 0;
  if(entry.src==='manual'&&typeof entry.min==='number') return entry.min;
  if(entry.src==='fichaje'&&config.contarReales&&typeof entry.min==='number') return entry.min;
  return nominal(shift);
}
const realMin=e=>{if(!e||!e.in||!e.out)return 0;let x=hm2min(e.out)-hm2min(e.in);if(x<0)x+=1440;return x;};
const getEntry=(fecha,emp,shift)=>{const m=meses[mk(fecha)];return m&&m.turnos[fecha]&&m.turnos[fecha][emp]&&m.turnos[fecha][emp][shift]||null;};
const esFestivo=f=>Object.prototype.hasOwnProperty.call(config.feriados,f);
const empActivos=()=>config.empleados.filter(e=>(e.nombre||'').trim());   // todos los que tienen nombre (para el historial)
const vigente=e=>e.activo!==false&&!e.borrado;
const empVigentes=()=>empActivos().filter(vigente);                          // los que trabajan hoy
// Los de un período: los vigentes + los inactivos o borrados que tienen algo cargado en esas fechas
// (así lo viejo queda igual y de acá en adelante ya no aparecen).
function empPeriodo(fechas,key){
  return empActivos().filter(e=>{
    if(vigente(e)) return true;
    for(const f of fechas){ const m=meses[mk(f)]; const c=m&&m.turnos[f]&&m.turnos[f][e.id]; if(c&&(c.m||c.n)) return true; }
    const aj=key&&meses[key]&&meses[key].ajustes&&meses[key].ajustes[e.id]; return !!(aj&&(aj.min||aj.extra));
  });
}
// Marcas para el sueldo mensual: turno extra (+) o faltó (−). config.marcas['AAAA-MM-DD|emp|m/n'] = 'extra' | 'falta'.
// «Faltó» deja el turno con 0 horas; si igual fichó, la marca no cuenta.
const marcaKey=(f,e,s)=>`${f}|${e}|${s}`;
function marcaDe(f,e,s){ const en=getEntry(f,e,s); if(!en) return ''; const m=(config.marcas||{})[marcaKey(f,e,s)]||''; if(m==='falta'&&(en.src==='fichaje'||en.in)) return ''; return m; }
function resumen(emp,fechas){
  const r={min:0,festMin:0,m:0,n:0,dias:0,real:0,fich:0,abiertos:0,extras:0,faltas:0};
  for(const f of fechas){let dia=false;for(const s of ['m','n']){const e=getEntry(f,emp,s);if(!e)continue;const mc=marcaDe(f,emp,s);if(mc==='falta'){r.faltas++;continue;}if(mc==='extra')r.extras++;const mn=minutosDe(e,s);r.min+=mn;r[s]++;dia=true;if(esFestivo(f))r.festMin+=mn;
    if(e.src==='fichaje'||(e.src==='manual'&&e.in)){ if(e.out){r.real+=realMin(e);r.fich++;} else r.abiertos++; }}
    if(dia)r.dias++;}
  return r;
}
function resumenPago(emp,fechas,base){
  const r={min:0,festMin:0,extras:0,faltas:0};
  for(const f of fechas)for(const s of ['m','n']){const e=getEntry(f,emp,s);if(!e)continue;const mc=marcaDe(f,emp,s);if(mc==='falta'){r.faltas++;continue;}if(mc==='extra')r.extras++;const fich=e.src==='fichaje'&&e.out;let mn;
    if(base==='real') mn=fich?realMin(e):0; else if(base==='mixto') mn=fich?realMin(e):minutosDe(e,s); else mn=(e.src==='fichaje'&&!config.contarReales)?nominal(s):minutosDe(e,s);
    r.min+=mn; if(esFestivo(f)) r.festMin+=mn;}
  return r;
}
// Modo, tarifa y sueldo por mes: pagos.hist[id]['AAAA-MM'] vale desde ese mes hasta el próximo cambio.
// Antes del primer cambio guardado vale lo de pagos.emp[id] (cómo estaba antes de que existiera el historial).
function pagoMesDe(id,key){ const h=(config.pagos.hist||{})[id]||{}; let m=''; for(const k in h) if(k<=key&&k>m) m=k; return m; }
const pagoDe=(id,key)=>{ const m=pagoMesDe(id,key); return Object.assign({modo:'hora',tarifa:0,sueldo:0,turno:0},(config.pagos.emp||{})[id]||{},m?config.pagos.hist[id][m]:{}); };
const fmtEur=n=>(Math.round((n||0)*100)/100).toLocaleString('es-ES',{style:'currency',currency:'EUR'});
const numOf=v=>{const n=Number(String(v||'').replace(',','.'));return isNaN(n)?0:n;};
function calcPago(e,dias,key){
  const p=pagoDe(e.id,key), r=resumenPago(e.id,dias,config.pagos.base), aj=((meses[key]||{}).ajustes||{})[e.id]||{min:0,extra:0};
  const minPagar=r.min+(aj.min||0); const h=minPagar/60, hf=r.festMin/60; const rec=(numOf(config.pagos.recargo)||0)/100;
  let base=0, tarifaEq=0;
  let ajTurnos=0;
  if(p.modo==='mensual'){ base=numOf(p.sueldo); tarifaEq=h>0?base/h:0; ajTurnos=(r.extras-r.faltas)*numOf(p.turno); }
  else { tarifaEq=numOf(p.tarifa); base=h*tarifaEq; }
  const plusFest=hf*tarifaEq*rec; const total=base+ajTurnos+plusFest+(aj.extra||0);
  return {p,r,aj,minPagar,h,hf,tarifaEq,base,plusFest,ajTurnos,total};
}
function turnoActual(){ const now=hm2min(nowHM()); const corte=Math.round((hm2min(config.turnos.m.fin)+hm2min(config.turnos.n.ini))/2); return now<corte?'m':'n'; }
function bajarCsv(nombre,lines){
  const csv='﻿'+lines.map(l=>l.map(v=>`"${String(v).replace(/"/g,'""')}"`).join(';')).join('\n');
  const a=document.createElement('a'); a.href=URL.createObjectURL(new Blob([csv],{type:'text/csv;charset=utf-8'})); a.download=nombre;
  document.body.appendChild(a); a.click(); setTimeout(()=>{ URL.revokeObjectURL(a.href); a.remove(); },500);
}

/* ======================= estado UI ======================= */
let semana=monday(new Date());
let mesVista=new Date(new Date().getFullYear(),new Date().getMonth(),1);
let vista=(()=>{ try{ const v=localStorage.getItem('hr-vista'); return ['semana','plan','mes','sueldos','fichajes','ajustes'].includes(v)?v:'semana'; }catch(_){ return 'semana'; } })();
function renderAll(){ renderSemana(); renderPlan(); renderMes(); renderSueldos(); renderFichajes(); renderAjustesIfIdle(); }
function irVista(v){
  vista=v; try{ localStorage.setItem('hr-vista',v); }catch(_){}
  qa('#subnav [data-v]').forEach(t=>t.classList.toggle('on',t.dataset.v===v));
  qa('.view').forEach(x=>x.classList.toggle('on',x.id==='v-'+v));
  $('avisoDisp').hidden=!pendientes||v==='ajustes';
  closePop();
  if(v==='ajustes'){ renderAjustes(true); renderDevices(); renderLog(); }
}

function enlazar(){
  $('subnav').addEventListener('click',e=>{ const b=e.target.closest('[data-v]'); if(b) irVista(b.dataset.v); });
  $('avisoDispIr').onclick=()=>irVista('ajustes');

  /* ---- semana ---- */
  $('wPrev').onclick=()=>{semana=addDays(semana,-7);renderSemana();};
  $('wNext').onclick=()=>{semana=addDays(semana,7);renderSemana();};
  $('wHoy').onclick=()=>{semana=monday(new Date());renderSemana();};
  let pressTimer=null, longPressed=false;
  $('wGrid').addEventListener('click',e=>{
    const fb=e.target.closest('button.fest');
    if(fb){const f=fb.dataset.f;if(esFestivo(f))delete config.feriados[f];else config.feriados[f]='';store.saveConfig();return;}
    const p=e.target.closest('.pill'); if(!p||longPressed){longPressed=false;return;}
    const {f,e:emp,s}=p.dataset; const en=getEntry(f,emp,s);
    if(en&&en.src!=='plan'){ openPop(p); return; }
    store.setTurno(f,emp,s,en?null:{src:'plan'});
  });
  $('wGrid').addEventListener('dblclick',e=>{const p=e.target.closest('.pill');if(p)openPop(p);});
  $('wGrid').addEventListener('pointerdown',e=>{const p=e.target.closest('.pill');if(!p)return;pressTimer=setTimeout(()=>{longPressed=true;openPop(p);},550);});
  ['pointerup','pointercancel','pointerleave'].forEach(ev=>$('wGrid').addEventListener(ev,()=>clearTimeout(pressTimer),true));
  $('wGrid').addEventListener('contextmenu',e=>{if(e.target.closest('.pill'))e.preventDefault();});

  /* ---- popover ---- */
  $('popClose').onclick=closePop;
  $('popMarca').addEventListener('click',async e=>{
    const b=e.target.closest('[data-m]'); if(!b||!popCtx) return; const {f,emp,s}=popCtx; const v=b.dataset.m; const k=marcaKey(f,emp,s);
    config.marcas=config.marcas||{}; if(v) config.marcas[k]=v; else delete config.marcas[k];
    closePop();
    if(v&&!getEntry(f,emp,s)) await store.setTurno(f,emp,s,{src:'plan'});
    await store.saveConfig();
  });
  $('popFich').addEventListener('click',e=>{const im=e.target.closest('img[data-id]');if(im&&im.src)fotoOpen(im.src);});
  $('fTbl').addEventListener('click',e=>{const im=e.target.closest('img[data-id]');if(im&&im.src)fotoOpen(im.src);});
  $('fotoBig').addEventListener('click',()=>$('fotoBig').classList.remove('on'));
  $('popDel').onclick=()=>{if(popCtx)store.setTurno(popCtx.f,popCtx.emp,popCtx.s,null);closePop();};
  $('popOk').onclick=()=>{
    if(!popCtx)return; const {f,emp,s}=popCtx; const min=parseHoras($('popHoras').value); const en=getEntry(f,emp,s);
    if(min===null){closePop();return;}
    if(en&&en.src==='fichaje') store.setTurno(f,emp,s,Object.assign({},en,{min,src:min===minutosDe(en,s)?'fichaje':'manual',in:en.in,out:en.out}));
    else store.setTurno(f,emp,s,min===nominal(s)?{src:'plan'}:{src:'manual',min});
    closePop();
  };
  $('popHoras').addEventListener('keydown',e=>{if(e.key==='Enter')$('popOk').click();if(e.key==='Escape')closePop();});
  R.addEventListener('pointerdown',e=>{if($('pop').classList.contains('on')&&!e.target.closest('#pop')&&!e.target.closest('.pill'))closePop();});
  document.addEventListener('pointerdown',e=>{ if(host&&!e.composedPath().includes(host)) closePop(); });

  /* ---- planificar ---- */
  $('pPrev').onclick=()=>{mesVista=new Date(mesVista.getFullYear(),mesVista.getMonth()-1,1);renderAll();};
  $('pNext').onclick=()=>{mesVista=new Date(mesVista.getFullYear(),mesVista.getMonth()+1,1);renderAll();};
  $('pHoy').onclick=()=>{const n=new Date();mesVista=new Date(n.getFullYear(),n.getMonth(),1);renderAll();};
  $('plTbl').addEventListener('click',e=>{const b=e.target.closest('.mini');if(!b)return;const {e:id,s,i}=b.dataset;const t=plantillaDe(id);t[s][+i]=!t[s][+i];config.plantilla[id]=t;plDirty=true;renderPlantilla();$('plMsg').textContent='Sin guardar';});
  $('plSave').onclick=async()=>{await store.saveConfig();plDirty=false;$('plMsg').textContent='Horario habitual guardado ✓';setTimeout(()=>$('plMsg').textContent='',2500);};
  $('plApply').onclick=async()=>{
    const dias=diasMes(mesVista),key=mk(dias[0]);const changes={};let n=0;
    for(const e of empVigentes()){const t=plantillaDe(e.id);for(const f of dias){const i=(fromIso(f).getDay()+6)%7;for(const s of ['m','n']){if(t[s][i]&&!getEntry(f,e.id,s)){((changes[f]=changes[f]||{})[e.id]=changes[f][e.id]||{})[s]={src:'plan'};n++;}}}}
    if(plDirty){await store.saveConfig();plDirty=false;}
    if(!n){$('plMsg').textContent='No había nada nuevo para agregar';setTimeout(()=>$('plMsg').textContent='',2500);return;}
    await store.setTurnosBatch(key,changes);
    $('plMsg').textContent=`${n} turnos agregados a ${MESES[mesVista.getMonth()]} ✓`;setTimeout(()=>$('plMsg').textContent='',3000);
  };
  $('plClear').onclick=async()=>{
    const dias=diasMes(mesVista),key=mk(dias[0]);const changes={};let n=0;
    for(const e of empActivos())for(const f of dias)for(const s of ['m','n']){const en=getEntry(f,e.id,s);if(en&&en.src==='plan'){((changes[f]=changes[f]||{})[e.id]=changes[f][e.id]||{})[s]=null;n++;}}
    if(!n){$('plMsg').textContent='No hay turnos planificados en este mes';setTimeout(()=>$('plMsg').textContent='',2500);return;}
    if(!confirm(`Se van a quitar ${n} turnos planificados de ${MESES[mesVista.getMonth()]}. Los fichados y los ajustados a mano quedan. ¿Seguir?`))return;
    await store.setTurnosBatch(key,changes);
    $('plMsg').textContent=`${n} turnos quitados`;setTimeout(()=>$('plMsg').textContent='',2500);
  };
  $('pGrid').addEventListener('click',e=>{const b=e.target.closest('.mini');if(!b)return;const {f,e:id,s}=b.dataset;const en=getEntry(f,id,s);if(en&&en.src==='fichaje')return;store.setTurno(f,id,s,en?null:{src:'plan'});});

  /* ---- mes ---- */
  $('mPrev').onclick=()=>{mesVista=new Date(mesVista.getFullYear(),mesVista.getMonth()-1,1);renderAll();};
  $('mNext').onclick=()=>{mesVista=new Date(mesVista.getFullYear(),mesVista.getMonth()+1,1);renderAll();};
  $('mHoy').onclick=()=>{const n=new Date();mesVista=new Date(n.getFullYear(),n.getMonth(),1);renderAll();};
  $('btnCsv').onclick=()=>{
    const dias=diasMes(mesVista); const emps=empPeriodo(dias,mk(dias[0]));
    const lines=[['Empleado','Rol','Fecha','Turno','Origen','Entrada','Salida','Minutos contados','Minutos reales','Festivo']];
    for(const e of emps)for(const f of dias)for(const s of ['m','n']){const en=getEntry(f,e.id,s);if(!en)continue;lines.push([e.nombre,rolLabel(e.rol),f,config.turnos[s].nombre,en.src,en.in||'',en.out||'',minutosDe(en,s),en.out?realMin(en):'',esFestivo(f)?'si':'no']);}
    lines.push([]);lines.push(['Resumen']);lines.push(['Empleado','Rol','Mañanas','Noches','Días','Horas','Horas reales fichadas','Turnos fichados','Horas festivo']);
    for(const e of emps){const r=resumen(e.id,dias);lines.push([e.nombre,rolLabel(e.rol),r.m,r.n,r.dias,(r.min/60).toFixed(2),(r.real/60).toFixed(2),r.fich,(r.festMin/60).toFixed(2)]);}
    bajarCsv(`horarios-${mk(dias[0])}.csv`,lines);
  };

  /* ---- sueldos ---- */
  $('sPrev').onclick=()=>{mesVista=new Date(mesVista.getFullYear(),mesVista.getMonth()-1,1);renderAll();};
  $('sNext').onclick=()=>{mesVista=new Date(mesVista.getFullYear(),mesVista.getMonth()+1,1);renderAll();};
  $('sHoy').onclick=()=>{const n=new Date();mesVista=new Date(n.getFullYear(),n.getMonth(),1);renderAll();};
  $('sBase').addEventListener('change',async()=>{config.pagos.base=$('sBase').value;$('sBase').blur();await store.saveConfig();sMsg('Guardado ✓');renderSueldos();});
  $('sRec').addEventListener('change',async()=>{config.pagos.recargo=numOf($('sRec').value);$('sRec').blur();await store.saveConfig();sMsg('Guardado ✓');renderSueldos();});
  $('sTbl').addEventListener('change',async e=>{
    const inp=e.target.closest('[data-k]'); if(!inp) return; const tr=inp.closest('tr'); const id=tr.dataset.e; const k=inp.dataset.k; const key=mk(iso(mesVista));
    if(k==='ajmin'||k==='extra'){ const v=numOf(inp.value); inp.blur(); await store.setAjuste(key,id,k==='ajmin'?{min:Math.round(v*60)}:{extra:v}); }
    else { const p=pagoDe(id,key); if(k==='modo') p.modo=inp.value; else p[k]=numOf(inp.value); config.pagos.hist=config.pagos.hist||{}; (config.pagos.hist[id]=config.pagos.hist[id]||{})[key]={modo:p.modo,tarifa:numOf(p.tarifa),sueldo:numOf(p.sueldo),turno:numOf(p.turno)}; inp.blur(); await store.saveConfig(); }
    sMsg('Guardado ✓'); renderSueldos();
  });
  $('sTbl').addEventListener('keydown',e=>{if(e.key==='Enter'&&e.target.matches('input'))e.target.blur();});
  $('btnCsvS').onclick=()=>{
    const dias=diasMes(mesVista),key=mk(dias[0]);
    const lines=[['Empleado','Rol','Modo','Tarifa €/h','Sueldo €','€ por turno','Turnos extra','Faltas','Ajuste turnos €','Horas del mes','Ajuste horas','Horas a pagar','Horas festivo','Plus festivo €','Extra €','Total €']];
    for(const e of empPeriodo(dias,key)){const c=calcPago(e,dias,key);lines.push([e.nombre,rolLabel(e.rol),c.p.modo,c.p.modo==='hora'?c.tarifaEq:'',c.p.modo==='mensual'?c.p.sueldo:'',c.p.modo==='mensual'?numOf(c.p.turno):'',c.r.extras,c.r.faltas,c.ajTurnos.toFixed(2),(c.r.min/60).toFixed(2),((c.aj.min||0)/60).toFixed(2),c.h.toFixed(2),c.hf.toFixed(2),c.plusFest.toFixed(2),(c.aj.extra||0).toFixed(2),c.total.toFixed(2)]);}
    bajarCsv(`sueldos-${key}.csv`,lines);
  };

  /* ---- fichajes ---- */
  $('fPer').addEventListener('change',renderFichajes); $('fEmp').addEventListener('change',renderFichajes);
  $('fTbl').addEventListener('click',e=>{ const b=e.target.closest('[data-ed]'); if(!b) return; const p=b.dataset.ed.split('|'); abrirFichaje(p[0],p[1],p[2]); });
  $('fAddBtn').onclick=()=>abrirFichaje(null,null,null);
  $('feCancel').onclick=cerrarFichaje;
  $('fEdit').addEventListener('click',e=>{ if(e.target===$('fEdit')) cerrarFichaje(); });
  $('feSave').onclick=()=>guardarFichaje(false);
  $('feDel').onclick=()=>guardarFichaje(true);

  /* ---- ajustes ---- */
  ['tMi','tMf','tNi','tNf'].forEach(id=>$(id).addEventListener('input',()=>{ajustesDirty=true;updDur();}));
  $('v-ajustes').addEventListener('input',e=>{ if(e.target.closest('#devList')) return; ajustesDirty=true;$('saveMsg').textContent='Hay cambios sin guardar';});
  $('fAdd').onclick=()=>{const f=$('fDate').value;if(!f)return;leerEmpleados();config.feriados[f]=$('fName').value.trim();$('fDate').value='';$('fName').value='';renderFestList();ajustesDirty=true;$('saveMsg').textContent='Hay cambios sin guardar';};
  $('festList').addEventListener('click',e=>{const b=e.target.closest('.x');if(!b)return;delete config.feriados[b.dataset.f];renderFestList();ajustesDirty=true;$('saveMsg').textContent='Hay cambios sin guardar';});
  $('empList').addEventListener('click',e=>{
    const b=e.target.closest('[data-borrar]'); if(!b) return; leerEmpleados();
    const emp=config.empleados[+b.dataset.borrar]; if(!emp) return;
    if(!confirm(`¿Borrar a ${emp.nombre}? Deja de aparecer en la pantalla de fichaje y en lo que viene. Lo que ya fichó, sus turnos y sueldos anteriores quedan igual. Se puede restaurar. Después tocá «Guardar cambios».`)) return;
    emp.borrado=true; emp.activo=false; ajustesDirty=true; renderEmpleados(); $('saveMsg').textContent='Hay cambios sin guardar';
  });
  $('empBorr').addEventListener('click',e=>{
    const b=e.target.closest('[data-restaurar]'); if(!b) return; leerEmpleados();
    const emp=config.empleados[+b.dataset.restaurar]; if(!emp) return;
    delete emp.borrado; emp.activo=true; ajustesDirty=true; renderEmpleados(); $('saveMsg').textContent='Hay cambios sin guardar';
  });
  $('empAdd').onclick=()=>{
    leerEmpleados();
    const usados=new Set(config.empleados.map(e=>e.id)); let n=config.empleados.length+1; while(usados.has('e'+n)) n++;
    config.empleados.push({id:'e'+n,nombre:'',rol:'camarero',pin:'',activo:true});
    ajustesDirty=true; renderEmpleados(); $('saveMsg').textContent='Hay cambios sin guardar';
    const ins=qa('#empList .emprow input[data-k="nombre"]'); if(ins.length) ins[ins.length-1].focus();
  };
  $('btnSave').onclick=async()=>{
    leerEmpleados();
    config.turnos.m.ini=$('tMi').value||'12:00';config.turnos.m.fin=$('tMf').value||'13:50';config.turnos.n.ini=$('tNi').value||'19:30';config.turnos.n.fin=$('tNf').value||'23:30';
    config.contarReales=$('cReal').checked; config.fotos=$('cFoto').checked;
    config.alarmas={on:$('alOn').checked,m:{ent:$('alMe').value||config.turnos.m.ini,sal:$('alMs').value||config.turnos.m.fin},n:{ent:$('alNe').value||config.turnos.n.ini,sal:$('alNs').value||config.turnos.n.fin},gracia:Math.max(0,Math.min(180,Math.round(numOf($('alGr').value))))};
    $('btnSave').disabled=true;
    await store.saveConfig(); ajustesDirty=false; $('btnSave').disabled=false;
    renderAjustes(true); renderLog(); $('saveMsg').textContent='Guardado ✓'; setTimeout(()=>{ if($('saveMsg').textContent==='Guardado ✓') $('saveMsg').textContent=''; },2500);
  };
  $('devList').addEventListener('click',async e=>{
    const b=e.target.closest('[data-dev]'); if(!b) return;
    const id=+b.dataset.id, acc=b.dataset.dev, fila=b.closest('.dev-item'), inp=fila&&fila.querySelector('input');
    try{
      if(acc==='aceptar'){ await sb('devGuardar',{id,aceptar:true,nombre:inp?inp.value:''}); ctx.toast&&ctx.toast('Dispositivo aceptado: ya puede fichar.'); }
      else if(acc==='nombre'){ const nom=prompt('Nombre del dispositivo',b.dataset.nombre||''); if(nom===null||!nom.trim()) return; await sb('devGuardar',{id,nombre:nom}); }
      else if(acc==='rechazar'){ if(!confirm('¿Rechazar este dispositivo? No va a poder fichar.')) return; await sb('devBorrar',{id}); }
      else if(acc==='baja'){ if(!confirm('¿Dar de baja este dispositivo? Deja de poder fichar al instante; para volver a usarlo hay que aceptarlo de nuevo.')) return; await sb('devBorrar',{id}); }
      renderDevices(); renderLog();
    }catch(err){ alert('No se pudo: '+err.message); }
  });
}

/* ======================= SEMANA ======================= */
function isoWeek(d){const x=new Date(Date.UTC(d.getFullYear(),d.getMonth(),d.getDate()));const day=x.getUTCDay()||7;x.setUTCDate(x.getUTCDate()+4-day);const y0=new Date(Date.UTC(x.getUTCFullYear(),0,1));return Math.ceil(((x-y0)/864e5+1)/7);}
function renderSemana(){
  const dias=[...Array(7)].map((_,i)=>iso(addDays(semana,i)));
  const a=fromIso(dias[0]),b=fromIso(dias[6]);
  $('wTitle').innerHTML=`${a.getDate()} ${MESES[a.getMonth()].slice(0,3)} – ${b.getDate()} ${MESES[b.getMonth()].slice(0,3)} ${b.getFullYear()}<small>Semana ${isoWeek(a)}</small>`;
  const hoy=iso(new Date());
  const emps=empPeriodo(dias);
  let h='<thead><tr><th class="emp">Empleado</th>';
  for(const f of dias){const d=fromIso(f);const fest=esFestivo(f);
    h+=`<th class="day ${fest?'festivo':''} ${f===hoy?'hoy':''}"><div class="dow">${DOWS[(d.getDay()+6)%7]}</div><div class="dn">${d.getDate()} ${fest?'<span class="fbadge">Festivo</span>':''}</div>${fest?`<div class="fname">${esc(config.feriados[f]||'')}</div>`:''}<button class="fest" data-f="${f}">${fest?'quitar festivo':'festivo'}</button></th>`;}
  h+='<th class="tot">Semana</th></tr></thead><tbody>';
  const cov={}; dias.forEach(f=>cov[f]={m:{cocina:0,camarero:0,dueno:0},n:{cocina:0,camarero:0,dueno:0}});
  for(const e of emps){
    h+=`<tr><td class="emp"><div class="name">${esc(e.nombre)}</div><span class="rol ${e.rol}">${rolLabel(e.rol)}</span></td>`;
    for(const f of dias){
      h+=`<td class="day ${esFestivo(f)?'festivo':''} ${f===hoy?'hoy':''}">`;
      for(const s of ['m','n']){
        const en=getEntry(f,e.id,s); const on=!!en; const mc=marcaDe(f,e.id,s);
        if(on&&mc!=='falta') cov[f][s][e.rol]++;
        const cls=['pill',on?'on':'',mc,e.rol,en&&en.src==='fichaje'?(en.out?'fich':'abierto'):'',en&&en.src==='manual'?'manual':''].join(' ');
        const hs=mc==='falta'?'faltó':on?(en.src==='fichaje'?(en.out?fmtShort(realMin(en)):`${en.in} → …`):fmtShort(minutosDe(en,s))):`${config.turnos[s].ini}`;
        h+=`<button class="${cls}" data-f="${f}" data-e="${e.id}" data-s="${s}" title="${esc(config.turnos[s].nombre)} ${config.turnos[s].ini}–${config.turnos[s].fin}"><span class="lab">${mc==='extra'?'+ ':''}${esc(config.turnos[s].nombre)}${mc==='extra'?' extra':''}</span><span class="hs num">${hs}</span></button>`;
      }
      h+='</td>';
    }
    const r=resumen(e.id,dias);
    h+=`<td class="tot"><div class="big num">${fmt(r.min)}</div><div class="sub">${r.m+r.n} turnos · ${r.dias} días</div>${r.extras||r.faltas?`<div class="sub" style="color:var(--ink-2)">${r.extras?`+${r.extras} extra`:''}${r.extras&&r.faltas?' · ':''}${r.faltas?`<span style="color:var(--danger)">${r.faltas} faltó</span>`:''}</div>`:''}${r.fich?`<div class="real num">✓ ${fmt(r.real)} reales (${r.fich} fich.)</div>`:''}${r.festMin?`<div class="fest">${fmt(r.festMin)} en festivo</div>`:''}</td></tr>`;
  }
  if(!emps.length) h+=`<tr><td colspan="9" style="padding:30px;text-align:center;color:var(--muted)">${cargado||mode!=='sb'?'Cargá los empleados en Ajustes.':'Cargando…'}</td></tr>`;
  h+='</tbody><tfoot><tr><td class="emp">Cobertura</td>';
  for(const f of dias){h+='<td><div class="cov">';for(const s of ['m','n']){const c=cov[f][s];const z=c.cocina+c.camarero===0;h+=`<div><span class="k">${s==='m'?'M':'N'}</span>${z?'<span class="zero">sin nadie</span>':`<b class="c">${c.cocina} coc</b> · <b class="s">${c.camarero} cam</b>${c.dueno?` · <b class="d">${c.dueno} due</b>`:''}`}</div>`;}h+='</div></td>';}
  const tot=emps.reduce((a,e)=>a+resumen(e.id,dias).min,0);
  h+=`<td class="tot"><div class="sub">Total equipo</div><div class="big num" style="font-size:20px">${fmt(tot)}</div></td></tr></tfoot>`;
  $('wGrid').innerHTML=h;
}

/* ---- popover ---- */
let popCtx=null;
function openPop(p){
  const {f,e:emp,s}=p.dataset; popCtx={f,emp,s};
  const e=config.empleados.find(x=>x.id===emp)||{nombre:emp}; const en=getEntry(f,emp,s); const d=fromIso(f);
  $('popTitle').textContent=`${e.nombre} · ${config.turnos[s].nombre}`;
  $('popMeta').textContent=`${DOW[(d.getDay()+6)%7]} ${d.getDate()} de ${MESES[d.getMonth()]}${esFestivo(f)?' · festivo':''} · turno de ${fmt(nominal(s))}`;
  let fi='';
  if(en&&en.src==='fichaje') fi=`<div class="fichinfo">Fichó entrada ${en.in}${en.out?` y salida ${en.out}${en.auto?' (automática)':''} · ${fmt(realMin(en))} reales`:' · todavía no fichó salida'}</div>`;
  else if(en&&en.src==='manual') fi=`<div class="fichinfo" style="background:var(--surface-2);color:var(--ink-2)">Horas ajustadas a mano</div>`;
  if(en&&(en.fin||en.fout)) fi+=`<div class="fotos">${en.fin?`<figure><img alt="Foto entrada" data-id="${esc(en.fin)}">Entrada ${en.in||''}</figure>`:''}${en.fout?`<figure><img alt="Foto salida" data-id="${esc(en.fout)}">Salida ${en.out||''}</figure>`:''}</div>`;
  if(en&&en.edit) fi+=`<div class="meta" style="margin-top:6px">Fichaje corregido por ${esc(en.edit)}</div>`;
  if(en&&en.por) fi+=`<div class="meta" style="margin-top:6px">Cargado por ${esc(en.por)}</div>`;
  $('popFich').innerHTML=fi; cargarFotos($('popFich'));
  const mc=en?((config.marcas||{})[marcaKey(f,emp,s)]||''):''; qa('#popMarca [data-m]').forEach(b=>b.classList.toggle('on',b.dataset.m===mc));
  $('popHoras').value=en?fmtShort(minutosDe(en,s)):fmtShort(nominal(s));
  $('popDel').style.display=en?'':'none';
  const pop=$('pop'); pop.classList.add('on');
  const r=p.getBoundingClientRect(); let x=r.left, y=r.bottom+6;
  if(x+290>innerWidth) x=innerWidth-290; if(y+300>innerHeight) y=Math.max(6,r.top-300);
  pop.style.left=Math.max(6,x)+'px'; pop.style.top=Math.max(6,y)+'px';
  setTimeout(()=>$('popHoras').select(),30);
}
function closePop(){ if(!R) return; $('pop').classList.remove('on'); popCtx=null; }

/* ======================= PLANIFICAR ======================= */
let plDirty=false;
function plantillaDe(id){const t=config.plantilla[id]||{};return {m:[...Array(7)].map((_,i)=>!!(t.m&&t.m[i])),n:[...Array(7)].map((_,i)=>!!(t.n&&t.n[i]))};}
function renderPlantilla(){
  const emps=empVigentes();
  let h='<thead><tr><th>Empleado</th>'+DOWS.map(d=>`<th>${d}</th>`).join('')+'<th>Horas/sem</th></tr></thead><tbody>';
  for(const e of emps){const t=plantillaDe(e.id);let min=0;
    h+=`<tr><td>${esc(e.nombre)} <span class="rol ${e.rol}">${rolLabel(e.rol)}</span></td>`;
    for(let i=0;i<7;i++){h+='<td><div class="tcell">';for(const s of ['m','n']){const on=t[s][i];if(on)min+=nominal(s);h+=`<button class="mini ${on?'on':''} ${e.rol}" data-e="${e.id}" data-s="${s}" data-i="${i}" title="${esc(config.turnos[s].nombre)}">${s.toUpperCase()}</button>`;}h+='</div></td>';}
    h+=`<td class="num" style="font-weight:700">${fmt(min)}</td></tr>`;}
  $('plTbl').innerHTML=h+'</tbody>';
}
function diasMes(d){const y=d.getFullYear(),m=d.getMonth();const n=new Date(y,m+1,0).getDate();return [...Array(n)].map((_,i)=>iso(new Date(y,m,i+1)));}
function renderPlan(){
  const dias=diasMes(mesVista);
  $('pTitle').innerHTML=`${MESES[mesVista.getMonth()]} ${mesVista.getFullYear()}<small>planificación</small>`;
  renderPlantilla();
  const hoy=iso(new Date());const emps=empPeriodo(dias);
  let h='<thead><tr><th class="emp">Empleado</th>';
  for(const f of dias){const d=fromIso(f);const w=(d.getDay()+6)%7;h+=`<th class="d ${esFestivo(f)?'festivo':''} ${w>=5?'fin':''} ${f===hoy?'hoy':''}"><div class="dow">${DOWS[w].slice(0,1)}</div><div class="dn">${d.getDate()}</div></th>`;}
  h+='<th class="tot">Mes</th></tr></thead><tbody>';
  const cov={};dias.forEach(f=>cov[f]={m:0,n:0});
  for(const e of emps){
    h+=`<tr><td class="emp"><div class="name">${esc(e.nombre)}</div><span class="rol ${e.rol}">${rolLabel(e.rol)}</span></td>`;
    for(const f of dias){h+=`<td class="d ${esFestivo(f)?'festivo':''}">`;
      for(const s of ['m','n']){const en=getEntry(f,e.id,s);if(en)cov[f][s]++;const fich=en&&en.src==='fichaje';const mc=marcaDe(f,e.id,s);
        h+=`<button class="mini ${en?'on':''} ${mc} ${e.rol} ${fich?(en.out?'fich':'abierto'):''}" data-f="${f}" data-e="${e.id}" data-s="${s}" title="${esc(config.turnos[s].nombre)} ${f}${fich?' · fichado':''}">${s.toUpperCase()}</button>`;}
      h+='</td>';}
    const r=resumen(e.id,dias);
    h+=`<td class="tot"><div class="num" style="font-family:var(--display);font-size:17px;line-height:1">${fmt(r.min)}</div><div style="font-size:11px;color:var(--muted)">${r.m+r.n} turnos</div></td></tr>`;
  }
  if(!emps.length)h+=`<tr><td colspan="33" style="padding:30px;text-align:center;color:var(--muted)">Cargá los empleados en Ajustes.</td></tr>`;
  h+='</tbody><tfoot><tr><td class="emp">Personas</td>';
  for(const f of dias){h+=`<td><div class="${cov[f].m?'':'zero'}">${cov[f].m}</div><div class="${cov[f].n?'':'zero'}">${cov[f].n}</div></td>`;}
  h+=`<td class="tot" style="font-size:11px;color:var(--muted)">M arriba<br>N abajo</td></tr></tfoot>`;
  $('pGrid').innerHTML=h;
}

/* ======================= MES ======================= */
function renderMes(){
  const dias=diasMes(mesVista); const key=mk(dias[0]);
  $('mTitle').innerHTML=`${MESES[mesVista.getMonth()]} ${mesVista.getFullYear()}<small>${dias.length} días</small>`;
  const emps=empPeriodo(dias,key);
  const sems=[]; let cur=monday(fromIso(dias[0])); const fin=fromIso(dias[dias.length-1]);
  while(cur<=fin){const ds=[...Array(7)].map((_,i)=>iso(addDays(cur,i))).filter(f=>mk(f)===key);sems.push(ds);cur=addDays(cur,7);}
  const rows=emps.map(e=>({e,r:resumen(e.id,dias),sem:sems.map(ds=>resumen(e.id,ds).min)}));
  const totMin=rows.reduce((a,x)=>a+x.r.min,0), totFest=rows.reduce((a,x)=>a+x.r.festMin,0), totTurnos=rows.reduce((a,x)=>a+x.r.m+x.r.n,0);
  const deRol=r=>rows.filter(x=>x.e.rol===r), minRol=r=>deRol(r).reduce((a,x)=>a+x.r.min,0);
  const totReal=rows.reduce((a,x)=>a+x.r.real,0), totFich=rows.reduce((a,x)=>a+x.r.fich,0);
  const festMes=dias.filter(esFestivo);
  $('mCards').innerHTML=`
    <div class="card"><div class="k">Horas del equipo</div><div class="v num">${fmt(totMin)}</div><div class="s">${totTurnos} turnos en el mes</div></div>
    <div class="card"><div class="k">Cocina</div><div class="v num" style="color:var(--cocina)">${fmt(minRol('cocina'))}</div><div class="s">${deRol('cocina').length} personas</div></div>
    <div class="card"><div class="k">Camareros</div><div class="v num" style="color:var(--camarero)">${fmt(minRol('camarero'))}</div><div class="s">${deRol('camarero').length} personas</div></div>
    ${deRol('dueno').length?`<div class="card"><div class="k">Dueño</div><div class="v num" style="color:var(--dueno)">${fmt(minRol('dueno'))}</div><div class="s">${deRol('dueno').length} persona${deRol('dueno').length===1?'':'s'}</div></div>`:''}
    <div class="card"><div class="k">Horas reales fichadas</div><div class="v num" style="color:var(--ok)">${fmt(totReal)}</div><div class="s">${totFich} turnos con entrada y salida</div></div>
    <div class="card fest"><div class="k">En festivos</div><div class="v num">${fmt(totFest)}</div><div class="s">${festMes.length} festivo${festMes.length===1?'':'s'} este mes</div></div>`;
  const maxSem=Math.max.apply(null,[1].concat(rows.reduce((a,x)=>a.concat(x.sem),[])));
  let h=`<thead><tr><th>Empleado</th><th>Mañanas</th><th>Noches</th><th>Días</th><th>Horas</th><th>Reales fichadas</th><th>En festivo</th><th>Por semana</th></tr></thead><tbody>`;
  for(const x of rows){
    h+=`<tr><td><b>${esc(x.e.nombre)}</b> <span class="rol ${x.e.rol}">${rolLabel(x.e.rol)}</span></td><td class="num">${x.r.m}</td><td class="num">${x.r.n}</td><td class="num">${x.r.dias}</td><td class="h num">${fmt(x.r.min)}</td><td class="rh num">${x.r.fich?`${fmt(x.r.real)} <small>(${x.r.fich} turnos)</small>`:'—'}</td><td class="fh num">${x.r.festMin?fmt(x.r.festMin):'—'}</td><td><div class="wk">${x.sem.map((m,i)=>`<i class="${rolCls(x.e.rol)}" style="height:${Math.max(2,Math.round(26*m/maxSem))}px" title="Semana ${i+1}: ${fmt(m)}"></i>`).join('')}</div></td></tr>`;
  }
  h+=`</tbody><tfoot><tr><td>Total</td><td class="num">${rows.reduce((a,x)=>a+x.r.m,0)}</td><td class="num">${rows.reduce((a,x)=>a+x.r.n,0)}</td><td></td><td class="num">${fmt(totMin)}</td><td class="num">${fmt(totReal)}</td><td class="num">${fmt(totFest)}</td><td></td></tr></tfoot>`;
  $('mTbl').innerHTML=h;
  $('mFest').innerHTML=festMes.length?`<b>Festivos del mes:</b> ${festMes.map(f=>`${fromIso(f).getDate()} ${config.feriados[f]?`(${esc(config.feriados[f])})`:''}`).join(', ')}`:'Este mes no tiene festivos marcados. Se marcan desde la grilla semanal o en Ajustes.';
}

/* ======================= SUELDOS ======================= */
let sTimer=null;
function sMsg(t){$('sMsg').textContent=t;clearTimeout(sTimer);sTimer=setTimeout(()=>$('sMsg').textContent='',2000);}
function renderSueldos(){
  const sec=$('v-sueldos'); const act=R.activeElement; if(act&&sec.contains(act)&&/^(INPUT|SELECT)$/.test(act.tagName)) return; // no pisar lo que está escribiendo
  const dias=diasMes(mesVista),key=mk(dias[0]);
  $('sTitle').innerHTML=`${MESES[mesVista.getMonth()]} ${mesVista.getFullYear()}<small>sueldos</small>`;
  $('sBase').value=config.pagos.base||'turno'; $('sRec').value=String(config.pagos.recargo||0).replace('.',',');
  const emps=empPeriodo(dias,key); const rows=emps.map(e=>({e,c:calcPago(e,dias,key)}));
  const tot=rows.reduce((a,x)=>a+x.c.total,0), totH=rows.reduce((a,x)=>a+x.c.h,0), totFest=rows.reduce((a,x)=>a+x.c.plusFest,0), totExtra=rows.reduce((a,x)=>a+(x.c.aj.extra||0),0);
  $('sCards').innerHTML=`
    <div class="card"><div class="k">Total a pagar</div><div class="v num">${fmtEur(tot)}</div><div class="s">${emps.length} personas</div></div>
    <div class="card"><div class="k">Horas pagadas</div><div class="v num">${fmt(totH*60)}</div><div class="s">${totH>0?fmtEur(tot/totH)+' por hora en promedio':'—'}</div></div>
    <div class="card fest"><div class="k">Plus por festivos</div><div class="v num">${fmtEur(totFest)}</div><div class="s">recargo del ${numOf(config.pagos.recargo)||0} %</div></div>
    <div class="card"><div class="k">Extras y adelantos</div><div class="v num" style="color:${totExtra<0?'var(--danger)':'var(--ok)'}">${fmtEur(totExtra)}</div><div class="s">suma de la columna Extra</div></div>`;
  let h=`<thead><tr><th>Empleado</th><th>Modo</th><th>€ / hora · sueldo</th><th>Horas del mes</th><th>Ajuste horas</th><th>Horas a pagar</th><th>Festivo</th><th>Extra €</th><th>Total</th></tr></thead><tbody>`;
  for(const {e,c} of rows){
    const men=c.p.modo==='mensual';
    h+=`<tr data-e="${e.id}"><td><b>${esc(e.nombre)}</b> <span class="rol ${e.rol}">${rolLabel(e.rol)}</span></td>
      <td><select class="ps" data-k="modo"><option value="hora" ${men?'':'selected'}>Por hora</option><option value="mensual" ${men?'selected':''}>Sueldo mensual</option></select>${(()=>{ const m=pagoMesDe(e.id,key); if(!m) return ''; const [y,mm]=m.split('-'); return `<span class="eq">${m===key?'cambiado este mes':'desde '+MESES[+mm-1].slice(0,3).toLowerCase()+' '+y}</span>`; })()}</td>
      <td><input class="pi" inputmode="decimal" data-k="${men?'sueldo':'tarifa'}" value="${men?c.p.sueldo||'':c.p.tarifa||''}" placeholder="${men?'€ al mes':'€ / h'}">${men?`<input class="pi" inputmode="decimal" data-k="turno" value="${c.p.turno?String(c.p.turno).replace('.',','):''}" placeholder="€/turno" title="Lo que se suma por cada turno extra y se descuenta por cada falta" style="margin-top:4px"><span class="eq">${c.h>0?`sale a ${fmtEur(c.tarifaEq)} la hora`:'sin horas cargadas'}</span>`:''}</td>
      <td class="num dim">${fmt(c.r.min)}</td>
      <td><input class="pi ${c.aj.min<0?'neg':''}" inputmode="decimal" data-k="ajmin" value="${c.aj.min?String(Math.round(c.aj.min/6)/10).replace('.',','):''}" placeholder="± h"></td>
      <td class="num"><b>${fmt(c.minPagar)}</b></td>
      <td class="fh num">${c.r.festMin?`${fmt(c.r.festMin)}${c.plusFest?`<span class="eq">+${fmtEur(c.plusFest)}</span>`:''}`:'—'}</td>
      <td><input class="pi ${c.aj.extra<0?'neg':''}" inputmode="decimal" data-k="extra" value="${c.aj.extra?String(c.aj.extra).replace('.',','):''}" placeholder="± €"></td>
      <td class="eur num">${fmtEur(c.total)}${men?`<span class="eq">sueldo ${fmtEur(c.base)}</span>${c.r.extras||c.r.faltas?`<span class="eq">${c.r.extras?`+${c.r.extras} extra`:''}${c.r.extras&&c.r.faltas?' ':''}${c.r.faltas?`−${c.r.faltas} faltó`:''} = ${c.ajTurnos>=0?'+':''}${fmtEur(c.ajTurnos)}${numOf(c.p.turno)?'':' (falta € por turno)'}</span>`:''}`:`<span class="eq">${fmt(c.minPagar)} × ${fmtEur(c.tarifaEq)}</span>`}</td></tr>`;
  }
  if(!emps.length) h+=`<tr><td colspan="9" style="padding:30px;text-align:center;color:var(--muted)">Cargá los empleados en Ajustes.</td></tr>`;
  h+=`</tbody><tfoot><tr><td>Total</td><td></td><td></td><td class="num">${fmt(rows.reduce((a,x)=>a+x.c.r.min,0))}</td><td></td><td class="num">${fmt(totH*60)}</td><td class="num">${fmtEur(totFest)}</td><td class="num">${fmtEur(totExtra)}</td><td class="eur num">${fmtEur(tot)}</td></tr></tfoot>`;
  $('sTbl').innerHTML=h;
}

/* ======================= FICHAJES ======================= */
function rangoFichajes(){
  const hoy=new Date(); hoy.setHours(0,0,0,0); const v=$('fPer').value;
  if(v==='hoy') return [iso(hoy),iso(hoy)];
  if(v==='mes') return [iso(new Date(hoy.getFullYear(),hoy.getMonth(),1)),iso(new Date(hoy.getFullYear(),hoy.getMonth()+1,0))];
  if(v==='mesant') return [iso(new Date(hoy.getFullYear(),hoy.getMonth()-1,1)),iso(new Date(hoy.getFullYear(),hoy.getMonth(),0))];
  return [iso(addDays(hoy,-(Number(v)-1))),iso(hoy)];
}
function renderFichajes(){
  const sel=$('fEmp'); const emps=empActivos(); const cur=sel.value;
  sel.innerHTML='<option value="">Todos</option>'+emps.map(e=>`<option value="${e.id}" ${e.id===cur?'selected':''}>${esc(e.nombre)}${e.borrado?' (borrado)':vigente(e)?'':' (inactivo)'}</option>`).join('');
  const [d0,d1]=rangoFichajes(); const fe=sel.value;
  const ks=[]; for(let d=fromIso(d0);iso(d)<=d1;d=new Date(d.getFullYear(),d.getMonth()+1,1)) ks.push(mk(iso(d)));
  const rows=[];
  for(const k of ks){ const m=meses[k]; if(!m) continue; for(const f in m.turnos){ if(f<d0||f>d1) continue; for(const e in m.turnos[f]){ if(fe&&e!==fe) continue; for(const sh of ['m','n']){ const en=m.turnos[f][e][sh]; if(en&&en.in) rows.push({f,e,sh,en}); } } } }
  rows.sort((a,b)=>a.f<b.f?1:a.f>b.f?-1:(a.sh<b.sh?-1:a.sh>b.sh?1:0)||(a.en.in<b.en.in?-1:1));
  const a=fromIso(d0),b=fromIso(d1);
  $('fSub').textContent=d0===d1?`${a.getDate()} de ${MESES[a.getMonth()]}`:`${a.getDate()} ${MESES[a.getMonth()].slice(0,3)} – ${b.getDate()} ${MESES[b.getMonth()].slice(0,3)}`;
  const cerr=rows.filter(r=>r.en.out), abiertos=rows.length-cerr.length, real=cerr.reduce((x,r)=>x+realMin(r.en),0), sinFoto=rows.filter(r=>!r.en.fin&&!r.en.fout).length;
  $('fCards').innerHTML=`
    <div class="card"><div class="k">Fichajes</div><div class="v num">${rows.length}</div><div class="s">${cerr.length} completos</div></div>
    <div class="card"><div class="k">Horas reales</div><div class="v num" style="color:var(--ok)">${fmt(real)}</div><div class="s">entrada a salida</div></div>
    <div class="card"><div class="k">En curso</div><div class="v num" style="color:${abiertos?'var(--warn)':'inherit'}">${abiertos}</div><div class="s">sin salida fichada</div></div>
    <div class="card"><div class="k">Sin foto</div><div class="v num">${sinFoto}</div><div class="s">fichajes sin ninguna foto</div></div>`;
  const th=(id,alt)=>id?`<img class="th" data-id="${esc(id)}" alt="${alt}">`:`<span class="th none" title="Sin foto"></span>`;
  let h=`<thead><tr><th style="text-align:left">Turno</th><th style="text-align:left">Persona</th><th>Entrada</th><th>Salida</th><th>Horas reales</th><th>Foto entrada</th><th>Foto salida</th><th></th></tr></thead><tbody>`;
  let dia='';
  for(const r of rows){
    if(r.f!==dia){ dia=r.f; const d=fromIso(dia); h+=`<tr class="dia ${esFestivo(dia)?'festivo':''}"><td colspan="8">${DOW[(d.getDay()+6)%7]} ${d.getDate()} de ${MESES[d.getMonth()]}${esFestivo(dia)?'<span class="fbadge fb">Festivo</span>':''}</td></tr>`; }
    const e=config.empleados.find(x=>x.id===r.e)||{nombre:r.e,rol:'camarero'};
    h+=`<tr><td class="tl"><span class="tpill ${r.sh}">${esc(config.turnos[r.sh].nombre)}</span></td><td class="tl"><b>${esc(e.nombre)}</b> <span class="rol ${e.rol}">${rolLabel(e.rol)}</span></td><td class="num">${r.en.in}</td><td class="num ${r.en.out?'':'abierto'}">${r.en.out||'en curso'}${r.en.auto?'<span class="auto-tag">auto</span>':''}${r.en.edit?`<span class="auto-tag" title="Corregido por ${esc(r.en.edit)}">editado</span>`:''}</td><td class="hreal num">${r.en.out?fmt(realMin(r.en)):'—'}</td><td>${th(r.en.fin,'Foto de entrada')}</td><td>${th(r.en.fout,'Foto de salida')}</td><td><button class="btn mini2" data-ed="${r.f}|${r.e}|${r.sh}" type="button">Editar</button></td></tr>`;
  }
  if(!rows.length) h+=`<tr><td colspan="8" style="padding:30px;text-align:center;color:var(--muted)">No hay fichajes en este período.</td></tr>`;
  $('fTbl').innerHTML=h+'</tbody>';
  cargarFotos($('fTbl'));
}
let feCtx=null;
function abrirFichaje(f,e,sh){
  const en=f?getEntry(f,e,sh):null; feCtx={nuevo:!en,f,e,sh};
  $('feEmp').innerHTML=(en?empActivos():empVigentes()).map(x=>`<option value="${x.id}">${esc(x.nombre)}</option>`).join('');
  $('feTitle').textContent=en?'Editar fichaje':'Agregar fichaje';
  $('feSub').textContent=en?(en.edit?`Ya fue corregido por ${en.edit}. `:'')+'Las fotos se conservan.':'Para cargar un fichaje que no se hizo desde la pantalla del local.';
  $('feEmp').value=e||(empVigentes()[0]||{}).id||''; $('feFecha').value=f||iso(new Date()); $('feShift').value=sh||turnoActual();
  $('feIn').value=en?en.in:config.turnos[$('feShift').value].ini; $('feOut').value=en&&en.out?en.out:'';
  ['feEmp','feFecha','feShift'].forEach(id=>$(id).disabled=!!en);
  $('feDel').style.display=en?'':'none'; $('feErr').textContent=''; $('fEdit').classList.add('on');
}
function cerrarFichaje(){ $('fEdit').classList.remove('on'); feCtx=null; }
async function guardarFichaje(borrar){
  if(!feCtx) return; const f=$('feFecha').value, e=$('feEmp').value, sh=$('feShift').value, hin=$('feIn').value, hout=$('feOut').value;
  if(!borrar){ if(!f||!e){ $('feErr').textContent='Falta la fecha o la persona.'; return; } if(!hin){ $('feErr').textContent='Falta la hora de entrada.'; return; }
    if(feCtx.nuevo&&getEntry(f,e,sh)&&getEntry(f,e,sh).in){ $('feErr').textContent='Ya hay un fichaje de esa persona en ese turno. Editalo desde la lista.'; return; } }
  else if(!confirm('¿Borrar este fichaje? Las fotos dejan de estar asociadas al turno. Queda anotado en el registro de cambios.')) return;
  $('feErr').textContent='Guardando…';
  try{
    if(mode==='sb'){
      const d=await sb('editFichaje',{fecha:f,emp:e,shift:sh,in:hin,out:hout,borrar:!!borrar});
      const cel=(mesDe(mk(f)).turnos[f]=mesDe(mk(f)).turnos[f]||{}); cel[e]=cel[e]||{};
      const en=normEntry(d.entry); if(en) cel[e][sh]=en; else delete cel[e][sh];
      renderAll();
    }else{
      if(borrar) await store.setTurno(f,e,sh,null);
      else { const act=getEntry(f,e,sh)||{}; const en={src:'fichaje',in:hin,fin:act.fin,fout:act.fout,edit:'demo'}; if(hout){ let mn=hm2min(hout)-hm2min(hin); if(mn<0)mn+=1440; en.out=hout; en.min=mn; } await store.setTurno(f,e,sh,en); }
    }
    cerrarFichaje();
  }catch(err){ $('feErr').textContent='No se pudo guardar: '+(err.message||err); }
}

/* ======================= AJUSTES ======================= */
let ajustesDirty=false, ajustesRendered=false;
function renderAjustesIfIdle(){ if(vista==='ajustes'&&!ajustesDirty) renderAjustes(true); }
function leerEmpleados(){ qa('#empList .emprow').forEach(row=>{const e=config.empleados[+row.dataset.i]; if(!e) return; row.querySelectorAll('[data-k]').forEach(inp=>{e[inp.dataset.k]=inp.type==='checkbox'?inp.checked:inp.value.trim();});}); }
function renderEmpleados(){
  const borr=config.empleados.map((e,i)=>({e,i})).filter(x=>x.e.borrado);
  $('empBorr').innerHTML=borr.length?`<h3>Ya no trabajan</h3><p>No aparecen en la pantalla de fichaje ni en lo que viene. Sus turnos, fichajes y sueldos de antes quedan igual.</p>`+borr.map(({e,i})=>`<div class="borr-item"><span><b>${esc(e.nombre)}</b> <span class="rol ${e.rol}">${rolLabel(e.rol)}</span></span><button class="btn mini2" type="button" data-restaurar="${i}">Restaurar</button></div>`).join(''):'';
  $('empList').innerHTML=config.empleados.map((e,i)=>e.borrado?'':`<div class="emprow ${e.nombre&&e.activo!==false?'':'off'}" data-i="${i}"><span class="idx">${i+1}</span><input type="text" placeholder="Lugar libre" value="${esc(e.nombre)}" data-k="nombre"><select data-k="rol">${Object.keys(ROLES).map(k=>`<option value="${k}" ${e.rol===k?'selected':''}>${ROLES[k].label}</option>`).join('')}</select><input type="text" class="pin" inputmode="numeric" maxlength="6" placeholder="PIN" value="${esc(e.pin)}" data-k="pin"><label class="tog"><input type="checkbox" ${e.activo?'checked':''} data-k="activo">activo</label><button class="x" type="button" data-borrar="${i}" title="Borrar (ya no trabaja)" ${e.nombre?'':'hidden'}>✕</button></div>`).join('');
}
function renderAjustes(force){
  if(ajustesRendered&&!force)return; ajustesRendered=true;
  renderEmpleados(); renderFestList();
  $('tMi').value=config.turnos.m.ini;$('tMf').value=config.turnos.m.fin;$('tNi').value=config.turnos.n.ini;$('tNf').value=config.turnos.n.fin;
  $('cReal').checked=config.contarReales; $('cFoto').checked=config.fotos; updDur();
  const al=config.alarmas; $('alOn').checked=al.on; $('alMe').value=al.m.ent; $('alMs').value=al.m.sal; $('alNe').value=al.n.ent; $('alNs').value=al.n.sal; $('alGr').value=al.gracia;
  if(!ajustesDirty) $('saveMsg').textContent='';
}
function renderFestList(){
  const ks=Object.keys(config.feriados).sort();
  $('festList').innerHTML=ks.length?ks.map(f=>{const d=fromIso(f);return `<div class="fest-item"><span><b class="num">${d.getDate()} ${MESES[d.getMonth()]} ${d.getFullYear()}</b> ${esc(config.feriados[f])}</span><button class="x" data-f="${f}" title="Quitar">✕</button></div>`;}).join(''):'<p style="color:var(--muted)">Sin festivos cargados.</p>';
}
function updDur(){const d=(a,b)=>{let x=hm2min(b)-hm2min(a);if(x<0)x+=1440;return fmt(x);};$('tMd').textContent=d($('tMi').value,$('tMf').value);$('tNd').textContent=d($('tNi').value,$('tNf').value);}

function logTexto(r){
  const d=r.detalle||{}; const emp=id=>{const e=config.empleados.find(x=>x.id===id);return e&&e.nombre||id||'';};
  const fecha=f=>{ if(!f) return ''; const x=fromIso(f); return `${x.getDate()}/${x.getMonth()+1}`; };
  const tn=t=>config.turnos[t]?config.turnos[t].nombre.toLowerCase():t;
  switch(r.accion){
    case 'config': { const c=(d.cambios||[]); const nom={empleados:'empleados',feriados:'festivos',plantilla:'horario habitual',turnos:'horarios de turno',pagos:'sueldos',marcas:'turnos extra / faltas',alarmas:'alarmas',duenos:'dueños',pinAdmin:'PIN',fotos:'fotos',contarReales:'horas contadas'}; return 'Guardó ajustes'+(c.length?': '+c.map(k=>nom[k]||k).join(', '):''); }
    case 'turno': { const en=d.entry; return en?`${en.src==='manual'?'Ajustó horas de':'Marcó'} ${tn(d.turno)} del ${fecha(d.fecha)} a ${emp(d.emp)}`:`Quitó ${tn(d.turno)} del ${fecha(d.fecha)} a ${emp(d.emp)}`; }
    case 'turnos_lote': return `Planificó ${d.n} turnos (${fecha(d.desde)} a ${fecha(d.hasta)})`;
    case 'ajuste_sueldo': return `Ajuste de sueldo de ${emp(d.emp)} en ${d.mes}: ${d.min?fmt(Math.abs(d.min))+(d.min<0?' menos':' más'):''}${d.min&&d.extra?', ':''}${d.extra?fmtEur(d.extra)+' extra':''}`;
    case 'fichaje_edit': { const a=d.antes||{}, b=d.despues||{}; return (a.in?`Corrigió el fichaje de ${emp(d.emp)} (${tn(d.turno)} del ${fecha(d.fecha)}): ${a.in}–${a.out||'sin salida'} → ${b.in}–${b.out||'sin salida'}`:`Agregó un fichaje a ${emp(d.emp)} (${tn(d.turno)} del ${fecha(d.fecha)}): ${b.in}–${b.out||'sin salida'}`); }
    case 'fichaje_borrado': { const a=d.antes||{}; return `Borró el fichaje de ${emp(d.emp)} (${tn(d.turno)} del ${fecha(d.fecha)}): ${a.in||'?'}–${a.out||'sin salida'}`; }
    case 'dispositivo_alta': return `Autorizó el dispositivo "${d.nombre||''}"`;
    case 'dispositivo_baja': return `Dio de baja el dispositivo "${d.nombre||''}"`;
    case 'dispositivo_rechazo': return `Rechazó el dispositivo "${d.nombre||''}"`;
    case 'dispositivo_nombre': return `Renombró el dispositivo "${d.antes||''}" a "${d.nombre||''}"`;
    default: return r.accion;
  }
}
async function renderLog(){
  if(mode!=='sb'){ $('logList').innerHTML='<p style="color:var(--muted)">En modo demo no hay registro.</p>'; return; }
  try{ const list=await sb('log',{limit:150});
    $('logList').innerHTML=list.length?list.map(r=>`<div class="log-item"><span class="ts">${esc(r.ts)}</span><span class="who">${esc(r.dueno)}</span><span class="what">${esc(logTexto(r))}</span></div>`).join(''):'<p style="color:var(--muted)">Todavía no hay cambios registrados.</p>';
  }catch(e){ $('logList').innerHTML=`<p style="color:var(--danger)">No se pudo cargar: ${esc(e.message)}</p>`; }
}
async function renderDevices(){
  if(mode!=='sb'){ $('devList').innerHTML='<p style="color:var(--muted)">En modo demo no hay dispositivos.</p>'; return; }
  try{
    const list=await sb('devices',{});
    const pend=list.filter(d=>d.estado==='pendiente'), ok=list.filter(d=>d.estado!=='pendiente');
    let h=pend.map(d=>`<div class="dev-item pend"><span><span class="cod">${esc(d.codigo)}</span><small>pidió permiso el ${esc(d.creado)}${d.agente?' · '+esc(d.agente):''}</small></span>
      <span class="acc"><input type="text" value="${esc(d.nombre)}" maxlength="60" aria-label="Nombre del dispositivo"><button class="btn primary mini2" data-dev="aceptar" data-id="${d.id}" type="button">Aceptar</button><button class="btn danger mini2" data-dev="rechazar" data-id="${d.id}" type="button">Rechazar</button></span></div>`).join('');
    h+=ok.map(d=>`<div class="dev-item"><span><b>${esc(d.nombre||'Sin nombre')}</b><small>autorizado ${esc(d.creado)}${d.por?' por '+esc(d.por):''} · último uso ${esc(d.visto)}</small></span>
      <span class="acc"><button class="btn mini2" data-dev="nombre" data-id="${d.id}" data-nombre="${esc(d.nombre)}" type="button">Renombrar</button><button class="x" data-dev="baja" data-id="${d.id}" title="Dar de baja" type="button">✕</button></span></div>`).join('');
    $('devList').innerHTML=h||'<p style="color:var(--muted)">No hay dispositivos autorizados.</p>';
    setPendientes(pend.length);
  }catch(e){ $('devList').innerHTML=`<p style="color:var(--danger)">No se pudo cargar: ${esc(e.message)}</p>`; }
}

/* ======================= montaje ======================= */
let poll=null;
function ocupado(){ return $('pop').classList.contains('on')||$('fEdit').classList.contains('on')||ajustesDirty||plDirty||(R.activeElement&&/^(INPUT|SELECT|TEXTAREA)$/.test(R.activeElement.tagName)); }
async function refrescar(forzar){
  if(mode!=='sb') return;
  if(!forzar&&ocupado()) return;
  try{ if(!cargado) setSync('cargando…'); await sbLoad(); if(vista==='ajustes'){ renderDevices(); renderLog(); } }
  catch(e){ console.error(e); setSync('sin conexión',true); if(!cargado){ $('wGrid').innerHTML=`<tbody><tr><td style="padding:30px;text-align:center;color:var(--danger)">No se pudo cargar Personal: ${esc(e.message)}</td></tr></tbody>`; } }
}
function montar(el,c){
  if(R) return;
  host=el; ctx=c||{};
  R=el.attachShadow({mode:'open'});
  R.innerHTML=`<style>${CSS}</style>${HTML}`;
  mode=ctx.sb?'sb':'local';
  if(mode==='local'){ const all=lsLoad(); config=mergeConfig(all.config||{}); for(const k in (all.meses||{})) meses[k]=cleanMes(all.meses[k]); cargado=true; setSync('demo: solo este navegador'); }
  enlazar(); irVista(vista); renderAll();
  poll=setInterval(()=>{ if(host.isConnected&&document.visibilityState==='visible') refrescar(false); },60000);
  document.addEventListener('visibilitychange',()=>{ if(document.visibilityState==='visible'&&host.isConnected) refrescar(false); });
}
// Cada vez que se entra a la solapa: se vuelve a leer la base (si no se está editando algo).
function mostrar(){ if(!R) return; refrescar(!cargado); if(vista==='ajustes'){ renderDevices(); renderLog(); } }
// Para el número de la solapa: cuántos dispositivos esperan permiso (sin montar nada).
async function contarPendientes(c){
  try{ const {data:j}=await c.rpc('hr_load',{p:{desde:'2999-01-01'}}); return j&&j.ok?Number(j.data.pendientes)||0:0; }catch(_){ return 0; }
}
// Total de Sueldos de un mes ('AAAA-MM'), lo mismo que muestra la vista Sueldos. Lo usa Compras
// para cargar las nóminas del mes siguiente. Si la solapa no se abrió todavía, lee los datos sin montarla.
async function totalSueldos(c,key){
  if(!cargado){
    if(c){ const {data:j,error}=await c.rpc('hr_load',{p:{}}); if(error) throw error; if(!j||!j.ok) throw new Error((j&&j.error)||'Personal'); aplicarDatos(j.data); }
    else { const all=lsLoad(); config=mergeConfig(all.config||{}); for(const k in meses) delete meses[k]; for(const k in (all.meses||{})) meses[k]=cleanMes(all.meses[k]); }
  }
  const [y,m]=key.split('-').map(Number), dias=diasMes(new Date(y,m-1,1));
  const r2=n=>Math.round(n*100)/100;
  const emps=empPeriodo(dias,key).map(e=>({id:e.id,nombre:e.nombre.trim(),total:r2(calcPago(e,dias,key).total),vigente:vigente(e)}));
  return {total:r2(emps.reduce((a,e)=>a+e.total,0)), personas:emps.length, emps};
}
window.Personal={montar,mostrar,contarPendientes,totalSueldos,ir:v=>{ if(R) irVista(v); else { try{ localStorage.setItem('hr-vista',v); }catch(_){} vista=v; } }};
})();
