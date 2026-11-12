# shellcheck shell=bash
# Elapsed time and progress for amonsul up/down, sourced by scripts/platform.sh and the scripts it runs.
#   progress_start NAME  start the clock; the terminal title then shows the run, the current step and
#                        both elapsed times, updated every second (only when there is a terminal)
#   progress_step NAME   the step header, with the time of day and the total so far
#   progress_detail TXT  what the current step is waiting for (shown in the title)
#   progress_note TXT    an indented status line with the step and total times (also in the logs)
# The clock and the current step are shared through the environment, so bootstrap-cluster.sh and
# configure-jenkins-runtime.sh report against the run's clock; run on their own, they start their own.

: "${AMONSUL_RUN_NAME:=$(basename "$0")}"
: "${AMONSUL_RUN_START:=${EPOCHSECONDS:-$(date +%s)}}"
: "${AMONSUL_STEP_FILE:=}"

_progress_now() { echo "${EPOCHSECONDS:-$(date +%s)}"; }

# Seconds as m:ss, or h:mm:ss from an hour on.
progress_fmt() {
  local s=$1
  if (( s >= 3600 )); then
    printf '%d:%02d:%02d' $((s / 3600)) $((s % 3600 / 60)) $((s % 60))
  else
    printf '%d:%02d' $((s / 60)) $((s % 60))
  fi
}

# The step name, its start and the detail, from the step file (or the run itself).
_progress_read_step() {
  _progress_step_name=""
  _progress_step_start=$AMONSUL_RUN_START
  _progress_step_detail=""
  [[ -n $AMONSUL_STEP_FILE && -r $AMONSUL_STEP_FILE ]] || return 0
  IFS='|' read -r _progress_step_name _progress_step_start _progress_step_detail <"$AMONSUL_STEP_FILE" || true
  [[ $_progress_step_start =~ ^[0-9]+$ ]] || _progress_step_start=$AMONSUL_RUN_START
}

_progress_title() {
  { printf '\033]0;%s\007' "$1" >/dev/tty; } 2>/dev/null || true
}

_progress_ticker() {
  local parent=$1 now line
  # No terminal (CI, nohup, a pipe without a tty): nothing to show.
  { : >/dev/tty; } 2>/dev/null || return 0
  while kill -0 "$parent" 2>/dev/null; do
    now=$(_progress_now)
    _progress_read_step
    line="$AMONSUL_RUN_NAME · ${_progress_step_name:-starting}"
    [[ -n $_progress_step_detail ]] && line+=" › $_progress_step_detail"
    line+=" · step $(progress_fmt $((now - _progress_step_start))) · total $(progress_fmt $((now - AMONSUL_RUN_START)))"
    _progress_title "$line"
    sleep 1
  done
}

progress_start() {
  AMONSUL_RUN_NAME=$1
  AMONSUL_RUN_START=$(_progress_now)
  AMONSUL_STEP_FILE=$(mktemp)
  export AMONSUL_RUN_NAME AMONSUL_RUN_START AMONSUL_STEP_FILE
  printf 'starting|%s|\n' "$AMONSUL_RUN_START" >"$AMONSUL_STEP_FILE"
  echo "$AMONSUL_RUN_NAME started at $(date +%H:%M:%S)"
  _progress_ticker $$ &
  _progress_ticker_pid=$!
  trap '_progress_finish $?' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

_progress_finish() {
  local status=$1 total message
  [[ -n ${_progress_ticker_pid:-} ]] && { kill "$_progress_ticker_pid" 2>/dev/null || true; }
  total=$(progress_fmt $(($(_progress_now) - AMONSUL_RUN_START)))
  if [[ $status == 0 ]]; then
    message="$AMONSUL_RUN_NAME finished in $total"
  else
    message="$AMONSUL_RUN_NAME failed after $total (exit $status)"
  fi
  printf '\n%s (%s)\n' "$message" "$(date +%H:%M:%S)"
  _progress_title "$message"
  rm -f "$AMONSUL_STEP_FILE"
}

progress_step() {
  local now
  now=$(_progress_now)
  [[ -n $AMONSUL_STEP_FILE ]] && printf '%s|%s|\n' "$*" "$now" >"$AMONSUL_STEP_FILE"
  printf '\n==> %s   (%s, total %s)\n' "$*" "$(date +%H:%M:%S)" "$(progress_fmt $((now - AMONSUL_RUN_START)))"
}

progress_detail() {
  [[ -n $AMONSUL_STEP_FILE && -w $AMONSUL_STEP_FILE ]] || return 0
  _progress_read_step
  printf '%s|%s|%s\n' "$_progress_step_name" "$_progress_step_start" "$*" >"$AMONSUL_STEP_FILE"
}

progress_note() {
  local now
  now=$(_progress_now)
  _progress_read_step
  printf '    ... %s   (step %s, total %s)\n' "$*" \
    "$(progress_fmt $((now - _progress_step_start)))" "$(progress_fmt $((now - AMONSUL_RUN_START)))"
}

# One line on Argo CD: how many Applications are Synced and Healthy, what root waits for, and the
# first few that are not Healthy yet. kubectl errors are shown, not hidden.
progress_argocd_summary() {
  local out rc=0
  out=$(kubectl get applications -n argocd -o json 2>&1) || rc=$?
  if (( rc != 0 )); then
    printf 'Argo CD: %s' "$(tail -1 <<<"$out" | cut -c1-160)"
    return 0
  fi
  jq -r '
    (.items | length) as $total
    | ([.items[] | select(.status.sync.status == "Synced" and .status.health.status == "Healthy")] | length) as $ok
    | (([.items[] | select(.metadata.name == "root")][0].status.operationState.message // "")
       | sub("waiting for healthy state of argoproj.io/Application/"; "waiting for ")) as $root
    | ([.items[] | select(.metadata.name != "root" and .status.health.status != "Healthy")
        | "\(.metadata.name)=\(.status.health.status // "Unknown")"] | .[:4] | join(", ")) as $pending
    | "Argo CD \($ok)/\($total) Synced and Healthy"
      + (if $root != "" then "; root: \($root)" else "" end)
      + (if $pending != "" then "; not yet: \($pending)" else "" end)
  ' <<<"$out" 2>/dev/null || printf 'Argo CD: unreadable status'
}
