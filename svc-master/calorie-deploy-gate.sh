#!/bin/bash
# /etc/ssh/calorie-deploy-gate.sh on the NAS (root:root, 755): ForceCommand for <NAS_ADMIN_USER>,
# set in /etc/ssh/sshd_config.d/A1-calorie-deploy.conf. GitHub's calorie deploy key may
# only run calorie-deploy. Every other login keeps UGOS's own forced command.
# Replace <DEPLOY_PUBLIC_KEY> with the key type and base64 blob, without the comment.
readonly DEPLOY_KEY='<DEPLOY_PUBLIC_KEY>'
if [[ -n ${SSH_USER_AUTH:-} && -r $SSH_USER_AUTH ]] && grep -qF "publickey $DEPLOY_KEY" "$SSH_USER_AUTH"; then
  export CALORIE_STACK=/volume1/docker/calorie CALORIE_STATE=/volume1/docker/calorie/deploy
  exec /home/<NAS_ADMIN_USER>/bin/calorie-deploy
fi
exec /etc/ssh/force_command.sh "$@"
