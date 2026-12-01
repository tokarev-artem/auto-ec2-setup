#!/bin/bash

set -euxo pipefail

# Package mirrors and GitHub occasionally fail for a moment (e.g. HTTP 503);
# without retries a single hiccup leaves the instance unconfigured.
retry() {
  for attempt in 1 2 3 4 5; do
    "$@" && return 0
    echo "Attempt $attempt failed: $*" >&2
    sleep $((attempt * 10))
  done
  return 1
}
# Also applies to the apt tasks in the Ansible playbook.
echo 'Acquire::Retries "5";' > /etc/apt/apt.conf.d/80-retries

echo "STEP 1 - before repo"
retry apt-add-repository -y ppa:ansible/ansible
retry apt-get update -yqq
retry apt-get install -yqq ansible git snapd jq

echo "STEP 2 - clone repo"
cd /root
retry git clone --depth 1 -b "${ansible_repo_ref}" https://github.com/tokarev-artem/auto-ec2-setup.git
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