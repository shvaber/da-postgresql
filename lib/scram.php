<?php
// Leest een wachtwoord van stdin en geeft de SCRAM-controlewaarde terug.
// Zo komt het wachtwoord zelf nooit in een SQL-opdracht of serverlog terecht.
$pw = rtrim((string)stream_get_contents(STDIN), "\r\n");
if (!preg_match('/^[\x21-\x7e]{12,128}$/D', $pw)) {
    fwrite(STDERR, "FOUT: gebruik 12 tot 128 gewone tekens, zonder spaties\n");
    exit(1);
}
$salt = random_bytes(16);
$iter = 4096;
$salted = hash_pbkdf2('sha256', $pw, $salt, $iter, 0, true);
$stored = hash('sha256', hash_hmac('sha256', 'Client Key', $salted, true), true);
$server = hash_hmac('sha256', 'Server Key', $salted, true);
printf("SCRAM-SHA-256$%d:%s$%s:%s\n", $iter, base64_encode($salt), base64_encode($stored), base64_encode($server));
