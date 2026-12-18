<?php
// Beheerpagina. Draait als root; DirectAdmin laat hier alleen admins toe.
declare(strict_types=1);
require __DIR__ . '/app.php';

const URL = '/CMD_PLUGINS_ADMIN/dapg/index.html';
const TASKS = ['install' => 'Installatie', 'update' => 'Update', 'pgvector' => 'Update van pgvector', 'upgrade' => 'Versie-upgrade',
    'cleanup' => 'Opruimen', 'php' => 'PHP-koppeling', 'apply' => 'Instellingen toepassen'];

echo css(), '<div class="dapg"><h1>PostgreSQL</h1>';
echo main(), '</div>';

function main(): string {
    $who = env('USER') . '|' . env('USERNAME'); $msg = '';
    if (is_post()) {
        $p = post();
        $msg = form_ok('admin', $who, $p) ? act($p) : message('bad', 'Het formulier is verlopen. Probeer het opnieuw.');
    }
    $s = dapg_json(['status', '--json']);
    if ($s === null) return $msg . message('bad', 'De toestand kon niet worden gelezen. Voer op de server <code>dapg status</code> uit.');
    return $msg . page($s, form_key('admin', $who));
}

function act(array $p): string {
    $start = static function (string $t): string {
        [$rc, , $err] = dapg(['task-start', $t]);
        return $rc === 0 ? message('good', h(TASKS[$t]) . ' is gestart.') : message('bad', h(reason($err)));
    };
    $set = static function (string $k, string $v): ?string {
        [$rc, , $err] = dapg(['set', $k, $v]);
        return $rc === 0 ? null : message('bad', h(reason($err)));
    };
    switch (field($p, 'do')) {
        case 'task':
            $t = field($p, 'task');
            return in_array($t, ['install', 'update', 'php', 'cleanup'], true) ? $start($t) : message('bad', 'Onbekende taak.');
        case 'major': return $set('PG_MAJOR', field($p, 'major')) ?? $start(field($p, 'then') === 'upgrade' ? 'upgrade' : 'install');
        case 'settings':
            foreach (['DEFAULT_LIMIT', 'CONNECTIONS_PER_USER', 'CONNECTIONS_PER_ACCOUNT'] as $k) if ($e = $set($k, field($p, $k))) return $e;
            foreach (['FOLLOW_DA_UPDATES', 'ACCOUNT_BACKUP'] as $k) if ($e = $set($k, field($p, $k) === 'yes' ? 'yes' : 'no')) return $e;
            return message('good', 'De instellingen zijn opgeslagen.');
        case 'alerts': dapg(['alerts-clear']); return '';
    }
    return message('bad', 'Onbekende actie.');
}

function page(array $s, string $key): string {
    $o = ''; $t = $s['task']; $busy = $t['state'] === 'bezig';
    if ($s['alerts']) {
        $o .= '<div class="dapg-msg dapg-warn"><strong>Aandacht nodig</strong>';
        foreach ($s['alerts'] as $a) $o .= '<p>' . h($a['date'] . ': ' . $a['text']) . '</p>';
        $o .= form(URL, $key, ['do' => 'alerts']) . '<button class="q">Gezien</button></form></div>';
    }
    if ($t['name'] !== '' && $t['state'] !== 'klaar') {
        $log = (string)preg_replace('/^\(Reading database \.\.\.( \d+%)?\s*$\R?/m', '', str_replace("\r", "\n", (string)@file_get_contents('/var/log/dapg/task.log')));
        $o .= message($busy ? 'warn' : 'bad', h((TASKS[$t['name']] ?? $t['name']) . ' ' . ($busy ? 'loopt sinds ' . $t['started'] : 'is ' . $t['state'])) . '.')
            . '<pre>' . h(substr($log, -6000)) . '</pre>' . ($busy ? refresh(URL, 5) : '');
    }
    if (!$s['installed']) {
        if ($busy) return $o;
        $o .= '<p>PostgreSQL is nog niet geïnstalleerd.</p>' . form(URL, $key, ['do' => 'major'], 'dapg-row') . '<label>Versie<select name="major">';
        foreach ($s['supported'] as $v) $o .= '<option value="' . (int)$v['major'] . '"' . ((string)$v['major'] === $s['conf']['PG_MAJOR'] ? ' selected' : '') . '>PostgreSQL ' . (int)$v['major'] . ', updates tot ' . h(day($v['eol'])) . '</option>';
        return $o . '</select></label><button>Installeren</button></form>';
    }

    if (!$s['running'] && !$busy) $o .= message('bad', 'PostgreSQL reageert niet. Bekijk op de server <code>journalctl -u ' . h($s['service']) . '</code>.');
    $up = ($s['pg_offered'] !== '' && $s['pg_offered'] !== $s['pg_package']) || ($s['vector_offered'] !== '' && $s['vector_offered'] !== $s['vector_package']);
    $php = ['ok' => 'aanwezig in alle PHP-versies', 'mislukt' => 'bouwen mislukt'][$s['php']] ?? 'nog niet gebouwd';
    $o .= '<dl><dt>PostgreSQL</dt><dd>' . h($s['version'] ?: $s['pg_package']) . ', beveiligingsupdates tot ' . h(day($s['eol'])) . '</dd>'
        . '<dt>pgvector</dt><dd>' . h($s['vector'] ?: $s['vector_package']) . '</dd>'
        . '<dt>Bereikbaar op</dt><dd><code>127.0.0.1:' . h($s['port']) . '</code>, alleen vanaf deze server</dd>'
        . '<dt>Dienst</dt><dd><code>' . h($s['service']) . '</code></dd><dt>Data</dt><dd><code>' . h($s['data']) . '</code></dd>'
        . '<dt>PHP-koppeling</dt><dd>' . h($php) . '</dd></dl>';

    $o .= '<h2>Versies</h2>';
    if ($s['pg_offered'] === '' || $s['vector_offered'] === '') $o .= '<p>Of er updates zijn, is nog niet bekend.</p>';
    else $o .= $up ? '<p>Er is een update: PostgreSQL ' . h($s['pg_offered']) . ', pgvector ' . h($s['vector_offered']) . '.</p>'
              : '<p>PostgreSQL en pgvector zijn bijgewerkt. <span class="dapg-dim">Gecontroleerd op ' . h($s['checked']) . '.</span></p>';
    if (!$busy) {
        $o .= '<div class="dapg-row">' . form(URL, $key, ['do' => 'task', 'task' => 'update']) . '<button' . ($up ? '' : ' class="q"') . '>' . ($up ? 'Nu bijwerken' : 'Controleren en bijwerken') . '</button></form>';
        if ($s['php'] !== 'ok') $o .= form(URL, $key, ['do' => 'task', 'task' => 'php']) . '<button class="q">PHP-koppeling bouwen</button></form>';
        $o .= '</div>';
        $higher = array_filter($s['supported'], static function ($v) use ($s) { return $v['major'] > (int)$s['major']; });
        if ($s['old_major'] !== '') {
            $o .= '<p>De data van PostgreSQL ' . h($s['old_major']) . ' staat er nog als terugval.</p>' . form(URL, $key, ['do' => 'task', 'task' => 'cleanup']) . '<button class="d">Oude data definitief verwijderen</button></form>';
        } elseif ($higher) {
            $o .= '<details><summary>Overstappen naar een nieuwe hoofdversie</summary><p>De databases worden gekopieerd naar de nieuwe versie. PostgreSQL is tijdens het omzetten niet bereikbaar; mislukt het, dan draait de huidige versie gewoon weer verder.</p>'
                . form(URL, $key, ['do' => 'major', 'then' => 'upgrade'], 'dapg-row') . '<label>Nieuwe versie<select name="major">';
            foreach ($higher as $v) $o .= '<option value="' . (int)$v['major'] . '">PostgreSQL ' . (int)$v['major'] . ', updates tot ' . h(day($v['eol'])) . '</option>';
            $o .= '</select></label><button>Overstappen</button></form></details>';
        }
    }
    $o .= '<p class="dapg-dim">Hetzelfde via CustomBuild: <code>da build postgresql</code>, <code>da build pgvector</code>, <code>da build postgresql_upgrade</code>.</p>';

    $c = $s['conf']; $chk = static function (string $k, string $l) use ($c): string {
        return '<label class="c"><input type="checkbox" name="' . $k . '" value="yes"' . ($c[$k] === 'yes' ? ' checked' : '') . '>' . h($l) . '</label>'; };
    $o .= '<h2>Instellingen</h2>' . form(URL, $key, ['do' => 'settings'])
        . '<div class="dapg-row"><label>Databases per account, als het pakket niets aangeeft<input type="text" name="DEFAULT_LIMIT" value="' . h($c['DEFAULT_LIMIT']) . '" pattern="[0-9]+|unlimited" title="Een aantal, of unlimited" required></label>'
        . '<label>Verbindingen per gebruiker<input type="number" min="1" max="1000" name="CONNECTIONS_PER_USER" value="' . h($c['CONNECTIONS_PER_USER']) . '" required></label>'
        . '<label>Verbindingen per account, alle gebruikers samen<input type="number" min="1" max="1000" name="CONNECTIONS_PER_ACCOUNT" value="' . h($c['CONNECTIONS_PER_ACCOUNT']) . '" required></label></div>'
        . '<div class="dapg-row">' . $chk('FOLLOW_DA_UPDATES', 'Meenemen in "da build updates"') . $chk('ACCOUNT_BACKUP', 'Databases opnemen in de accountback-up van DirectAdmin') . '</div>'
        . '<p><button class="q">Opslaan</button></p></form>';

    $acc = $s['running'] ? dapg_json(['accounts']) : null;
    $o .= '<h2>Accounts met databases</h2>';
    if ($acc === null) return $o . '<p>Het overzicht kon niet worden gelezen.</p>';
    if (!$acc) return $o . '<p>Nog geen enkel account heeft een PostgreSQL-database.</p>';
    $o .= '<div class="dapg-scroll"><table><thead><tr><th>Account</th><th class="n">Databases</th><th class="n">Grootte</th></tr></thead><tbody>';
    foreach ($acc as $a) $o .= '<tr><td>' . h($a['account']) . '</td><td class="n">' . (int)$a['databases'] . '</td><td class="n">' . h(size((int)$a['size'])) . '</td></tr>';
    return $o . '</tbody></table></div>';
}
