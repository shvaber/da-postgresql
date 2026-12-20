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

function css(): string {
    return <<<'CSS'
<style>
.dapg{--l:rgba(127,127,127,.28);--s:rgba(127,127,127,.08);--a:#336791;max-width:960px;line-height:1.5}
.dapg *{box-sizing:border-box}
.dapg h1{font-size:1.5rem;margin:0 0 .25rem;font-weight:600}
.dapg h2{font-size:1.1rem;margin:2rem 0 .6rem;font-weight:600}
.dapg p{margin:.4rem 0}
.dapg a{color:inherit;text-decoration:underline;text-underline-offset:2px}
.dapg-dim{opacity:.72}
.dapg-scroll{overflow-x:auto}
.dapg table{width:100%;border-collapse:collapse;margin:.4rem 0}
.dapg th,.dapg td{text-align:left;padding:.55rem .6rem;border-bottom:1px solid var(--l);vertical-align:middle}
.dapg th{font-weight:600;font-size:.88rem}
.dapg td.n,.dapg th.n{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}
.dapg td.x{text-align:right;white-space:nowrap}
.dapg code,.dapg pre{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:.92em}
.dapg pre{background:var(--s);border:1px solid var(--l);border-radius:6px;padding:.7rem .8rem;margin:.5rem 0;overflow:auto;max-height:22rem;white-space:pre-wrap;overflow-wrap:anywhere}
.dapg dl{display:grid;grid-template-columns:max-content 1fr;gap:.3rem 1.2rem;margin:.5rem 0}
.dapg dt{opacity:.72}.dapg dd{margin:0;overflow-wrap:anywhere}
.dapg-msg{border-left:4px solid var(--a);background:var(--s);padding:.6rem .8rem;border-radius:0 6px 6px 0}
.dapg-good{border-color:#2e7d4f}.dapg-bad{border-color:#c0392b}.dapg-warn{border-color:#b7791f}
.dapg-row{display:flex;flex-wrap:wrap;gap:.6rem;align-items:flex-end;margin:.5rem 0}
.dapg-row label{display:flex;flex-direction:column;gap:.2rem;font-size:.9rem}
.dapg-row label.c{flex-direction:row;align-items:center;min-height:2.4rem;gap:.45rem}
.dapg-pre{display:flex;align-items:center}
.dapg-pre span{padding:.42rem .1rem .42rem .6rem;border:1px solid var(--l);border-right:0;border-radius:6px 0 0 6px;min-height:2.4rem;background:var(--s)}
.dapg-pre input{border-radius:0 6px 6px 0!important}
.dapg input[type=text],.dapg input[type=number],.dapg select{font:inherit;color:inherit;background:transparent;padding:.42rem .6rem;min-height:2.4rem;border:1px solid var(--l);border-radius:6px;max-width:100%}
.dapg select option{color:#111;background:#fff}
.dapg button{font:inherit;font-weight:600;cursor:pointer;min-height:2.4rem;padding:.42rem .95rem;border-radius:6px;border:1px solid var(--a);background:var(--a);color:#fff}
.dapg button.q{background:transparent;color:inherit;border-color:var(--l);font-weight:500}
.dapg button.d{background:transparent;color:inherit;border-color:#c0392b}
.dapg :is(button,input,select,a,summary):focus-visible{outline:2px solid var(--a);outline-offset:2px}
.dapg form.i{display:inline}
.dapg details{border:1px solid var(--l);border-radius:6px;padding:.55rem .8rem;margin:.6rem 0}
.dapg summary{cursor:pointer;font-weight:600}
.dapg button:disabled{opacity:.45;cursor:not-allowed}
.dapg-sr{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap}
.dapg-check{list-style:none;padding:0;margin:.6rem 0;border-top:1px solid var(--l)}
.dapg-check li{display:grid;grid-template-columns:1.4rem minmax(9rem,13rem) 1fr;gap:.15rem .7rem;padding:.5rem .2rem;border-bottom:1px solid var(--l);align-items:baseline}
.dapg-check .i{font-weight:700;text-align:center}
.dapg-check .ok .i{color:#2e7d4f}.dapg-check .let .i{color:#b7791f}.dapg-check .fout .i{color:#c0392b}
.dapg-check strong{font-weight:600}
.dapg-tag{display:inline-block;padding:.05rem .5rem;border:1px solid var(--l);border-radius:99px;font-size:.85rem;margin:.1rem .25rem .1rem 0}
@media(max-width:560px){.dapg dl{grid-template-columns:1fr;gap:0}.dapg dd{margin-bottom:.5rem}.dapg-check li{grid-template-columns:1.4rem 1fr}.dapg-check li>span:last-child{grid-column:2}}
</style>
CSS;
}
