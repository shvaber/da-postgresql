#!/bin/bash
# Bootst in een wegwerpcontainer een DirectAdmin-server na, met dingen die er al
# stonden vóór de plugin. Nooit op een echte server draaien.
set -u
[ -f /.dockerenv ] || { echo "alleen in een container"; exit 1; }
DA=/usr/local/directadmin
. /etc/os-release
case " ${ID} ${ID_LIKE:-} " in *debian*) FAM=debian;; *) FAM=rhel;; esac

mkdir -p $DA/{conf,plugins,scripts/custom/user_create_post} $DA/data/{admin,users} $DA/custombuild/custom/hooks/updates/post /var/log/directadmin /home/tmp $DA/custombuild/{tmp,cache}
getent passwd diradmin >/dev/null || useradd -r -s /sbin/nologin diradmin
printf 'servername=test.local\nssl=1\nbacktmp=1\nbackup_tmpdir=/home/tmp\n' > $DA/conf/directadmin.conf
chown diradmin: $DA/data/admin

# Bestaande spullen van de beheerder.
printf 'homedir=type=listbox&string=Schijf&default=/home' > $DA/data/admin/custom_package_items.conf   # zonder regeleinde
printf '#!/bin/bash\necho "eigen hook $username" >> /root/eigen-hooks.log\n' | tee $DA/scripts/custom/user_destroy_post.sh > $DA/scripts/custom/user_create_post/eigen.sh
chmod 755 $DA/scripts/custom/user_destroy_post.sh $DA/scripts/custom/user_create_post/eigen.sh
echo 'echo "eigen CustomBuild-hook"' > $DA/custombuild/custom/hooks/updates/post/eigen.sh
printf 'eigenapp=eigenapp' > $DA/custombuild/custom/webapps.list   # eigen webapp, zonder regeleinde
chmod 755 $DA/custombuild/custom/hooks/updates/post/eigen.sh

# Webapps zoals CustomBuild ze neerzet (phpMyAdmin, Roundcube).
getent passwd webapps >/dev/null || useradd -r -d /var/www/html -s /bin/false webapps
mkdir -p /var/www/html/eigenapp /var/www/tmp; chown webapps: /var/www/tmp; chmod 770 /var/www/tmp

# PHP zoals CustomBuild die neerzet.
if php -n -r 'exit(function_exists("json_decode") ? 0 : 1);'; then ln -sfn "$(command -v php)" /usr/local/bin/php
else # CustomBuild bouwt json vast in PHP, deze distributie niet
	printf '#!/bin/bash\n[ "$1" = -n ] && { shift; exec /usr/bin/php -n -d extension=json "$@"; }\nexec /usr/bin/php "$@"\n' > /usr/local/bin/php; chmod 755 /usr/local/bin/php
fi
# -m toont wat er "gebouwd" is; de rest doet de PHP van het systeem.
mkdir -p /usr/local/php83/bin
cat > /usr/local/php83/bin/php <<'PHP'
#!/bin/bash
[ "${1:-}" = -m ] && { echo Core; cat /root/php-modules 2>/dev/null; exit 0; }
exec /usr/bin/php "$@"
PHP
chmod 755 /usr/local/php83/bin/php
grep -qs '^php1_release=' $DA/custombuild/options.conf || printf 'php1_release=8.3\nphp1_mode=php-fpm\nphp2_release=no\n' >> $DA/custombuild/options.conf

# Het programma directadmin. "build" draait het echte CustomBuild-script als dat
# is meegegeven; alleen het compileren van PHP-extensies is nagebootst.
cat > $DA/directadmin <<'BIN'
#!/bin/bash
case ${1:-} in
	version) echo "Version: DirectAdmin v.1.717";;
	config-get) v=$(sed -n "s/^$2=//p" /usr/local/directadmin/conf/directadmin.conf); [ -z "$v" ] && [ "$2" = plugins_allowed_run_as ] && v=1; echo "$v";;
	# Het berichtensysteem: vastleggen wat DirectAdmin zou krijgen.
	taskq) [ ! -e /root/taskq-kapot ] || exit 1; echo "$*" >> /root/taskq.log;;
	build) shift
		case ${1:-} in
			php_pgsql|php_pdo_pgsql) echo "compileren nagebootst: $1"; echo "${1#php_}" >> /root/php-modules; exit 0;;
			# Zonder webserver in de container: alleen vastleggen wat CustomBuild zou lezen.
			rewrite_confs) echo "webserver nagebootst"; paste -sd'|' /usr/local/directadmin/custombuild/custom/webapps.list >> /root/rewrite_confs.log 2>/dev/null || echo leeg >> /root/rewrite_confs.log; exit 0;;
		esac
		. /etc/os-release
		export CB_OS_PRECISE_ID=$ID CB_OS_PRECISE_VERSION=${VERSION_ID%%.*} CB_OS_GENERIC_VERSION=${VERSION_ID%%.*}
		case " $ID ${ID_LIKE:-} " in *debian*) export CB_OS_GENERIC_ID=debian;; *) export CB_OS_GENERIC_ID=rhel;; esac
		exec bash /opt/cb/build.sh "$@";;
esac
BIN
chmod 755 $DA/directadmin; ln -sfn $DA/directadmin /usr/bin/da

if [ ! -f /opt/cb/build.sh ]; then
	# Zonder het echte script: alleen het hookmechanisme, één op één nagebouwd.
	mkdir -p /opt/cb
	cat > /opt/cb/build.sh <<'CB'
#!/bin/bash
WORKDIR=/usr/local/directadmin/custombuild
doHook() {
	[ -d "$WORKDIR/custom/hooks/$1/$2" ] || return 0
	find "$WORKDIR/custom/hooks/$1/$2" -type f -name '*.sh' | while read -r line; do echo "Executing '$line'..."; . "$line"; done
	local rc=$?
	[ $rc -eq 0 ] || { echo "Hook exited with error code: $rc. Exiting..."; exit $rc; }
}
doHook "$1" pre
case $1 in set|set_php|updates|show_updates) echo "ok: $*";; *) echo "Commands to install or update software components";; esac
doHook "$1" post
CB
fi

account() { # naam pakketwaarde
	id "$1" >/dev/null 2>&1 || useradd -m -s /bin/bash "$1"
	mkdir -p "$DA/data/users/$1"
	printf 'username=%s\ncreator=admin\nsuspended=no\n%s' "$1" "${2:+postgresql=$2
}" > "$DA/data/users/$1/user.conf"
	chown -R diradmin: "$DA/data/users/$1"; chmod 600 "$DA/data/users/$1/user.conf"
}
account jan 2; account janine ""; account piet 0; account admin unlimited

# Een PostgreSQL die er al stond, op de standaardpoort en met eigen data.
if [ "${EXISTING_PG:-yes}" = yes ]; then
	if [ $FAM = rhel ]; then
		dnf -y -q install postgresql-server >/dev/null 2>&1; postgresql-setup --initdb >/dev/null 2>&1; systemctl enable -q --now postgresql
	else
		rm -f /usr/sbin/policy-rc.d; apt-get -qq update; DEBIAN_FRONTEND=noninteractive apt-get -y -qq install postgresql curl ca-certificates >/dev/null 2>&1; systemctl start postgresql
	fi
	for _ in $(seq 60); do (cd / && runuser -u postgres -- psql -p 5432 -Atc 'select 1' >/dev/null 2>&1) && break; sleep 0.5; done
	(cd / && runuser -u postgres -- psql -p 5432 -qAtc 'create database bestaand' && runuser -u postgres -- psql -p 5432 -d bestaand -qAtc "create table t as select 'van de beheerder' as v")
fi
echo "simulatie klaar ($FAM)"
