<?php
// Gedeeld door de beheer- en de klantpagina. Bevat geen SQL en geen rechten:
// elke actie loopt via het commando dapg, met losse argumenten (geen shell).
declare(strict_types=1);

ini_set('display_errors', '0');
ini_set('log_errors', '0');
const DAPG = '/usr/local/directadmin/plugins/dapg/bin/dapg';

set_exception_handler(static function (Throwable $e): void {
    echo '<div class="dapg"><p class="dapg-msg dapg-bad">Er ging iets mis bij het opbouwen van deze pagina.</p></div>';
});

function h($v): string { return htmlspecialchars((string)$v, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8'); }
function env(string $k): string { $v = getenv($k); return $v === false ? '' : $v; }

/** @return array{0:int,1:string,2:string} exitcode, uitvoer, foutmelding */
function dapg(array $args, string $stdin = ''): array {
    $p = proc_open(array_merge([DAPG], $args), [['pipe', 'r'], ['pipe', 'w'], ['pipe', 'w']], $pipes, '/',
        ['PATH' => '/usr/sbin:/usr/bin:/sbin:/bin']);
    if (!is_resource($p)) return [1, '', 'dapg kon niet starten'];
    fwrite($pipes[0], $stdin); fclose($pipes[0]);
    $out = (string)stream_get_contents($pipes[1]); fclose($pipes[1]);
    $err = (string)stream_get_contents($pipes[2]); fclose($pipes[2]);
    return [proc_close($p), $out, $err];
}
function dapg_json(array $args): ?array {
    [$rc, $out] = dapg($args);
    $d = $rc === 0 ? json_decode($out, true) : null;
    return is_array($d) ? $d : null;
}

/** Het ingelogde account, zoals DirectAdmin het doorgeeft; leeg als het niet klopt. */
function account(): string {
    $c = array_unique(array_diff([env('USER'), env('USERNAME')], ['', 'dapg', 'root', 'diradmin', 'nobody']));
    $a = count($c) === 1 ? (string)reset($c) : '';
    return preg_match('/^[a-z][a-z0-9_-]{0,31}$/D', $a) && is_file("/var/lib/dapg/accounts/$a") ? $a : '';
}

function query(): array { parse_str(env('QUERY_STRING'), $a); return $a; }
function is_post(): bool { return strtoupper(env('REQUEST_METHOD')) === 'POST'; }
function post(): array { if (!is_post()) return []; parse_str(env('POST'), $a); return $a; }
function field(array $a, string $k): string { return isset($a[$k]) && is_string($a[$k]) ? trim($a[$k]) : ''; }

// Formulieren dragen een kenmerk dat alleen deze server kan maken, zodat een
// andere website de klant niet ongemerkt iets kan laten versturen.
function form_key(string $level, string $who, int $back = 0): string {
    $secret = (string)@file_get_contents("/var/lib/dapg/web-$level.key");
    if (strlen($secret) < 32) return '';
    $slot = intdiv(time(), 43200) - $back;
    return hash_hmac('sha256', $level . '|' . $who . '|' . env('SESSION_ID') . '|' . $slot, $secret);
}
function form_ok(string $level, string $who, array $post): bool {
    foreach ([0, 1] as $back) {
        $key = form_key($level, $who, $back);
        if ($key !== '' && hash_equals($key, field($post, 'key'))) return true;
    }
    return false;
}

function size(int $b): string {
    foreach (['GB' => 1073741824, 'MB' => 1048576, 'kB' => 1024] as $u => $n) {
        if ($b >= $n) return number_format($b / $n, $b / $n < 10 ? 1 : 0, ',', '.') . ' ' . $u;
    }
    return $b . ' B';
}
function day(string $iso): string {
    $t = strtotime($iso); return $t ? date('d-m-Y', $t) : $iso;
}
function new_password(): string {
    $set = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'; $out = '';
    for ($i = 0; $i < 24; $i++) $out .= $set[random_int(0, strlen($set) - 1)];
    return $out;
}
/** Foutmelding van dapg zonder voorvoegsel. */
function reason(string $err): string {
    $lines = array_filter(array_map('trim', explode("\n", $err)), static function ($l) {
        return strncmp($l, 'FOUT: ', 6) === 0;
    });
    return $lines ? ucfirst(substr((string)end($lines), 6)) . '.' : 'De actie is niet gelukt.';
}
function message(string $kind, string $html): string { return "<p class=\"dapg-msg dapg-$kind\" role=\"status\">$html</p>"; }

/** Formulierbegin met verborgen velden. */
function form(string $url, string $key, array $hidden, string $class = ''): string {
    $s = '<form method="post" action="' . h($url) . '"' . ($class ? ' class="' . h($class) . '"' : '') . '><input type="hidden" name="key" value="' . h($key) . '">';
    foreach ($hidden as $k => $v) $s .= '<input type="hidden" name="' . h($k) . '" value="' . h($v) . '">';
    return $s;
}
function refresh(string $url, int $sec): string {
    return '<p class="dapg-dim">Deze pagina ververst vanzelf. <a href="' . h($url) . '">Nu verversen</a></p>'
        . '<script>setTimeout(function(){location.href=' . json_encode($url, JSON_HEX_TAG | JSON_HEX_AMP) . '},' . ($sec * 1000) . ')</script>';
}

/** Elk kopje <h2> met wat erop volgt wordt een kader, zoals de secties in Evolution. */
function cards(string $html): string {
    $parts = explode('<h2>', $html);
    $out = (string)array_shift($parts);
    foreach ($parts as $p) $out .= '<section class="dapg-card"><h2>' . $p . '</section>';
    return $out;
}

// Opmaak in de stijl van de DirectAdmin-skin Evolution. Evolution toont een plugin in
// een eigen iframe (skins/evolution/plugin.html) en geeft daar geen opmaak aan mee.
// Daarom staan de waarden van Evolution hier; de kleuren en de lichte of donkere
// modus van de server zelf neemt het script hieronder over van de pagina eromheen.
// De getallen achter de komma's zijn de standaardkleuren van Evolution.
function css(): string {
    return <<<'CSS'
<style>
.dapg{
--p50:rgb(var(--ui-primary-50,209 236 255));--p100:rgb(var(--ui-primary-100,165 219 255));--p300:rgb(var(--ui-primary-300,89 181 238));
--p400:rgb(var(--ui-primary-400,68 161 217));--p500:rgb(var(--ui-primary-500,44 142 196));--p600:rgb(var(--ui-primary-600,12 123 176));
--p700:rgb(var(--ui-primary-700,0 103 151));--p800:rgb(var(--ui-primary-800,0 85 125));
--ok:rgb(var(--ui-safe-600,31 135 76));--warn:rgb(var(--ui-warning-500,168 125 0));--bad:rgb(var(--ui-danger-600,188 73 0));
--d500:rgb(var(--ui-danger-500,217 86 0));--d600:rgb(var(--ui-danger-600,188 73 0));--d800:rgb(var(--ui-danger-800,132 49 0));
--m-info:rgb(var(--ui-primary-50,209 236 255)/.55);--r-info:rgb(var(--ui-primary-300,89 181 238));
--m-good:rgb(var(--ui-safe-50,199 245 211)/.55);--r-good:rgb(var(--ui-safe-300,99 195 131));
--m-warn:rgb(var(--ui-warning-50,255 228 175)/.55);--r-warn:rgb(var(--ui-warning-300,215 161 0));
--m-bad:rgb(var(--ui-danger-50,255 224 211)/.55);--r-bad:rgb(var(--ui-danger-300,255 131 75));
--card:#fff;--high:#f5f5f5;--normal:#f9f9fa;--text:#34383c;--head:#111827;--muted:#6b7280;--line:#e5e7eb;--line-dim:#f3f4f6;
--outline:#d1d5db;--th:#4b5563;--stripe:#f9fafb;--link:var(--p700);--tag:rgb(var(--ui-primary-50,209 236 255)/.8);--tag-text:var(--p800);--d-text:var(--d800);
font-family:Montserrat,system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;font-size:14px;line-height:1.5;letter-spacing:.02em;color:var(--text);max-width:1200px}
[data-mode=dark] .dapg{
--ok:rgb(var(--ui-safe-500,56 155 94));--warn:rgb(var(--ui-warning-400,191 143 0));--bad:rgb(var(--ui-danger-500,217 86 0));
--m-info:rgb(var(--ui-primary-900,0 67 100)/.35);--r-info:rgb(var(--ui-primary-700,0 103 151));
--m-good:rgb(var(--ui-safe-900,0 76 37)/.35);--r-good:rgb(var(--ui-safe-700,0 116 60));
--m-warn:rgb(var(--ui-warning-900,80 58 0)/.35);--r-warn:rgb(var(--ui-warning-700,123 90 0));
--m-bad:rgb(var(--ui-danger-900,106 38 0)/.35);--r-bad:rgb(var(--ui-danger-700,159 61 0));
--card:#2f333b;--high:#2b2f37;--normal:#262a33;--text:rgb(255 255 255/87%);--head:#f9fafb;--muted:#9ca3af;--line:#4b5563;--line-dim:#374151;
--outline:#6b7280;--th:#d1d5db;--stripe:#2b2f37;--link:var(--p300);--tag:rgb(var(--ui-primary-900,0 67 100)/.5);--tag-text:var(--p100);--d-text:#fff}
#plugin-host{display:block;background:#ebebef}
[data-mode=dark] #plugin-host{background:#161a21}
#plugin-host #iframe-container{display:block;max-width:none;overflow:visible}
#plugin-host .dapg{margin:0 auto;padding:24px}
.dapg *{box-sizing:border-box}
.dapg h1{font-size:20px;line-height:1.4;font-weight:700;color:var(--head);margin:0 0 16px}
.dapg h2{font-size:16px;line-height:1.5;font-weight:700;color:var(--head);margin:0 0 12px}
.dapg p{margin:8px 0}
.dapg strong{font-weight:600}
.dapg a{color:var(--link);font-weight:500;text-decoration:none}
.dapg a:hover{text-decoration:underline;text-underline-offset:2px}
.dapg-dim{color:var(--muted)}
.dapg-card,.dapg>dl{background:var(--card);border:1px solid var(--line-dim);border-radius:4px;box-shadow:0 1px 2px 0 rgb(0 0 0/.05);padding:20px 24px;margin:0 0 16px}
.dapg-card>:last-child{margin-bottom:0}
[data-mode=dark] :is(.dapg-card,.dapg>dl){border-color:transparent}
.dapg-scroll{overflow-x:auto}
.dapg table{width:100%;border-collapse:collapse;margin:4px 0}
.dapg th,.dapg td{text-align:left;height:40px;padding:5px 10px;vertical-align:middle}
.dapg th{font-weight:700;color:var(--th)}
.dapg tbody tr{border-top:1px solid var(--line)}
.dapg tbody tr:nth-child(2n){background:var(--stripe)}
.dapg td.n,.dapg th.n{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}
.dapg td.x{text-align:right;white-space:nowrap}
.dapg code,.dapg pre{font-family:Consolas,Menlo,Monaco,"Lucida Console","Liberation Mono","DejaVu Sans Mono",monospace;font-size:13px;letter-spacing:0}
.dapg code{background:var(--high);border-radius:3px;padding:1px 5px}
.dapg pre{background:var(--normal);border:1px solid var(--line);border-radius:4px;padding:10px 12px;margin:8px 0 16px;overflow:auto;max-height:352px;white-space:pre-wrap;overflow-wrap:anywhere}
.dapg dl{display:grid;grid-template-columns:max-content 1fr;gap:6px 24px}
.dapg dt{color:var(--muted);font-weight:500}
.dapg dd{margin:0;overflow-wrap:anywhere}
.dapg-msg{--m:var(--m-info);--r:var(--r-info);background:var(--m);box-shadow:inset 0 0 0 1px var(--r);border-radius:4px;min-height:40px;padding:9px 12px;margin:0 0 16px;font-weight:500}
.dapg-msg p{margin:4px 0;font-weight:400}
.dapg-good{--m:var(--m-good);--r:var(--r-good)}.dapg-warn{--m:var(--m-warn);--r:var(--r-warn)}.dapg-bad{--m:var(--m-bad);--r:var(--r-bad)}
.dapg-card .dapg-msg{margin:12px 0}
.dapg-row{display:flex;flex-wrap:wrap;gap:10px 12px;align-items:flex-end;margin:12px 0}
.dapg-row label{display:flex;flex-direction:column;gap:4px;font-size:13px;font-weight:500}
.dapg-row label.c{flex-direction:row;align-items:center;min-height:35px;gap:8px;font-size:14px;font-weight:400}
.dapg input[type=text],.dapg input[type=number],.dapg select{font:inherit;font-size:14px;color:var(--text);background:var(--card);height:35px;padding:0 10px;border:1px solid var(--outline);border-radius:4px;max-width:100%}
.dapg select option{color:var(--text);background:var(--card)}
.dapg :is(input,select):focus{outline:0;border-color:var(--p600);box-shadow:0 0 0 1px var(--p600)}
.dapg input[type=checkbox]{width:16px;height:16px;margin:0;accent-color:var(--p600)}
.dapg-pre{display:flex}
.dapg-pre span{display:flex;align-items:center;padding:0 1px 0 10px;border:1px solid var(--outline);border-right:0;border-radius:4px 0 0 4px;background:var(--high);color:var(--muted);font-weight:400}
.dapg-pre input{border-radius:0 4px 4px 0!important}
.dapg button{font:inherit;font-size:14px;font-weight:500;letter-spacing:.02em;line-height:1.5;min-height:35px;padding:5px 15px;border:0;border-radius:4px;cursor:pointer;background:var(--p600);color:#fff;text-transform:uppercase;outline:0 solid var(--p400);outline-offset:1px;transition:background-color .15s,box-shadow .15s}
.dapg button:hover{background:var(--p500)}
.dapg button.q{background:transparent;color:var(--text);text-transform:none;box-shadow:inset 0 0 0 1px var(--outline)}
.dapg button.q:hover{background:var(--high);box-shadow:inset 0 0 0 2px var(--outline)}
.dapg button.d{background:transparent;color:var(--d-text);text-transform:none;box-shadow:inset 0 0 0 1px var(--d600)}
.dapg button.d:hover{background:var(--m-bad);box-shadow:inset 0 0 0 2px var(--d500)}
.dapg button:disabled,.dapg button:disabled:hover{opacity:.5;cursor:not-allowed;background:var(--p600)}
.dapg button:focus-visible{outline-width:2px}
.dapg :is(a,summary,input[type=checkbox]):focus-visible{outline:2px solid var(--p500);outline-offset:2px}
.dapg form.i{display:inline}
.dapg details{border:1px solid var(--line);border-radius:4px;margin:12px 0}
.dapg summary{display:flex;align-items:center;gap:10px;padding:10px 14px;cursor:pointer;font-weight:600;list-style:none}
.dapg summary::-webkit-details-marker{display:none}
.dapg summary::before{content:"";flex:none;width:7px;height:7px;margin:0 2px;border-right:2px solid currentColor;border-bottom:2px solid currentColor;transform:rotate(-45deg);transition:transform .15s}
.dapg details[open]>summary{border-bottom:1px solid var(--line)}
.dapg details[open]>summary::before{transform:rotate(45deg)}
.dapg details>:not(summary){margin-left:14px;margin-right:14px}
.dapg details>:last-child{margin-bottom:14px}
.dapg-sr{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap}
.dapg-check{list-style:none;padding:0;margin:12px 0 0;border-top:1px solid var(--line)}
.dapg-check li{display:grid;grid-template-columns:20px minmax(150px,210px) 1fr;gap:2px 12px;padding:8px 4px;border-bottom:1px solid var(--line);align-items:center}
.dapg-check .i{display:grid;place-items:center;width:20px;height:20px;border-radius:50%;color:#fff;font-size:12px;font-weight:700;line-height:1}
.dapg-check .ok .i{background:var(--ok)}.dapg-check .let .i{background:var(--warn)}.dapg-check .fout .i{background:var(--bad)}
.dapg-tag{display:inline-block;padding:1px 8px;border-radius:99px;font-size:12px;font-weight:500;background:var(--tag);color:var(--tag-text);margin:2px 4px 2px 0}
.dapg-crumb{display:flex;flex-wrap:wrap;align-items:center;gap:8px;margin:0 0 16px}
@media(max-width:560px){#plugin-host .dapg{padding:12px}.dapg-card,.dapg>dl{padding:16px}.dapg dl{grid-template-columns:1fr;gap:0}.dapg dd{margin-bottom:8px}.dapg-check li{grid-template-columns:20px 1fr}.dapg-check li>span:last-child{grid-column:2}}
</style>
<script>
(function () {
  // Alleen in Evolution: daar staat de plugin in een iframe van dezelfde server.
  var me = document.documentElement, top;
  try { top = window.parent !== window ? window.parent.document.documentElement : null; } catch (e) { top = null; }
  if (!top || !top.hasAttribute('data-mode')) return;
  function sync() {
    me.setAttribute('data-mode', top.getAttribute('data-mode') === 'dark' ? 'dark' : 'light');
    for (var i = 0; i < top.style.length; i++) {
      var k = top.style[i];
      if (k.indexOf('--ui-') === 0) me.style.setProperty(k, top.style.getPropertyValue(k));
    }
  }
  sync();
  if (window.MutationObserver) new MutationObserver(sync).observe(top, {attributes: true, attributeFilter: ['data-mode', 'style']});
  // Het lettertype dat Evolution zelf meelevert; niets van andere sites.
  try {
    var css = '', sheets = window.parent.document.styleSheets;
    for (var s = 0; s < sheets.length; s++) {
      var rules; try { rules = sheets[s].cssRules; } catch (e) { continue; }
      for (var r = 0; r < rules.length; r++) {
        var t = rules[r].cssText;
        if (rules[r].type === 5 && /Montserrat/.test(t) && !/url\(["']?(https?:)?\/\//.test(t)) css += t + '\n';
      }
    }
    if (css) { var el = document.createElement('style'); el.textContent = css; (document.head || me).appendChild(el); }
  } catch (e) {}
})();
</script>
CSS;
}
