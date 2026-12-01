#!/bin/bash

set -euxo pipefail

echo "STEP 1 - before repo"
apt-add-repository ppa:ansible/ansible
apt-get update -yqq
apt-get install -yqq ansible git snapd jq

echo "STEP 2 - clone repo"
cd /root
git clone --depth 1 -b "${ansible_repo_ref}" https://github.com/tokarev-artem/auto-ec2-setup.git
cd auto-ec2-setup/ansible/

# Vars are kept outside /tmp so the playbook can be re-run after a reboot.
echo "STEP 3 - write playbook vars"
install -d -m 0700 /root/auto-ec2-setup-vars
printf '%s\n' '${mysql_databases}' > /root/auto-ec2-setup-vars/mysql_vars.json

cat > /root/auto-ec2-setup-vars/extra_vars.json << 'EOF'
${extra_vars_json}
EOF

echo "STEP 4 - run ansible playbook"
ansible-playbook setup.yml \
  --extra-vars "@/root/auto-ec2-setup-vars/extra_vars.json" \
  --extra-vars "@/root/auto-ec2-setup-vars/mysql_vars.json" \
  -v