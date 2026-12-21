<?php
// Beheerd door de DirectAdmin-plugin dapg en bij elke update overschreven.
// Adminer leest dit bestand zelf in, omdat het naast index.php staat.
//
// Dit Adminer werkt alleen met PostgreSQL op deze server en alleen met de
// tijdelijke login die DirectAdmin aanmaakt (sso.<account>). Een gewone
// gebruiker wordt hier niet eens geprobeerd, dus het formulier is niet te
// gebruiken om wachtwoorden te raden. Andere databasesoorten zijn dicht: met
// SQLite zou Adminer bestanden op de server openen, met MySQL andere servers.
namespace Dapg;

class Login extends \Adminer\Plugin {
    const SERVER = '127.0.0.1:@PORT@';
    const LOGIN = '~^sso\.[a-z][a-z0-9_-]{0,31}$~D';

    function __construct() {
        // Adminer heeft het stuurprogramma op dit moment al gekozen, behalve
        // MySQL; dat komt pas later, als er geen ander in het adres staat.
        $driver = \defined('Adminer\DRIVER') ? \Adminer\DRIVER : '';
        if (($driver !== '' && $driver !== 'pgsql') || ($driver === '' && isset($_GET['username']))) {
            header('HTTP/1.1 403 Forbidden');
            exit('Hier kan alleen PostgreSQL.');
        }
        if (isset($_GET['username']) && !self::ok($_GET['username'])) unset($_GET['username']);
        if (isset($_POST['auth'])) {
            if (\is_array($_POST['auth']) && self::ok($_POST['auth']['username'] ?? null)) {
                $_POST['auth']['driver'] = 'pgsql';
                $_POST['auth']['server'] = '';
                unset($_POST['auth']['permanent']);
            } else {
                unset($_POST['auth']);
            }
        }
    }

    private static function ok($login): bool {
        return \is_string($login) && preg_match(self::LOGIN, $login) === 1;
    }

    function credentials() {
        return array(self::SERVER, $_GET['username'], \Adminer\get_password());
    }

    function login($login, $password) {
        return \Adminer\DRIVER === 'pgsql' && self::ok($login) ? true : 'Inloggen kan alleen vanuit DirectAdmin.';
    }

    // De login komt van de pagina in DirectAdmin en heeft dus geen token van
    // Adminer. Het wachtwoord is daar net gemaakt en geldt maar een paar uur.
    function verifyLoginToken() {
        return false;
    }

    function loginForm() {
        echo "<p>Open Adminer vanuit DirectAdmin: kies daar <b>PostgreSQL</b> en dan <b>Openen in Adminer</b>.</p>\n";
        return true;
    }

    function serverName($server) {
        return 'PostgreSQL';
    }

    // De database postgres is er alleen om de lijst op te halen.
    function databases($flush = true) {
        return array_values(array_diff(\Adminer\get_databases($flush), array('postgres')));
    }

    // Updates lopen via de plugin; de browser hoeft adminer.org niet te vragen.
    function verifyVersion() {
        return false;
    }
}

return array(new Login);
