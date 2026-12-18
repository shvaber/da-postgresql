#!/bin/bash
# Telt PostgreSQL mee in het schijfgebruik. DirectAdmin roept dit alleen aan als
# count_other_disk_usage=1 in directadmin.conf staat; de plugin zet dat niet zelf.
dapg=/usr/local/directadmin/plugins/dapg/bin/dapg
if [ -x "$dapg" ]; then "$dapg" disk-usage "${username:-}" < /dev/null 2> /dev/null; else echo "other_quota=0"; fi
exit 0
