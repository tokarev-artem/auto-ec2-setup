#!/usr/bin/env bash
# Runs ON a test instance (as root, sent by run.sh over SSM).
# Works out what to expect from the playbook vars cloud-init saved, checks it,
# and prints one PASS/FAIL line per check. Exits 1 if anything failed.
set -uo pipefail
export HOME=/root

fails=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; fails=$((fails + 1)); }
check() { # check "<description>" <command...>
  local desc=$1
  shift
  if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}

cloud-init status --wait >/dev/null 2>&1
log=/var/log/cloud-init-output.log
vars_dir=/root/auto-ec2-setup-vars
vars=$vars_dir/extra_vars.json

if [ ! -f "$vars" ]; then
  fail "playbook vars saved in $vars_dir"
  tail -n 40 "$log"
  exit 1
fi

v() { jq -r "$1" "$vars"; }
framework=$(v .web_framework)
php=$(v .php_version)
mysql=$(v .install_mysql)
port=$(v .upstream_port)
node=$(v .nodejs_version)
domain=$(v .domain_name)
s3_bucket=$(v '.backup_s3_bucket // empty')
s3_prefix=$(v '.backup_s3_prefix // empty')
s3_region=$(v '.backup_s3_region // empty')
volume_id=$(v '.backup_volume_id // empty')
files_backup=$(v '.files_backup_enabled // false')
files_retain=$(v '.files_backup_retain_days // empty')
# shellcheck source=/dev/null
. /etc/os-release
echo "INFO framework=$framework php=$php mysql=$mysql port=$port node=$node ubuntu=$VERSION_ID arch=$(uname -m) s3=${s3_bucket:-none}"

# --- first boot -------------------------------------------------------------
check "cloud-init finished without errors" test "$(cloud-init status | awk '/^status:/{print $2}')" = "done"
check "playbook finished with failed=0" grep -qE 'failed=0 ' <(grep -A1 'PLAY RECAP' "$log" | tail -n1)

# --- web server -------------------------------------------------------------
web_root=/var/www/vhosts/$domain
http_get() { curl -fsS --max-time 10 -H "Host: $domain" "http://127.0.0.1$1"; }

check "nginx is active" systemctl is-active -q nginx
check "nginx is enabled" systemctl is-enabled -q nginx
check "apache2 is not installed" bash -c '! dpkg -s apache2'
check "certbot is installed" snap list certbot

case $framework in
  php)
    check "php$php-fpm is active" systemctl is-active -q "php$php-fpm"
    echo '<?php echo "php-ok ".PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' > "$web_root/e2e-probe.php"
    check "nginx runs PHP $php" grep -qx "php-ok $php" <(http_get /e2e-probe.php)
    rm -f "$web_root/e2e-probe.php"
    ;;
  nodejs)
    check "nodejs service is active" systemctl is-active -q nodejs
    check "node app listens on 127.0.0.1:$port" grep -q "127.0.0.1:$port " <(ss -ltnH)
    check "nginx proxies to the node app" grep -q "Hello World from Node.js" <(http_get /)
    check "node is v$node" grep -q "^v$node\." <(sudo -u nodeapp bash -c 'source ~/.nvm/nvm.sh && node -v')
    ;;
  static)
    echo static-ok > "$web_root/e2e-probe.html"
    check "nginx serves static files" grep -qx static-ok <(http_get /e2e-probe.html)
    rm -f "$web_root/e2e-probe.html"
    ;;
esac

# --- MySQL ------------------------------------------------------------------
if [ "$mysql" = true ]; then
  check "mysql is active" systemctl is-active -q mysql
  check "root can log in via /root/.my.cnf" mysql -N -e 'select 1'

  group=www-data
  [ "$framework" = nodejs ] && group=nodeapp
  while read -r db user; do
    env=/var/www/credentials/$db.env
    check "credentials file $env is root:$group 0640" test "$(stat -c '%U:%G %a' "$env")" = "root:$group 640"
    # --no-defaults: otherwise root's password from /root/.my.cnf overrides MYSQL_PWD
    check "$user can log in to $db" bash -c ". '$env' && MYSQL_PWD=\"\$DB_PASSWORD\" mysql --no-defaults -u \"\$DB_USER\" -N -e 'select 1' \"\$DB_NAME\""
  done < <(jq -r '.mysql_databases[] | "\(.name) \(.user)"' "$vars_dir/mysql_vars.json")

  check "backup wrapper runs" /root/bin/mysql-backup.sh
  for f in /Backups/mysql/127.0.0.1/*/*.latest.sql.bz2; do
    check "backup $(basename "$f") is a valid, non-empty bzip2 file" bash -c "test -s '$f' && bunzip2 -t '$f'"
  done
  if [ -n "$s3_bucket" ]; then
    check "MySQL backups uploaded to s3://$s3_bucket/$s3_prefix/mysql/" \
      grep -q 'latest.sql.bz2' <(/usr/local/bin/aws s3 ls "s3://$s3_bucket/$s3_prefix/mysql/" --recursive --region "$s3_region")
  fi
fi

# --- backup volume ----------------------------------------------------------
if [ -n "$volume_id" ]; then
  check "backup volume is mounted at /Backups" mountpoint -q /Backups
  check "/Backups is a different filesystem from /" test "$(stat -c %d /Backups)" != "$(stat -c %d /)"
  check "the volume mounted is $volume_id" test "$(lsblk -dno SERIAL "$(findmnt -n -o SOURCE /Backups)")" = "${volume_id//-/}"
  check "fstab entry is nofail" grep -E '/Backups .*nofail' /etc/fstab
  check "/Backups is root-only (0750)" test "$(stat -c '%U:%G %a' /Backups)" = "root:root 750"
fi

# --- file backups -----------------------------------------------------------
if [ "$files_backup" = true ]; then
  dest=/Backups/files/$domain
  echo "file-backup-probe" > "$web_root/e2e-files-probe.txt"
  echo "excluded" > "$web_root/e2e-files.skip"
  old=$dest/files-2000-01-01.tar.gz
  mkdir -p "$dest" && touch -d '30 days ago' "$old" 2>/dev/null

  check "files backup script runs" /root/bin/files-backup.sh
  archive=$dest/files-$(date -u +%F).tar.gz
  check "archive $(basename "$archive") is a valid gzip file" bash -c "test -s '$archive' && gzip -t '$archive'"
  check "archive contains the web root" grep -q "e2e-files-probe.txt" <(tar tzf "$archive")
  if grep -q '\*\.skip' /root/bin/files-backup.sh; then
    check "archive honours the exclude patterns" bash -c "! tar tzf '$archive' | grep -q 'e2e-files.skip'"
  fi
  check "archive can be restored to the original content" test "$(tar xzOf "$archive" "var/www/vhosts/$domain/e2e-files-probe.txt")" = "file-backup-probe"
  check "archives older than $files_retain day(s) are deleted" test ! -e "$old"
  check "file archives are root-only (0700 dir)" test "$(stat -c '%a' "$dest")" = "700"
  check "cron job for the file backup exists" grep -q files-backup.sh /var/spool/cron/crontabs/root

  if [ -n "$s3_bucket" ]; then
    s3_files="s3://$s3_bucket/$s3_prefix/files/"
    s3ls() { /usr/local/bin/aws s3 ls "$s3_files" --region "$s3_region"; }
    check "file archive uploaded to $s3_files" grep -q "files-$(date -u +%F).tar.gz" <(s3ls)
    # Run a copy of the script that treats everything as expired: proves the
    # instance may list and delete under files/ and that expiry works.
    sed -E "s/date -u -d '[0-9]+ days ago'/date -u -d 'tomorrow'/" /root/bin/files-backup.sh > /tmp/e2e-expire.sh
    bash /tmp/e2e-expire.sh >/tmp/e2e-expire.log 2>&1
    check "expired file archives are removed from S3" bash -c "! grep -q 'tar.gz' <(/usr/local/bin/aws s3 ls '$s3_files' --region '$s3_region')"
    rm -f /tmp/e2e-expire.sh
    check "files backup run restores the S3 copy" bash -c "/root/bin/files-backup.sh >/dev/null 2>&1 && /usr/local/bin/aws s3 ls '$s3_files' --region '$s3_region' | grep -q tar.gz"
  fi
  rm -f "$web_root/e2e-files-probe.txt" "$web_root/e2e-files.skip"
fi

# --- re-running the playbook ------------------------------------------------
snapshot() {
  md5sum /etc/nginx/conf.d/*.conf /etc/systemd/system/nodejs.service \
    /root/.my.cnf /var/www/credentials/*.env /root/bin/*.sh /etc/fstab 2>/dev/null
}
before=$(snapshot)
(
  cd /root/auto-ec2-setup/ansible &&
    ansible-playbook setup.yml -e "@$vars_dir/extra_vars.json" -e "@$vars_dir/mysql_vars.json" > /tmp/e2e-rerun.log 2>&1
)
rerun=$?
check "playbook re-run succeeds" test "$rerun" -eq 0
check "re-run keeps configs and passwords unchanged" test "$before" = "$(snapshot)"

if [ "$fails" -gt 0 ]; then
  echo "----- tail of $log"
  tail -n 30 "$log"
  if [ "$rerun" -ne 0 ]; then
    echo "----- tail of re-run log"
    tail -n 30 /tmp/e2e-rerun.log
  fi
  exit 1
fi
