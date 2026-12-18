# Kale servers met systemd en PHP, voor tests/start.sh.
ARG FROM
FROM ${FROM} AS rhel
RUN if grep -q 'VERSION_ID="8' /etc/os-release; then dnf -y -q module enable php:7.4; fi; \
    dnf -y -q --allowerasing install php-cli php-json curl tar gzip procps-ng findutils diffutils cronie util-linux iproute && dnf clean all
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]

FROM ${FROM} AS debian
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get -qq update && apt-get -y -qq install systemd systemd-sysv dbus php-cli curl ca-certificates procps iproute2 cron && \
    rm -f /usr/sbin/policy-rc.d
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
