#!/usr/bin/env bash
# Runs check.sh on every instance from `terraform output` (over SSM), then
# checks the AWS-side resources. Run from anywhere after `terraform apply` in
# tests/e2e. Needs: aws CLI v2, jq, terraform, and AWS credentials/region in
# the environment. Exits 1 if any check failed.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
results=${RESULTS_DIR:-$here/results}
ssm_wait_minutes=${SSM_WAIT_MINUTES:-10}
mkdir -p "$results"
rm -f "$results"/*.txt

tf_out() { terraform -chdir="$here" output -json "$1"; }
instances=$(tf_out instances)
ids=$(jq -r '.[]' <<<"$instances")
name_of() { jq -r --arg id "$1" 'to_entries[] | select(.value == $id) | .key' <<<"$instances"; }

online_ids() {
  # shellcheck disable=SC2016 # backticks are JMESPath literals, not shell
  aws ssm describe-instance-information \
    --filters "Key=InstanceIds,Values=$(paste -sd, - <<<"$ids")" \
    --query 'InstanceInformationList[?PingStatus==`Online`].InstanceId' --output text | tr '\t' '\n'
}

wait_online() { # wait_online <minutes>; returns the IDs still offline
  local deadline=$((SECONDS + $1 * 60)) offline
  while :; do
    offline=$(comm -23 <(sort <<<"$ids") <(online_ids | sort))
    if [ -z "$offline" ] || [ $SECONDS -ge $deadline ]; then
      echo "$offline"
      return
    fi
    sleep 15
  done
}

echo "Waiting up to ${ssm_wait_minutes}m for SSM on $(wc -l <<<"$ids" | tr -d ' ') instances..."
offline=$(wait_online "$ssm_wait_minutes")
if [ -n "$offline" ]; then
  # The SSM agent sometimes backs off for a long time if it starts before the
  # instance role is usable; a reboot restarts it.
  echo "Not registered with SSM, rebooting: $offline"
  # shellcheck disable=SC2086
  aws ec2 reboot-instances --instance-ids $offline
  sleep 60
  offline=$(wait_online 5)
fi

script=$(cat "$here/check.sh")
command="cat > /tmp/e2e-check.sh <<'E2E_CHECK_EOF'
$script
E2E_CHECK_EOF
bash /tmp/e2e-check.sh"
params=$(jq -n --arg c "$command" '{commands: [$c], executionTimeout: ["2400"]}')

run_one() { # run_one <instance-id>: writes results/<case>.txt
  local id=$1 name cid status out
  name=$(name_of "$id")
  out=$results/$name.txt
  cid=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript \
    --timeout-seconds 600 --parameters "$params" --query Command.CommandId --output text)
  while :; do
    status=$(aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" \
      --query Status --output text 2>/dev/null || echo Pending)
    case $status in Pending | InProgress | Delayed) sleep 10 ;; *) break ;; esac
  done
  {
    aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" \
      --query StandardOutputContent --output text
    echo "SSM_STATUS $status"
  } > "$out"
}

for id in $ids; do
  if grep -qx "$id" <<<"$offline"; then
    printf 'FAIL instance registers with SSM\nSSM_STATUS Offline\n' > "$results/$(name_of "$id").txt"
  else
    run_one "$id" &
  fi
done
wait

# AWS-side checks
aws_checks=$results/aws.txt
: > "$aws_checks"
for policy in $(tf_out dlm_policies | jq -r '.[]'); do
  state=$(aws dlm get-lifecycle-policy --policy-id "$policy" --query Policy.State --output text 2>/dev/null || echo missing)
  if [ "$state" = ENABLED ]; then echo "PASS DLM policy $policy is enabled"; else echo "FAIL DLM policy $policy is $state"; fi >> "$aws_checks"
done

# Report
failed=0
for f in "$results"/*.txt; do
  case=$(basename "$f" .txt)
  n_fail=$(grep -c '^FAIL' "$f" || true)
  n_pass=$(grep -c '^PASS' "$f" || true)
  status=$(awk '/^SSM_STATUS/{print $2}' "$f")
  if [ "$n_fail" -gt 0 ] || { [ -n "$status" ] && [ "$status" != Success ]; } || [ "$n_pass" -eq 0 ]; then
    failed=1
    echo "::group::❌ $case ($n_pass passed, $n_fail failed, ssm=${status:-n/a})"
    cat "$f"
    echo "::endgroup::"
  else
    echo "✅ $case ($n_pass checks passed)"
  fi
done
exit $failed
