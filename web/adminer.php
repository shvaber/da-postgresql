<?php
// Openen in Adminer, met één klik. DirectAdmin draait dit script in RAW-modus
// (user/adminer.raw): het maakt het hele antwoord zelf, buiten het frame van
// DirectAdmin. Het vraagt dapg om een tijdelijke login voor dit account en
// stuurt die met een formulier door naar Adminer op de hostnaam van de server.
declare(strict_types=1);
require __DIR__ . '/app.php';

set_exception_handler(static function (Throwable $e): void {
    respond(page('Er ging iets mis', '<p>Adminer kon niet worden geopend. Probeer het opnieuw vanuit DirectAdmin.</p>'));
});

function page(string $title, string $body): string {
    return '<!doctype html><html lang="nl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
        . '<title>' . h($title) . '</title><style>'
        . 'body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#ebebef;color:#34383c;'
        . 'font:14px/1.5 Montserrat,system-ui,-apple-system,"Segoe UI",sans-serif;letter-spacing:.02em}'
        . 'main{background:#fff;border-radius:4px;box-shadow:0 1px 3px rgb(0 0 0/.12);padding:24px 28px;max-width:440px;margin:16px}'
        . 'h1{font-size:18px;font-weight:600;margin:0 0 8px}p{margin:0 0 16px}code{font-size:13px}'
        . 'button{min-height:35px;padding:5px 15px;border:0;border-radius:4px;background:#1c9be6;color:#fff;font:inherit;font-weight:500;text-transform:uppercase;cursor:pointer}'
        . '@media (prefers-color-scheme:dark){body{background:#161a21;color:rgb(255 255 255/.87)}main{background:#2f333b}}'
        . '</style></head><body><main><h1>' . h($title) . '</h1>' . $body . '</main></body></html>';
}

// In RAW-modus komen ook de kopregels van het antwoord van ons; regeleinden
// zoals in het voorbeeld van DirectAdmin.
function respond(string $html, string $nonce = '', string $target = ''): void {
    $csp = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'; form-action "
        . ($target !== '' ? $target : "'none'") . ($nonce !== '' ? "; script-src 'nonce-$nonce'" : '');
    echo "HTTP/1.1 200 OK\nContent-Type: text/html; charset=utf-8\nCache-Control: no-store\nReferrer-Policy: no-referrer\n"
        . "X-Content-Type-Options: nosniff\nContent-Security-Policy: $csp\n\n", $html;
}

function fail(string $text): void {
    respond(page('Adminer openen lukt niet', '<p>' . h($text) . '</p>'));
}

$a = account();
$p = post() ?: query();
if ($a === '') { fail('Dit account is niet bekend bij PostgreSQL. Neem contact op met de beheerder.'); exit; }
if (!form_ok('user', $a, $p)) { fail('Deze knop is verlopen. Ververs de pagina PostgreSQL in DirectAdmin en probeer het opnieuw.'); exit; }

[$rc, $out, $err] = dapg(['sso', $a, field($p, 'db')]);
$d = $rc === 0 ? json_decode($out, true) : null;
if (!is_array($d)) { fail(reason($err)); exit; }
$url = (string)($d['url'] ?? '');
if (!preg_match('~^(https?://[a-z0-9.-]+(?::[0-9]+)?)/~i', $url, $m)) { fail('Het adres van Adminer is niet bekend. Neem contact op met de beheerder.'); exit; }

$fields = ['auth[driver]' => 'pgsql', 'auth[server]' => '', 'auth[username]' => $d['user'], 'auth[password]' => $d['password'], 'auth[db]' => $d['db']];
$form = '<form id="go" method="post" action="' . h($url) . '">';
foreach ($fields as $k => $v) $form .= '<input type="hidden" name="' . h($k) . '" value="' . h($v) . '">';
$form .= '<p>U gaat naar Adminer voor <code>' . h($d['db']) . '</code>. De login vervalt na ' . (int)($d['hours'] ?? 0) . ' uur.</p>'
    . '<button>Doorgaan naar Adminer</button></form>';
$nonce = bin2hex(random_bytes(16));
respond(page('Adminer openen', $form . '<script nonce="' . $nonce . '">document.getElementById("go").submit();</script>'), $nonce, $m[1]);
