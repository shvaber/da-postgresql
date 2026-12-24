<?php
// Klantpagina. Draait als systeemgebruiker "dapg"; DirectAdmin geeft door wie er
// is ingelogd. Alles wat hier gebeurt, controleert dapg nog eens op het account.
declare(strict_types=1);
require __DIR__ . '/app.php';

const URL = '/CMD_PLUGINS/dapg/index.html';

echo css(), '<div class="dapg"><h1>PostgreSQL</h1>';
echo cards(main()), '</div>';

function main(): string {
    $state = (string)@file_get_contents('/var/lib/dapg/server.state');
    if (!preg_match('/^MAJOR=[0-9]+$/m', $state)) {
        $task = (string)@file_get_contents('/var/lib/dapg/task');
        return preg_match('/^NAME=install$/m', $task) && preg_match('/^STATE=bezig$/m', $task)
            ? message('warn', 'PostgreSQL wordt nog ingericht. Probeer het over een paar minuten opnieuw.')
            : message('warn', 'PostgreSQL is op deze server niet beschikbaar. Neem contact op met de beheerder.');
    }
    if (preg_match('/^REMOVING=yes$/m', $state)) return message('warn', 'PostgreSQL wordt van deze server verwijderd. Neem contact op met de beheerder.');
    $a = account();
    if ($a === '') return message('bad', 'Dit account is niet bekend bij PostgreSQL. Neem contact op met de beheerder.');

    $msg = '';
    if (is_post()) {
        $p = post();
        $msg = form_ok('user', $a, $p) ? act($a, $p) : message('bad', 'Het formulier is verlopen. Probeer het opnieuw.');
    }
    $info = dapg_json(['account-info', $a]);
    if ($info === null) return $msg . message('bad', 'PostgreSQL is nu niet bereikbaar. Probeer het later opnieuw.');
    if ($info['held']) return message('warn', 'PostgreSQL is voor dit account nog niet vrijgegeven. Neem contact op met de beheerder.');
    if ($info['suspended']) return message('warn', 'Dit account is geblokkeerd; de databases zijn bewaard.');

    $db = field(query(), 'db');
    foreach ($info['databases'] as $d) if ($d['name'] === $db) return $msg . page_db($a, $info, $d);
    return $msg . page_list($a, $info);
}

function act(string $a, array $p): string {
    $db = field($p, 'db'); $user = field($p, 'user');
    switch (field($p, 'do')) {
        case 'create':
            $name = $a . '_' . strtolower(field($p, 'name'));
            [$rc, , $err] = dapg(['db-create', $a, $name]);
            if ($rc !== 0) return message('bad', h(reason($err)));
            if (field($p, 'withuser') !== 'yes') return message('good', 'Database <code>' . h($name) . '</code> is aangemaakt.');
            $pw = new_password();
            [$rc, , $err] = dapg(['user-create', $a, $name], $pw);
            if ($rc === 0) [$rc, , $err] = dapg(['grant', $a, $name, $name]);
            if ($rc !== 0) return message('warn', 'De database <code>' . h($name) . '</code> is aangemaakt, maar de gebruiker niet: ' . h(reason($err)));
            return credentials('Database en gebruiker zijn aangemaakt.', $a, $name, $pw, $name);
        case 'adduser':
            $name = $a . '_' . strtolower(field($p, 'name')); $pw = new_password();
            [$rc, , $err] = dapg(['user-create', $a, $name], $pw);
            if ($rc === 0 && $db !== '') [$rc, , $err] = dapg(['grant', $a, $name, $db]);
            return $rc === 0 ? credentials('De gebruiker is aangemaakt.', $a, $name, $pw, $db) : message('bad', h(reason($err)));
        case 'password':
            $pw = new_password();
            [$rc, , $err] = dapg(['user-password', $a, $user], $pw);
            return $rc === 0 ? credentials('Het wachtwoord is gewijzigd.', $a, $user, $pw, '') : message('bad', h(reason($err)));
        case 'grant':   return done(dapg(['grant', $a, $user, $db]), 'De gebruiker heeft nu toegang.');
        case 'revoke':  return done(dapg(['revoke', $a, $user, $db]), 'De toegang is ingetrokken.');
        case 'dropuser':return done(dapg(['user-drop', $a, $user]), 'De gebruiker is verwijderd.');
        case 'extension':return done(dapg(['ext-enable', $a, $db, field($p, 'ext')]), 'De extensie staat aan.');
        case 'drop':
            if (field($p, 'confirm') !== $db) return message('bad', 'De naam klopt niet; er is niets verwijderd.');
            return done(dapg(['db-drop', $a, $db]), 'De database is verwijderd.');
        case 'export':  return done(dapg(['job-submit', $a, 'export', $db]), 'De export is gestart.');
        case 'import':
            return done(dapg(['job-submit', $a, 'import', $db, field($p, 'file'), field($p, 'fresh') === 'yes' ? 'yes' : 'no']), 'De import is gestart.');
    }
    return message('bad', 'Onbekende actie.');
}
function done(array $r, string $ok): string { return $r[0] === 0 ? message('good', h($ok)) : message('bad', h(reason($r[2]))); }

function credentials(string $title, string $a, string $user, string $pw, string $db): string {
    $info = dapg_json(['account-info', $a]); $port = (int)($info['port'] ?? 5432);
    $env = "DB_CONNECTION=pgsql\nDB_HOST=127.0.0.1\nDB_PORT=$port\nDB_DATABASE=" . ($db !== '' ? $db : '<database>') . "\nDB_USERNAME=$user\nDB_PASSWORD=$pw";
    return message('good', h($title) . ' Bewaar het wachtwoord nu; het wordt maar één keer getoond.') . '<pre>' . h($env) . '</pre>';
}

/** Knop die Adminer opent in een nieuw tabblad, al ingelogd (zie web/adminer.php). */
function adminer_button(array $info, string $key, string $db = ''): string {
    if (empty($info['adminer'])) return '';
    // Het kenmerk staat ook in het adres, voor het geval DirectAdmin in RAW-modus
    // geen formuliergegevens doorgeeft.
    $q = http_build_query(['key' => $key] + ($db !== '' ? ['db' => $db] : []));
    return '<div class="dapg-row"><form method="post" action="/CMD_PLUGINS/dapg/adminer.raw?' . h($q) . '" target="_blank" rel="noopener">'
        . '<input type="hidden" name="key" value="' . h($key) . '">' . ($db !== '' ? '<input type="hidden" name="db" value="' . h($db) . '">' : '')
        . '<button class="q" title="Tabellen en gegevens bekijken en wijzigen in de browser. De login vervalt na ' . (int)$info['adminer_hours'] . ' uur.">Openen in Adminer</button></form></div>';
}

/** @return array{0:int,1:?int} gebruikte bytes en de limiet van het pakket (null = geen) */
function space(array $info): array {
    return [array_sum(array_column($info['databases'], 'size')), $info['max'] === 'unlimited' ? null : (int)$info['max'] * 1048576];
}
function space_message(array $info): string {
    [$used, $max] = space($info);
    if ($max === null || $used < $max * 0.9) return '';
    $tip = ' Ruimte van verwijderde rijen komt pas vrij na <code>VACUUM FULL</code> op die tabel.';
    return $used >= $max
        ? message('bad', 'De schijfruimte voor PostgreSQL in dit pakket is op: ' . h(size($used)) . ' van ' . h(size($max)) . '. Uw websites blijven werken, maar een nieuwe database maken of importeren kan niet. Verwijder gegevens of vraag om een groter pakket.' . $tip)
        : message('warn', 'De schijfruimte voor PostgreSQL in dit pakket is bijna op: ' . h(size($used)) . ' van ' . h(size($max)) . '.' . $tip);
}

function page_list(string $a, array $info): string {
    $key = form_key('user', $a); $n = count($info['databases']); $lim = $info['limit'];
    $full = $lim !== 'unlimited' && $n >= (int)$lim;
    $s = '<p class="dapg-dim">PostgreSQL ' . h(explode(' ', $info['version'])[0]) . ' met pgvector. Verbinden kan vanaf deze server via <code>127.0.0.1</code>, poort <code>' . (int)$info['port'] . '</code>.</p>';
    if ($lim === '0') return $s . message('warn', 'PostgreSQL zit niet in dit pakket. Neem contact op met de beheerder.');
    [$used, $max] = space($info);
    $s .= space_message($info);

    $s .= '<h2>Databases (' . $n . ($lim === 'unlimited' ? '' : ' van ' . (int)$lim) . ')</h2>';
    if ($n) {
        $s .= '<div class="dapg-scroll"><table><thead><tr><th>Naam</th><th>Gebruikers</th><th class="n">Grootte</th><th></th></tr></thead><tbody>';
        foreach ($info['databases'] as $d) {
            $u = '';
            foreach ($d['users'] as $x) $u .= '<span class="dapg-tag">' . h($x) . '</span>';
            $s .= '<tr><td><code>' . h($d['name']) . '</code></td><td>' . ($u ?: '<span class="dapg-dim">geen</span>') . '</td><td class="n">' . h(size((int)$d['size']))
                . '</td><td class="x"><a href="' . URL . '?db=' . h(rawurlencode($d['name'])) . '">Beheren</a></td></tr>';
        }
        $s .= '</tbody></table></div>' . ($max === null ? '' : '<p class="dapg-dim">In gebruik: ' . h(size($used)) . ' van ' . h(size($max)) . '.</p>') . adminer_button($info, $key);
    } else $s .= '<p>Er is nog geen database. Maak hieronder de eerste aan.</p>';

    if ($full) $s .= '<p class="dapg-dim">Het maximum van dit pakket is bereikt.</p>';
    elseif ($max !== null && $used >= $max) $s .= '';
    else $s .= form(URL, $key, ['do' => 'create'], 'dapg-row')
        . '<label>Nieuwe database<span class="dapg-pre"><span>' . h($a) . '_</span><input type="text" name="name" required pattern="[A-Za-z0-9][A-Za-z0-9_]{0,40}" maxlength="41" autocomplete="off" title="Letters, cijfers en _"></span></label>'
        . '<label class="c"><input type="checkbox" name="withuser" value="yes" checked>Maak ook een gebruiker met dezelfde naam</label>'
        . '<button>Aanmaken</button></form>';

    if ($info['users']) {
        $s .= '<h2>Gebruikers</h2>';
        foreach ($info['users'] as $u) {
            $s .= '<details><summary><code>' . h($u) . '</code></summary><p>Websites die deze gebruiker gebruiken, verliezen de verbinding tot u de nieuwe gegevens invult.</p><div class="dapg-row">'
                . form(URL, $key, ['do' => 'password', 'user' => $u]) . '<button class="q">Nieuw wachtwoord maken</button></form>'
                . form(URL, $key, ['do' => 'dropuser', 'user' => $u]) . '<button class="d">Gebruiker verwijderen</button></form></div></details>';
        }
    }
    return $s . jobs($a, URL);
}

function page_db(string $a, array $info, array $d): string {
    $db = $d['name']; $url = URL . '?db=' . rawurlencode($db); $key = form_key('user', $a);
    $s = '<p class="dapg-crumb"><a href="' . URL . '">Alle databases</a><span class="dapg-dim" aria-hidden="true">›</span><code>' . h($db) . '</code><span class="dapg-dim">' . h(size((int)$d['size'])) . '</span></p>'
        . space_message($info) . adminer_button($info, $key, $db);
    [$used, $max] = space($info); $over = $max !== null && $used >= $max;

    $s .= '<h2>Toegang</h2>';
    if ($d['users']) {
        $s .= '<table><tbody>';
        foreach ($d['users'] as $u) $s .= '<tr><td><code>' . h($u) . '</code></td><td class="x">' . form($url, $key, ['do' => 'revoke', 'db' => $db, 'user' => $u], 'i') . '<button class="q">Toegang intrekken</button></form></td></tr>';
        $s .= '</tbody></table>';
    } else $s .= '<p>Nog geen enkele gebruiker kan bij deze database.</p>';
    $other = array_values(array_diff($info['users'], $d['users']));
    if ($other) {
        $s .= form($url, $key, ['do' => 'grant', 'db' => $db], 'dapg-row') . '<label>Bestaande gebruiker<select name="user">';
        foreach ($other as $u) $s .= '<option>' . h($u) . '</option>';
        $s .= '</select></label><button class="q">Toegang geven</button></form>';
    }
    $s .= form($url, $key, ['do' => 'adduser', 'db' => $db], 'dapg-row')
        . '<label>Nieuwe gebruiker<span class="dapg-pre"><span>' . h($a) . '_</span><input type="text" name="name" required pattern="[A-Za-z0-9][A-Za-z0-9_]{0,40}" maxlength="41" autocomplete="off" title="Letters, cijfers en _"></span></label><button class="q">Aanmaken met toegang</button></form>';

    $ext = dapg_json(['ext-list', $a, $db]) ?? []; $on = ''; $opt = '';
    foreach ($ext as $e) {
        if ($e['installed'] !== null) $on .= '<span class="dapg-tag" title="' . h($e['comment']) . '">' . h(($e['name'] === 'vector' ? 'pgvector' : $e['name']) . ' ' . $e['installed']) . '</span>';
        else $opt .= '<option value="' . h($e['name']) . '">' . h($e['name']) . '</option>';
    }
    $s .= '<h2>Extensies</h2><p>' . ($on ?: '<span class="dapg-dim">geen</span>') . '</p>';
    if ($opt) $s .= form($url, $key, ['do' => 'extension', 'db' => $db], 'dapg-row') . '<label>Extensie<select name="ext">' . $opt . '</select></label><button class="q">Aanzetten</button></form>';

    $s .= '<h2>Export en import</h2><p>Bestanden staan in de map <code>pgsql_backups</code> in uw homedir. Via Bestandsbeheer of FTP kunt u ze ophalen of neerzetten.</p>'
        . form($url, $key, ['do' => 'export', 'db' => $db]) . '<button class="q">Export maken</button></form>';
    $files = $over ? [] : dapg_json(['files', $a]);
    if ($over) $s .= '<p class="dapg-dim">Importeren kan niet zolang de schijfruimte van dit pakket op is.</p>';
    elseif ($files === null) $s .= '<p class="dapg-dim">De bestandenlijst is nu niet beschikbaar. Ververs de pagina over een moment.</p>';
    elseif ($files) {
        $s .= form($url, $key, ['do' => 'import', 'db' => $db], 'dapg-row') . '<label>Bestand<select name="file">';
        foreach ($files as $f) $s .= '<option value="' . h($f['name']) . '">' . h($f['name'] . ' (' . size((int)$f['size']) . ')') . '</option>';
        $s .= '</select></label><label class="c"><input type="checkbox" name="fresh" value="yes">Huidige inhoud vervangen</label><button class="q">Importeren</button></form>';
    } else $s .= '<p class="dapg-dim">Geen bestand gevonden om te importeren (.sql, .sql.gz of .dump).</p>';
    $s .= jobs($a, $url, $db);

    return $s . '<h2>Verwijderen</h2><details><summary>Database verwijderen</summary><p>Alle gegevens in deze database gaan verloren. Typ de naam om te bevestigen.</p>'
        . form(URL, $key, ['do' => 'drop', 'db' => $db], 'dapg-row') . '<label>Naam van de database<input type="text" name="confirm" required autocomplete="off"></label><button class="d">Definitief verwijderen</button></form></details>';
}

function jobs(string $a, string $url, string $db = ''): string {
    $jobs = array_filter(dapg_json(['jobs', $a]) ?? [], static function ($j) use ($db) { return $db === '' || $j['database'] === $db; });
    if (!$jobs) return '';
    $s = '<h2>Taken</h2>'; $busy = false;
    foreach ($jobs as $j) {
        $busy = $busy || in_array($j['state'], ['wacht', 'bezig'], true);
        $s .= '<details' . ($j['state'] === 'mislukt' || $j['state'] === 'klaar met fouten' ? ' open' : '') . '><summary>' . h(ucfirst($j['kind'])) . ' ' . h($j['database']) . ': ' . h($j['state'])
            . ' <span class="dapg-dim">' . h($j['changed']) . '</span></summary>' . ($j['log'] !== '' ? '<pre>' . h($j['log']) . '</pre>' : '') . '</details>';
    }
    return $s . ($busy ? refresh($url, 4) : '');
}
