<?php
// Beheerd door de DirectAdmin-plugin dapg; wordt bij elke update overschreven.
// Adminer zelf en de regels wie er in mag, staan buiten de webmap. Adminer zoekt
// adminer-plugins.php in de huidige map; zonder die regels start het niet.
if (!@chdir('/var/lib/dapg/adminer') || !is_file('adminer-plugins.php') || !is_file('adminer.php')) {
    header('HTTP/1.1 503 Service Unavailable');
    header('Content-Type: text/plain; charset=utf-8');
    exit("Adminer is nu niet beschikbaar. Neem contact op met de beheerder.\n");
}
require './adminer.php';
