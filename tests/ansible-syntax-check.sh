#!/usr/bin/env bash
# Syntax-check every task file in the web role.
#
# `ansible-playbook setup.yml --syntax-check` skips files loaded with
# include_tasks (they are resolved at runtime), so a typo such as an unknown
# module name in mysql.yml would pass. Importing each file statically makes
# Ansible resolve every module and keyword.
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
role="$repo_root/ansible/web"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

status=0
for tasks in "$role"/tasks/*.yml; do
  cat > "$tmp/check.yml" <<PLAY
- hosts: localhost
  gather_facts: false
  handlers:
    - ansible.builtin.import_tasks: $role/handlers/main.yml
  tasks:
    - ansible.builtin.import_tasks: $tasks
PLAY
  if out=$(ANSIBLE_LOCALHOST_WARNING=false ansible-playbook "$tmp/check.yml" --syntax-check 2>&1); then
    echo "ok    ${tasks#"$repo_root"/}"
  else
    echo "FAIL  ${tasks#"$repo_root"/}"
    echo "$out" | grep -v '^\[WARNING\]' | sed 's/^/      /'
    status=1
  fi
done
exit $status
