<?php
// Beheerpagina. Draait als root; DirectAdmin laat hier alleen admins toe.
declare(strict_types=1);
require __DIR__ . '/app.php';

const URL = '/CMD_PLUGINS_ADMIN/dapg/index.html';
const TASKS = ['install' => 'Installatie', 'update' => 'Update', 'pgvector' => 'Update van pgvector', 'upgrade' => 'Versie-upgrade',
    'cleanup' => 'Opruimen', 'php' => 'PHP-koppeling', 'adminer' => 'Installatie van Adminer', 'apply' => 'Instellingen toepassen', 'backup' => 'Serverback-up', 'remove' => 'Verwijderen van PostgreSQL'];

echo css(), '<div class="dapg"><h1>PostgreSQL</h1>';
echo cards(main()), '</div>';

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
            return in_array($t, ['update', 'php', 'adminer', 'cleanup', 'apply', 'backup'], true) ? $start($t) : message('bad', 'Onbekende taak.');
        case 'major': return $set('PG_MAJOR', field($p, 'major')) ?? $start('upgrade');
        case 'check': return $set('PG_MAJOR', field($p, 'major')) ?? '';
        case 'activate':
            if ($e = $set('PG_MAJOR', field($p, 'major'))) return $e;
            // De controle nog één keer, want sinds het laden kan er iets veranderd zijn.
            [$rc] = dapg(['preflight']);
            return $rc === 0 ? $start('install') : message('bad', 'Niet alle controles zijn in orde. Er is niets geïnstalleerd; zie de punten hieronder.');
        case 'remove':
            if (strtolower(field($p, 'confirm')) !== 'verwijderen') return message('bad', 'Typ verwijderen om te bevestigen. Er is niets verwijderd.');
            return $start('remove');
        case 'remove_cancel':
            [$rc, , $err] = dapg(['remove-server', '--cancel']);
            return $rc === 0 ? message('good', 'Verwijderen is afgebroken. PostgreSQL blijft en klanten kunnen weer verbinden.') : message('bad', h(reason($err)));
        case 'settings':
            foreach (['DEFAULT_LIMIT', 'DEFAULT_SIZE', 'CONNECTIONS_PER_USER', 'CONNECTIONS_PER_ACCOUNT', 'DISK_WARN', 'MEMORY_PERCENT', 'BACKUP_DAYS'] as $k)
                if ($e = $set($k, field($p, $k))) return $e;
            foreach (['FOLLOW_DA_UPDATES', 'ACCOUNT_BACKUP', 'NOTIFY', 'BACKUP'] as $k) if ($e = $set($k, field($p, $k) === 'yes' ? 'yes' : 'no')) return $e;
            return message('good', 'De instellingen zijn opgeslagen.');
        case 'notify':
            [$rc, , $err] = dapg(['notify', '--test']);
            return $rc === 0 ? message('good', 'Het testbericht is verstuurd. Kijk bij de berichten in DirectAdmin.') : message('bad', h(reason($err)));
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
    if ($s['plugin_new'] !== '') $o .= message('info', 'Versie ' . h($s['plugin_new']) . ' van deze plugin is uit; hier draait ' . h($s['plugin']) . '. Bijwerken kan in de Plugin Manager. PostgreSQL en de databases blijven daarbij ongewijzigd.');
    if ($t['name'] !== '' && $t['state'] !== 'klaar') {
        $log = (string)preg_replace('/^\(Reading database \.\.\.( \d+%)?\s*$\R?/m', '', str_replace("\r", "\n", (string)@file_get_contents('/var/log/dapg/task.log')));
        $o .= message($busy ? 'warn' : 'bad', h((TASKS[$t['name']] ?? $t['name']) . ' ' . ($busy ? 'loopt sinds ' . $t['started'] : 'is ' . $t['state'])) . '.')
            . '<pre>' . h(substr($log, -6000)) . '</pre>' . ($busy ? refresh(URL, 5) : '');
    }
    if (!$s['installed']) {
        if ($busy) return $o;
        if ($s['removed']) $o .= message('good', 'PostgreSQL is verwijderd op ' . h($s['removed']['date']) . '. De export van alle databases staat in <code>' . h($s['removed']['export']) . '</code>.'
            . ($s['removed']['kept'] !== '' ? ' Gebleven, omdat andere software ze nodig heeft: ' . h($s['removed']['kept']) . '.' : ''));
        return $o . activation($s, $key);
    }
    if ($s['removing']) {
        if ($busy) return $o;
        return $o . message('bad', 'Het verwijderen van PostgreSQL is niet afgerond. Klanten kunnen intussen niet bij hun databases.')
            . '<div class="dapg-row">' . form(URL, $key, ['do' => 'remove', 'confirm' => 'verwijderen']) . '<button class="d">Verwijderen afmaken</button></form>'
            . form(URL, $key, ['do' => 'remove_cancel']) . '<button class="q">Afbreken en PostgreSQL houden</button></form></div>';
    }

    if (!$s['running'] && !$busy) $o .= message('bad', 'PostgreSQL reageert niet. Bekijk op de server <code>journalctl -u ' . h($s['service']) . '</code>.');
    $up = ($s['pg_offered'] !== '' && $s['pg_offered'] !== $s['pg_package']) || ($s['vector_offered'] !== '' && $s['vector_offered'] !== $s['vector_package']);
    $php = ['ok' => 'aanwezig in alle PHP-versies', 'mislukt' => 'bouwen mislukt', 'ontbreekt' => 'ontbreekt in een PHP-versie',
        'herstart' => 'gebouwd, maar PHP-FPM moet nog opnieuw starten'][$s['php']] ?? 'nog niet gebouwd';
    $c = $s['conf']; $b = $s['backup'];
    $disk = $s['disk_used'] === null ? 'onbekend' : (int)$s['disk_used'] . '% gebruikt, ' . size((int)$s['disk_free'] * 1048576) . ' vrij'
        . (['vol' => '; bijna vol', 'kritiek' => '; zo goed als vol'][$s['disk_state']] ?? '');
    $o .= '<dl><dt>PostgreSQL</dt><dd>' . h($s['version'] ?: $s['pg_package']) . ', beveiligingsupdates tot ' . h(day($s['eol'])) . '</dd>'
        . '<dt>pgvector</dt><dd>' . h($s['vector'] ?: $s['vector_package']) . '</dd>'
        . '<dt>Bereikbaar op</dt><dd><code>127.0.0.1:' . h($s['port']) . '</code>, alleen vanaf deze server</dd>'
        . '<dt>Dienst</dt><dd><code>' . h($s['service']) . '</code></dd><dt>Data</dt><dd><code>' . h($s['data']) . '</code></dd>'
        . '<dt>Schijf</dt><dd>' . h($disk) . '</dd>'
        . ($s['memory'] !== '' ? '<dt>Geheugen</dt><dd>' . h($s['memory']) . ' voor buffers</dd>' : '')
        . '<dt>PHP-koppeling</dt><dd>' . h($php) . '</dd>'
        . '<dt>Adminer</dt><dd>' . ($s['adminer'] !== '' ? h($s['adminer']) . ' op <code>' . h($s['adminer_url']) . '</code>; klanten openen het met één klik vanuit hun pagina PostgreSQL'
            : ($s['conf']['ADMINER'] === 'yes' ? 'niet geïnstalleerd' : 'staat uit (ADMINER=no)')) . '</dd></dl>';

    if ($s['apply_pending'] && $s['running'] && !$busy) $o .= '<div class="dapg-msg"><p>Er zijn instellingen die pas gelden nadat PostgreSQL opnieuw is gestart, zoals de verdeling van het geheugen. Websites zijn dan een paar seconden zonder database.</p>'
        . form(URL, $key, ['do' => 'task', 'task' => 'apply']) . '<button class="q">Toepassen en herstarten</button></form></div>';

    $o .= '<h2>Versies</h2>';
    if ($s['pg_offered'] === '' || $s['vector_offered'] === '') $o .= '<p>Of er updates zijn, is nog niet bekend.</p>';
    else $o .= $up ? '<p>Er is een update: PostgreSQL ' . h($s['pg_offered']) . ', pgvector ' . h($s['vector_offered']) . '.</p>'
              : '<p>PostgreSQL en pgvector zijn bijgewerkt. <span class="dapg-dim">Gecontroleerd op ' . h($s['checked']) . '.</span></p>';
    if (!$busy) {
        $o .= '<div class="dapg-row">' . form(URL, $key, ['do' => 'task', 'task' => 'update']) . '<button' . ($up ? '' : ' class="q"') . '>' . ($up ? 'Nu bijwerken' : 'Controleren en bijwerken') . '</button></form>';
        if ($s['php'] !== 'ok') $o .= form(URL, $key, ['do' => 'task', 'task' => 'php']) . '<button class="q">PHP-koppeling bouwen</button></form>';
        if ($s['conf']['ADMINER'] === 'yes' && $s['adminer'] !== $s['adminer_latest'])
            $o .= form(URL, $key, ['do' => 'task', 'task' => 'adminer']) . '<button class="q">' . ($s['adminer'] === '' ? 'Adminer installeren' : 'Adminer bijwerken') . '</button></form>';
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

    $o .= '<h2>Serverback-up</h2><p>' . ($c['BACKUP'] === 'yes'
            ? 'Elke nacht komt er een back-up van alle PostgreSQL-databases in <code>' . h($c['BACKUP_DIR']) . '</code>, los van de accountback-up. Back-ups blijven ' . (int)$c['BACKUP_DAYS'] . ($c['BACKUP_DAYS'] === '1' ? ' dag' : ' dagen') . ' staan.'
            : 'De dagelijkse serverback-up staat uit. Aanzetten kan hieronder bij Instellingen.') . '</p>'
        . ($b['last'] !== '' ? '<p>Laatste back-up: ' . h($b['last']) . ', ' . h($b['result']) . ($b['size'] !== '' && $b['result'] !== 'mislukt' ? ' (' . h(size((int)$b['size'] * 1048576)) . ')' : '') . '.'
            . ($b['result'] !== 'volledig' ? ' Laatste volledige: ' . h($b['ok'] !== '' ? $b['ok'] : 'nog geen') . '.' : '') . '</p>' : '')
        . ($busy || !$s['running'] ? '' : form(URL, $key, ['do' => 'task', 'task' => 'backup']) . '<button class="q">Nu een back-up maken</button></form>')
        . '<p class="dapg-dim">De map staat op deze server. Kopieer hem ook naar een andere plek, anders gaat hij verloren als de server uitvalt. Terugzetten: <code>dapg backup-restore &lt;account&gt;</code>.</p>';

    $chk = static function (string $k, string $l) use ($c): string {
        return '<label class="c"><input type="checkbox" name="' . $k . '" value="yes"' . ($c[$k] === 'yes' ? ' checked' : '') . '>' . h($l) . '</label>'; };
    $o .= '<h2>Instellingen</h2>' . form(URL, $key, ['do' => 'settings'])
        . '<div class="dapg-row"><label>Databases per account, als het pakket niets aangeeft<input type="text" name="DEFAULT_LIMIT" value="' . h($c['DEFAULT_LIMIT']) . '" pattern="[0-9]+|unlimited" title="Een aantal, of unlimited" required></label>'
        . '<label>Schijfruimte per account in MB, als het pakket niets aangeeft<input type="text" name="DEFAULT_SIZE" value="' . h($c['DEFAULT_SIZE']) . '" pattern="[0-9]+|unlimited" title="Een aantal MB, of unlimited" required></label></div>'
        . '<div class="dapg-row">'
        . '<label>Verbindingen per gebruiker<input type="number" min="1" max="1000" name="CONNECTIONS_PER_USER" value="' . h($c['CONNECTIONS_PER_USER']) . '" required></label>'
        . '<label>Verbindingen per account, alle gebruikers samen<input type="number" min="1" max="1000" name="CONNECTIONS_PER_ACCOUNT" value="' . h($c['CONNECTIONS_PER_ACCOUNT']) . '" required></label></div>'
        . '<div class="dapg-row"><label>Waarschuwen als de schijf zo vol is (%)<input type="number" min="50" max="97" name="DISK_WARN" value="' . h($c['DISK_WARN']) . '" required></label>'
        . '<label>Geheugen voor PostgreSQL (%, 0 = standaard)<input type="number" min="0" max="40" name="MEMORY_PERCENT" value="' . h($c['MEMORY_PERCENT']) . '" required></label>'
        . '<label>Serverback-ups bewaren (dagen)<input type="number" min="1" max="90" name="BACKUP_DAYS" value="' . h($c['BACKUP_DAYS']) . '" required></label></div>'
        . '<div class="dapg-row">' . $chk('BACKUP', 'Dagelijkse serverback-up maken') . $chk('NOTIFY', 'Meldingen ook als bericht van DirectAdmin versturen')
        . $chk('FOLLOW_DA_UPDATES', 'Meenemen in "da build updates"') . $chk('ACCOUNT_BACKUP', 'Databases opnemen in de accountback-up van DirectAdmin') . '</div>'
        . '<p><button class="q">Opslaan</button></p></form>'
        . ($c['NOTIFY'] === 'yes' ? form(URL, $key, ['do' => 'notify']) . '<button class="q">Testbericht sturen</button></form><p class="dapg-dim">Elke beheerder kiest bij de berichten in DirectAdmin zelf of hij ze ook per e-mail krijgt.</p>' : '');

    $acc = $s['running'] ? dapg_json(['accounts']) : null;
    $o .= '<h2>Accounts met databases</h2>';
    if ($acc === null) $o .= '<p>Het overzicht kon niet worden gelezen.</p>';
    elseif (!$acc) $o .= '<p>Nog geen enkel account heeft een PostgreSQL-database.</p>';
    else {
        $o .= '<div class="dapg-scroll"><table><thead><tr><th>Account</th><th class="n">Databases</th><th class="n">Grootte</th><th class="n">Limiet</th></tr></thead><tbody>';
        foreach ($acc as $a) {
            $max = $a['max'] === null ? null : (int)$a['max'] * 1048576;
            $o .= '<tr><td>' . h($a['account']) . '</td><td class="n">' . (int)$a['databases'] . '</td><td class="n">' . h(size((int)$a['size'])) . '</td><td class="n">'
                . ($max === null ? '<span class="dapg-dim">geen</span>' : h(size($max)) . ((int)$a['size'] >= $max ? ', <strong>bereikt</strong>' : '')) . '</td></tr>';
        }
        $o .= '</tbody></table></div>';
    }
    return $busy ? $o : $o . removal($s, $key, $acc);
}

/** Checklist en de knop Activeren, zolang PostgreSQL er niet is. */
function activation(array $s, string $key): string {
    $c = dapg_json(['checks']);
    if ($c === null) return message('bad', 'De controle kon niet worden uitgevoerd. Voer op de server <code>dapg preflight</code> uit.');
    $count = ['ok' => 0, 'let' => 0, 'fout' => 0];
    $list = '';
    foreach ($c['checks'] as $k) {
        $st = isset($count[$k['state']]) ? $k['state'] : 'fout'; $count[$st]++;
        [$icon, $say] = ['ok' => ['✓', 'in orde'], 'let' => ['!', 'let op'], 'fout' => ['✕', 'moet worden opgelost']][$st];
        $list .= '<li class="' . $st . '"><span class="i" aria-hidden="true">' . $icon . '</span><strong>' . h($k['name'])
            . '<span class="dapg-sr">: ' . $say . '</span></strong><span>' . h(ucfirst($k['text'])) . '.</span></li>';
    }
    $major = (int)$c['major'];
    $o = '<p>De plugin is geïnstalleerd, maar PostgreSQL zelf nog niet. Hieronder staat of deze server er klaar voor is.</p>'
        . '<h2>Controle</h2>' . form(URL, $key, ['do' => 'check'], 'dapg-row') . '<label>Versie<select name="major">';
    foreach ($s['supported'] as $v) $o .= '<option value="' . (int)$v['major'] . '"' . ((int)$v['major'] === $major ? ' selected' : '') . '>PostgreSQL ' . (int)$v['major'] . ', updates tot ' . h(day($v['eol'])) . '</option>';
    $o .= '</select></label><button class="q">Opnieuw controleren</button></form>';
    $o .= $count['fout'] ? message('bad', $count['fout'] === 1 ? 'Eén punt moet eerst worden opgelost.' : $count['fout'] . ' punten moeten eerst worden opgelost.')
        : message('good', 'Alles in orde' . ($count['let'] ? ', met ' . ($count['let'] === 1 ? 'één punt' : $count['let'] . ' punten') . ' om op te letten.' : '.'));
    $o .= '<ul class="dapg-check">' . $list . '</ul>';

    $o .= '<h2>Activeren</h2><p>Activeren voegt de pakketbron van postgresql.org toe (alleen voor PostgreSQL en pgvector), installeert PostgreSQL ' . $major
        . ' met pgvector en maakt een eigen database aan op de poort hierboven.'
        . ($s['conf']['PHP_EXTENSIONS'] === 'yes' ? ' Daarna worden pgsql en pdo_pgsql via CustomBuild aan PHP toegevoegd.' : '')
        . ' Dat duurt een paar minuten; de voortgang verschijnt op deze pagina.</p>';
    if ($c['ready']) return $o . form(URL, $key, ['do' => 'activate', 'major' => (string)$major]) . '<button>PostgreSQL ' . $major . ' activeren</button></form>';
    return $o . '<p><button disabled>PostgreSQL ' . $major . ' activeren</button></p><p class="dapg-dim">Los eerst de punten met een kruis op en klik dan op Opnieuw controleren.</p>';
}

/** Alles weg: PostgreSQL, pgvector en de databases, na een export. */
function removal(array $s, string $key, ?array $acc): string {
    $n = 0; $b = 0;
    foreach ($acc ?? [] as $a) { $n += (int)$a['databases']; $b += (int)$a['size']; }
    $what = 'alle databases van alle klanten' . ($acc === null ? '' : ' (' . $n . ($n === 1 ? ' database, ' : ' databases, ') . size($b) . ')');
    return '<h2>Verwijderen</h2><details><summary>PostgreSQL volledig van deze server verwijderen</summary>'
        . '<p>Dit verwijdert PostgreSQL ' . h($s['major']) . ', pgvector en ' . h($what) . '. Eerst komt er van elke database een export in <code>/var/lib/dapg-export-…</code>, alleen leesbaar voor root. Lukt de export niet, dan wordt er niets verwijderd.</p>'
        . '<p>Blijft staan: de plugin zelf, andere PostgreSQL-installaties op deze server, de PHP-koppeling en de bestanden in pgsql_backups van klanten. Daarna kun je PostgreSQL hier opnieuw activeren.</p>'
        . '<p>Wil je alleen van de plugin af en PostgreSQL houden? Verwijder dan de plugin in de Plugin Manager.</p>'
        . form(URL, $key, ['do' => 'remove'], 'dapg-row') . '<label><span>Typ <strong>verwijderen</strong> om te bevestigen</span><input type="text" name="confirm" autocomplete="off" spellcheck="false" required></label>'
        . '<button class="d">Alles verwijderen</button></form></details>';
}
