#!/bin/bash
# Start een schone testserver: tests/start.sh <systeem>, zie tests/Dockerfile
set -eu
cd "$(dirname "$0")/.."
name=dapg-$1
case $1 in
	alma8)    from=almalinux/8-init; os=rhel;;   alma9)    from=almalinux/9-init; os=rhel;;
	alma10)   from=almalinux/10-init; os=rhel;;  debian12) from=debian:12; os=debian;;
	debian13) from=debian:13; os=debian;;        ubuntu22) from=ubuntu:22.04; os=debian;;
	ubuntu24) from=ubuntu:24.04; os=debian;;     *) echo "onbekend systeem: $1"; exit 64;;
esac
docker build -q --build-arg "FROM=$from" --target "$os" -t "dapg-test-$1" - < tests/Dockerfile >/dev/null
docker rm -f "$name" >/dev/null 2>&1 || :
docker run -d --name "$name" --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw "dapg-test-$1" >/dev/null
until docker exec "$name" systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded'; do sleep 0.3; done
if [ -n "${CB_REAL:-}" ]; then
	docker exec "$name" mkdir -p /opt/cb /usr/local/directadmin/custombuild
	docker cp -q "$CB_REAL/build.sh" "$name:/opt/cb/build.sh"
	docker cp -q "$CB_REAL/x/custombuild/." "$name:/usr/local/directadmin/custombuild/"
fi
docker cp -q tests/sim.sh "$name:/root/sim.sh"
docker exec -e EXISTING_PG="${EXISTING_PG:-yes}" "$name" bash /root/sim.sh
# Het echte pakket, uitgepakt alsof de bestanden van een gewone gebruiker zijn.
docker cp -q "dist/dapg-$(sed -n 's/^version=//p' plugin.conf).tar.gz" "$name:/root/dapg.tar.gz"
docker exec "$name" sh -c 'mkdir -p /usr/local/directadmin/plugins/dapg && tar xzf /root/dapg.tar.gz -C /usr/local/directadmin/plugins/dapg && chown -R jan: /usr/local/directadmin/plugins/dapg'
