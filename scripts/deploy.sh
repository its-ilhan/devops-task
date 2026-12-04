#!/usr/bin/env bash
# Deploys NEW_IMAGE to the EC2 instance through AWS SSM (no SSH keys needed).
# On the instance, /usr/local/bin/deploy-app pulls the image, restarts the
# container, smoke-tests /health and rolls back to the previous image if the
# smoke test fails.
#
# Required env: INSTANCE_ID, NEW_IMAGE
# The image is pulled anonymously, so the GHCR package must be public.
set -euo pipefail

: "${INSTANCE_ID:?INSTANCE_ID is required}" "${NEW_IMAGE:?NEW_IMAGE is required}"

echo "Deploying ${NEW_IMAGE} to ${INSTANCE_ID}"

command_id=$(aws ssm send-command \
  --instance-ids "$INSTANCE_ID" \
  --document-name "AWS-RunShellScript" \
  --comment "deploy ${NEW_IMAGE}" \
  --parameters "commands=[\"/usr/local/bin/deploy-app ${NEW_IMAGE}\"]" \
  --query 'Command.CommandId' --output text)

# "aws ssm wait" returns non-zero if the command ends in a Failed state
status=Success
aws ssm wait command-executed --command-id "$command_id" --instance-id "$INSTANCE_ID" || status=Failed

aws ssm get-command-invocation --command-id "$command_id" --instance-id "$INSTANCE_ID" \
  --query '{Status:Status,Output:StandardOutputContent,Errors:StandardErrorContent}' --output text

if [[ "$status" != "Success" ]]; then
  echo "Deploy failed (the instance rolled back to the previous image)." >&2
  exit 1
fi
echo "Deploy succeeded."
