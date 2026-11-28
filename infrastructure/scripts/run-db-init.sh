#!/usr/bin/env bash
# Run the media-api-db-init ECS Fargate task once and report the result.
#
#   infrastructure/scripts/run-db-init.sh
#
# An explicit, one-off operational action (not part of terraform apply):
# creates/updates the DB roles, runs `media-api migrate up` and applies the
# grants. See docs/deployment/dev-database-init.md.
#
# - Reads cluster, task definition, network configuration, region and log
#   group from the dev Terraform outputs, all before launching (needs read
#   access to the Terraform state backend).
# - If the waiter fails and the task is not STOPPED, exits non-zero with a
#   warning not to rerun while it may still be running.
# - Credentials: an explicitly set AWS_PROFILE is kept. Otherwise, if
#   environment credentials are present (for example GitHub Actions OIDC via
#   aws-actions/configure-aws-credentials), they are used and no profile is
#   set. Only when neither exists does AWS_PROFILE default to "securemedia".
# - Launches exactly one task and never retries or launches a second one.
# - Prints only identifiers, statuses, exit codes and stop reasons: never
#   environment variables, secret values or credentials.
#
# Exit status: 0 all containers exited 0; 1 task failed or could not be
# verified; 2 missing tool or Terraform output (nothing was launched).

set -Eeuo pipefail

readonly STARTED_BY="db-init-manual"
readonly PLATFORM_VERSION="1.4.0"
readonly EXPECTED_CONTAINERS="create-roles migrate grant-privileges"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
TF_DIR="${REPO_ROOT}/infrastructure/terraform/environments/dev"

# Never force a profile over environment credentials: a profile that does not
# exist on the runner makes both the AWS CLI and the Terraform S3 backend fail.
if [[ -n "${AWS_PROFILE:-}" ]]; then
  CREDENTIAL_SOURCE="profile ${AWS_PROFILE}"
elif [[ -n "${AWS_ACCESS_KEY_ID:-}" || -n "${AWS_WEB_IDENTITY_TOKEN_FILE:-}" \
     || -n "${AWS_CONTAINER_CREDENTIALS_FULL_URI:-}" || -n "${AWS_CONTAINER_CREDENTIALS_RELATIVE_URI:-}" ]]; then
  CREDENTIAL_SOURCE="environment credentials"
else
  export AWS_PROFILE="securemedia"
  CREDENTIAL_SOURCE="profile securemedia (default)"
fi
export AWS_PAGER=""

die() { echo "ERROR: $*" >&2; exit "${2:-1}"; }

for tool in aws terraform python3; do
  command -v "$tool" >/dev/null 2>&1 || die "required command not found: ${tool}" 2
done
[[ -d "$TF_DIR" ]] || die "Terraform directory not found: ${TF_DIR}" 2

tf_output() {
  local value
  if ! value="$(terraform -chdir="$TF_DIR" output -raw "$1" 2>/dev/null)"; then
    die "cannot read Terraform output '$1' (run 'terraform init' in ${TF_DIR} and check state access)" 2
  fi
  [[ -n "$value" ]] || die "Terraform output '$1' is empty" 2
  printf '%s' "$value"
}

REGION="$(tf_output aws_region)"
CLUSTER="$(tf_output ecs_cluster_name)"
TASK_DEF="$(tf_output db_init_task_definition_arn)"
NETWORK="$(tf_output db_init_network_configuration)"
# Read now: no Terraform command runs after the task is launched.
LOG_GROUP="$(tf_output db_init_log_group_name)"

# Expected identities for the final check. The cluster ARN is derived from the
# (revision-qualified) task definition ARN's partition, region and account.
if [[ "$TASK_DEF" =~ ^arn:(aws[a-z-]*):ecs:([a-z0-9-]+):([0-9]{12}):task-definition/[A-Za-z0-9_-]+:[0-9]+$ ]]; then
  ARN_PARTITION="${BASH_REMATCH[1]}"
  ARN_REGION="${BASH_REMATCH[2]}"
  ARN_ACCOUNT="${BASH_REMATCH[3]}"
else
  die "Terraform output 'db_init_task_definition_arn' is not a revision-qualified ECS task definition ARN" 2
fi
[[ "$ARN_REGION" == "$REGION" ]] || die "task definition region (${ARN_REGION}) differs from aws_region (${REGION})" 2
if [[ "$CLUSTER" == arn:* ]]; then
  EXPECTED_CLUSTER_ARN="$CLUSTER"
else
  EXPECTED_CLUSTER_ARN="arn:${ARN_PARTITION}:ecs:${REGION}:${ARN_ACCOUNT}:cluster/${CLUSTER}"
fi

echo "Credentials:     ${CREDENTIAL_SOURCE}"
echo "Region:          ${REGION}"
echo "Cluster:         ${CLUSTER}"
echo "Task definition: ${TASK_DEF}"
echo "Launching one Fargate task (platform ${PLATFORM_VERSION}, started-by ${STARTED_BY})..."

# --- Launch exactly one task --------------------------------------------------

if ! RUN_JSON="$(aws ecs run-task \
    --region "$REGION" \
    --cluster "$CLUSTER" \
    --task-definition "$TASK_DEF" \
    --launch-type FARGATE \
    --platform-version "$PLATFORM_VERSION" \
    --count 1 \
    --started-by "$STARTED_BY" \
    --network-configuration "$NETWORK" \
    --output json)"; then
  echo "ERROR: aws ecs run-task failed (see the AWS CLI error above)." >&2
  echo "ERROR: launch outcome UNKNOWN: the request may have reached AWS and started a task before the response failed." >&2
  echo "ERROR: DO NOT rerun until the cluster has been inspected for a task with startedBy=${STARTED_BY}:" >&2
  echo "       aws ecs list-tasks --region ${REGION} --cluster ${CLUSTER} --started-by ${STARTED_BY} --desired-status RUNNING" >&2
  echo "       aws ecs list-tasks --region ${REGION} --cluster ${CLUSTER} --started-by ${STARTED_BY} --desired-status STOPPED" >&2
  exit 1
fi

# Prints the single task ARN, or diagnostics on stderr and exits non-zero.
if ! TASK_ARN="$(RUN_JSON="$RUN_JSON" python3 -I - <<'PY'
import json, os, sys

def unknown_outcome(problem, arns):
    """Malformed response: report any task ARNs found, warn, exit non-zero."""
    print(f"  RunTask response is malformed ({problem}): launch outcome UNKNOWN.", file=sys.stderr)
    for arn in arns:
        print(f"  returned task: {arn}", file=sys.stderr)
    extra = " and every returned task above has been inspected" if arns else ""
    print(f"  DO NOT rerun until the cluster has been inspected for a task with startedBy=db-init-manual{extra}.", file=sys.stderr)
    sys.exit(1)

def is_list_of_objects(value):
    return isinstance(value, list) and all(isinstance(item, dict) for item in value)

try:
    data = json.loads(os.environ["RUN_JSON"])
except ValueError:
    unknown_outcome("not valid JSON", [])
if not isinstance(data, dict):
    unknown_outcome("not a JSON object", [])

tasks = data.get("tasks")
failures = data.get("failures")
# Salvage every task ARN before any structural check, so none is discarded.
candidates = tasks if isinstance(tasks, list) else [tasks]
found_arns = [t["taskArn"] for t in candidates if isinstance(t, dict) and isinstance(t.get("taskArn"), str) and t["taskArn"]]
if not is_list_of_objects(tasks):
    unknown_outcome("'tasks' is missing or not a list of objects", found_arns)
if not is_list_of_objects(failures):
    unknown_outcome("'failures' is missing or not a list of objects", found_arns)

ok = not failures and len(tasks) == 1 and isinstance(tasks[0].get("taskArn"), str) and bool(tasks[0]["taskArn"])
if ok:
    print(tasks[0]["taskArn"])
    sys.exit(0)

# Unsuccessful: report everything, and never discard a returned task ARN.
for f in failures:
    print(f"  RunTask failure: arn={f.get('arn', '-')} reason={f.get('reason', '-')} detail={f.get('detail', '-')}", file=sys.stderr)
print(f"  RunTask returned {len(tasks)} task(s) and {len(failures)} failure(s); expected exactly 1 task and no failures", file=sys.stderr)
for t in tasks:
    print(f"  returned task: {t.get('taskArn') or '<no taskArn in response>'} (lastStatus: {t.get('lastStatus', '-')})", file=sys.stderr)
if tasks:
    print("  DO NOT rerun until every returned task above has been inspected (and stopped if still running).", file=sys.stderr)
sys.exit(1)
PY
)"; then
  die "RunTask did not start exactly one task cleanly (details above); not retrying"
fi

echo "Task ARN:        ${TASK_ARN}"
echo "Waiting for the task to stop (AWS CLI waiter)..."

# --- Wait and verify ----------------------------------------------------------

WAIT_FAILED=0
if ! aws ecs wait tasks-stopped --region "$REGION" --cluster "$CLUSTER" --tasks "$TASK_ARN"; then
  WAIT_FAILED=1
  echo "WARNING: waiter did not confirm STOPPED (timed out or failed); checking current status. Not retrying." >&2
fi

still_running_abort() { # $1: current status
  echo "ERROR: task has not stopped. Task: ${TASK_ARN} (lastStatus: $1)" >&2
  echo "ERROR: DO NOT rerun this script while this task may still be running." >&2
  echo "       Check it with: aws ecs describe-tasks --region ${REGION} --cluster ${CLUSTER} --tasks ${TASK_ARN}" >&2
  exit 1
}

if ! DESCRIBE_JSON="$(aws ecs describe-tasks --region "$REGION" --cluster "$CLUSTER" --tasks "$TASK_ARN" --output json)"; then
  [[ "$WAIT_FAILED" -eq 1 ]] && still_running_abort "unknown (describe-tasks failed)"
  die "aws ecs describe-tasks failed for ${TASK_ARN}"
fi

# After a waiter failure, continue only if the task really is STOPPED.
if [[ "$WAIT_FAILED" -eq 1 ]]; then
  CURRENT_STATUS="$(DESCRIBE_JSON="$DESCRIBE_JSON" python3 -I - <<'PY' || true
import json, os
tasks = json.loads(os.environ["DESCRIBE_JSON"]).get("tasks") or []
print(tasks[0].get("lastStatus", "unknown") if len(tasks) == 1 else "unknown")
PY
)"
  [[ "$CURRENT_STATUS" == "STOPPED" ]] || still_running_abort "${CURRENT_STATUS:-unknown}"
  echo "Task is STOPPED; continuing verification."
fi

set +e
DESCRIBE_JSON="$DESCRIBE_JSON" EXPECTED="$EXPECTED_CONTAINERS" \
  EXPECTED_CLUSTER_ARN="$EXPECTED_CLUSTER_ARN" EXPECTED_TASK_DEF_ARN="$TASK_DEF" \
  python3 -I - <<'PY'
import json, os, sys

def short(text, limit=300):
    text = " ".join(str(text).split())
    return text if len(text) <= limit else text[: limit - 3] + "..."

data = json.loads(os.environ["DESCRIBE_JSON"])
expected = os.environ["EXPECTED"].split()
ok = True

for f in data.get("failures") or []:
    print(f"  DescribeTasks failure: arn={f.get('arn', '-')} reason={f.get('reason', '-')}")
    ok = False
tasks = data.get("tasks") or []
if len(tasks) != 1:
    print(f"  DescribeTasks returned {len(tasks)} task(s); expected 1")
    sys.exit(1)

task = tasks[0]
status = task.get("lastStatus", "-")
print(f"  lastStatus:    {status}")
print(f"  stopCode:      {task.get('stopCode', '-')}")
print(f"  stoppedReason: {short(task.get('stoppedReason', '-'))}")
if status != "STOPPED":
    ok = False

# The described task must be the one launched from the expected task
# definition on the expected cluster (exact, revision-qualified ARNs).
for field, env_name in (("clusterArn", "EXPECTED_CLUSTER_ARN"), ("taskDefinitionArn", "EXPECTED_TASK_DEF_ARN")):
    expected_arn = os.environ[env_name]
    actual = task.get(field)
    if not isinstance(actual, str) or not actual:
        print(f"  {field}: MISSING (expected {expected_arn})")
        ok = False
    elif actual != expected_arn:
        print(f"  {field}: MISMATCH (got {actual}, expected {expected_arn})")
        ok = False
    else:
        print(f"  {field}: ok")

containers = {c.get("name"): c for c in task.get("containers") or []}
for name in expected:
    c = containers.get(name)
    if c is None:
        print(f"  {name:<17} MISSING from task")
        ok = False
        continue
    code = c.get("exitCode")
    line = f"  {name:<17} exitCode={'missing' if code is None else code}"
    if c.get("reason"):
        line += f" reason={short(c['reason'])}"
    print(line)
    if code != 0:
        ok = False
for name in sorted(set(containers) - set(expected)):
    print(f"  {name:<17} unexpected container")
    ok = False

sys.exit(0 if ok else 1)
PY
VERIFY_RC=$?
set -e

TASK_ID="${TASK_ARN##*/}"
echo "Logs: aws logs tail ${LOG_GROUP} --region ${REGION} --since 1h --log-stream-name-prefix db-init/  (task id ${TASK_ID})"

if [[ "$VERIFY_RC" -eq 0 ]]; then
  echo "SUCCESS: media-api-db-init completed; all containers exited 0. Task: ${TASK_ARN}"
  exit 0
fi
echo "FAILURE: media-api-db-init did not complete successfully. Task: ${TASK_ARN}" >&2
exit 1
