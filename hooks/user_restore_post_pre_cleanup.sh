#!/bin/bash
# DirectAdmin-hook van de plugin dapg. Eindigt altijd met 0: een storing hier mag
# DirectAdmin nooit tegenhouden. Uitkomst staat in /var/log/dapg/dapg.log.
dapg=/usr/local/directadmin/plugins/dapg/bin/dapg
[ -x "$dapg" ] && "$dapg" hook user_restore_post_pre_cleanup < /dev/null > /dev/null 2>&1
exit 0
