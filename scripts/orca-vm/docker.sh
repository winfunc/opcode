#!/usr/bin/env bash
set -euo pipefail

image="${OPCODE_ORCA_IMAGE:-opcode-orca:auth}"
identity_file="${OPCODE_ORCA_SSH_KEY:-$HOME/.ssh/id_ed25519}"
known_hosts="$HOME/.ssh/known_hosts"
project_root=/workspace/opcode
label=dev.opcode.orca.workspace

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

container_name() {
  local instance="$1" digest
  [[ -n "$instance" ]] || fail 'Missing Orca workspace instance ID.'
  digest="$(printf '%s' "$instance" | git hash-object --stdin)"
  printf 'opcode-orca-%s\n' "$digest"
}

container_port() {
  local address
  address="$(docker port "$1" 22/tcp)"
  printf '%s\n' "${address##*:}"
}

host_key() {
  docker exec "$1" awk '{print $1, $2}' /etc/ssh/ssh_host_ed25519_key.pub
}

remove_host() (
  temporary="$(mktemp "$known_hosts.orca.XXXXXX")"
  trap 'rm -f "$temporary" "$temporary.old"' EXIT
  cat "$known_hosts" > "$temporary"
  ssh-keygen -R "$1" -f "$temporary" >/dev/null
  mv "$temporary" "$known_hosts"
)

forget_host() {
  local endpoint="[127.0.0.1]:$1" key="$2" entries
  [[ -f "$known_hosts" ]] || return 0
  entries="$(ssh-keygen -F "$endpoint" -f "$known_hosts" 2>/dev/null | awk '!/^#/ {print $2, $3}')"
  if [[ "$entries" == "$key" ]]; then
    remove_host "$endpoint"
  fi
}

register_host() {
  local endpoint="[127.0.0.1]:$1" key="$2"
  [[ -s "$known_hosts" ]] || (umask 077; mkdir -p "$(dirname "$known_hosts")"; touch "$known_hosts")
  if ssh-keygen -F "$endpoint" -f "$known_hosts" >/dev/null; then
    remove_host "$endpoint"
  fi
  printf '%s %s\n' "$endpoint" "$key" >> "$known_hosts"
}

ready() {
  local container="$1" port="$2" key='' _attempt
  for _attempt in {1..30}; do
    if [[ -z "$key" ]] && key="$(host_key "$container" 2>/dev/null)" && [[ -n "$key" ]]; then
      register_host "$port" "$key"
    fi
    if [[ -n "$key" ]]; then
      if ssh -p "$port" -i "$identity_file" -o IdentitiesOnly=yes -o BatchMode=yes \
        -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=1 node@127.0.0.1 true; then
        return
      fi
    fi
    sleep 1
  done
  docker logs "$container" >&2
  fail 'Docker SSH did not become ready. Confirm the SSH identity is available to your SSH agent.'
}

github_url() {
  local url="$1"
  case "$url" in
    git@github.com:*) url="https://github.com/${url#git@github.com:}" ;;
    ssh://git@github.com/*) url="https://github.com/${url#ssh://git@github.com/}" ;;
  esac
  [[ "$url" =~ ^https://github\.com/[[:alnum:]_.-]+/[[:alnum:]_.-]+/?$ ]] ||
    fail 'The recipe requires a GitHub repository URL without embedded credentials.'
  printf '%s\n' "$url"
}

seed_git_credentials() {
  local container="$1" token
  token="$(GH_PROMPT_DISABLED=1 gh auth token --hostname github.com)" ||
    fail 'GitHub CLI authentication is required on the desktop. Sign in with gh auth login.'
  [[ -n "$token" ]] || fail 'GitHub CLI returned an empty token.'
  # Git's cache daemon keeps the token in memory for the lifetime of the container
  # or until the cache expires. Only the Docker exec stdin carries the token.
  printf 'protocol=https\nhost=github.com\nusername=x-access-token\npassword=%s\n\n' "$token" |
    docker exec -i -u node "$container" git credential-cache --timeout=604800 store
}

emit_result() {
  local container="$1" port="$2"
  jq -cn --arg container "$container" --arg root "$project_root" --arg key "$identity_file" \
    --argjson port "$port" '{
      schemaVersion: 1,
      connection: {
        type: "ssh", projectRoot: $root,
        target: {label: "Opcode Docker", host: "127.0.0.1", port: $port,
                 username: "node", identityFile: $key, identitiesOnly: true}
      },
      userData: {resourceId: $container}
    }'
}

create() {
  local instance="${ORCA_VM_INSTANCE_ID:-}" name container='' port='' repo push key='' setting value
  name="$(container_name "$instance")"
  [[ "$identity_file" == /* && -r "$identity_file" && -r "$identity_file.pub" ]] ||
    fail "Set OPCODE_ORCA_SSH_KEY to an absolute path to an existing SSH identity with its .pub file."
  repo="$(github_url "${ORCA_REPO_URL:-$(git remote get-url origin)}")"
  push="$(github_url "${OPCODE_ORCA_PUSH_URL:-$(git remote get-url --push origin)}")"
  docker image inspect "$image" >/dev/null 2>&1 ||
    fail "Missing authenticated image $image. Follow the Docker setup in README.md."

  # This function is the command's only entry point, so its locals remain in scope
  # if one of its commands fails and the EXIT trap cleans up.
  trap 'if [[ -n "$container" ]]; then
    key="$(host_key "$container" 2>/dev/null || true)"
    if [[ -n "$port" && -n "$key" ]]; then forget_host "$port" "$key" || true; fi
    docker rm -f "$container" >/dev/null || true
  fi' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  container="$(docker create --name "$name" --label "$label=$instance" \
    -p 127.0.0.1::22 -e "ORCA_SSH_PUBLIC_KEY=$(cat "$identity_file.pub")" "$image")"
  docker start "$container" >/dev/null
  port="$(container_port "$container")"
  ready "$container" "$port"
  docker exec -u node "$container" codex login status >/dev/null ||
    fail "Codex is signed out in $image. Refresh the authenticated image as described in README.md."
  docker exec -u node "$container" claude auth status >/dev/null ||
    fail "Claude Code is signed out in $image. Refresh the authenticated image as described in README.md."
  docker exec -u node "$container" git config --global credential.https://github.com.helper cache
  seed_git_credentials "$container"
  docker exec -u node -e GIT_TERMINAL_PROMPT=0 "$container" git clone "$repo" "$project_root" >&2
  docker exec -u node "$container" git -C "$project_root" remote set-url --push origin "$push"
  for setting in user.name user.email; do
    if value="$(git config --get "$setting")"; then
      docker exec -u node "$container" git config --global "$setting" "$value"
    fi
  done
  emit_result "$container" "$port"
  trap - EXIT INT TERM
}

lifecycle() {
  local action="$1" payload container instance existing port key
  payload="$(cat)"
  instance="$(jq -er '.instanceId' <<< "$payload")"
  container="$(container_name "$instance")"
  existing="$(docker container ls -aq --filter "name=^/$container$")"
  if [[ -z "$existing" ]]; then
    [[ "$action" == destroy ]] && return 0
    fail "Missing Docker container $container."
  fi
  [[ "$(docker inspect -f '{{index .Config.Labels "dev.opcode.orca.workspace"}}' "$container")" == "$instance" ]] ||
    fail "Docker container $container does not belong to this workspace."

  case "$action" in
    resume)
      docker start "$container" >/dev/null
      port="$(container_port "$container")"
      ready "$container" "$port"
      seed_git_credentials "$container"
      emit_result "$container" "$port"
      ;;
    suspend|destroy)
      if [[ "$(docker inspect -f '{{.State.Running}}' "$container")" == true ]]; then
        port="$(container_port "$container")"
        key="$(host_key "$container")"
        forget_host "$port" "$key"
      fi
      if [[ "$action" == suspend ]]; then
        docker stop "$container" >/dev/null
      else
        docker rm -f "$container" >/dev/null
      fi
      ;;
  esac
}

case "${1:-}" in
  create) create ;;
  suspend|resume|destroy) lifecycle "$1" ;;
  *) fail 'Expected create, suspend, resume, or destroy.' ;;
esac
