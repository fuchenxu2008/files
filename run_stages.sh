#!/usr/bin/env bash
# Run from the FedDetect directory that contains the scripts used by your image.
set -euo pipefail

usage() {
  echo 'Usage: bash run_stages.sh [all|local|mpc|threshold|fusion] [main_graph.sh options]'
}

stage=all
case "${1:-}" in
  all|local|mpc|threshold|fusion) stage=$1; shift ;;
  -h|--help) usage; exit 0 ;;
  -*) ;; # Pass original main_graph.sh options through.
  "") ;;
  *) usage >&2; exit 2 ;;
esac

if [[ ! -r main_graph.sh || ! -r main_graph.py ]]; then
  echo 'Run this in the FedDetect directory containing main_graph.sh and main_graph.py.' >&2
  exit 2
fi

# Add a logging call at the four entry points shared by both upstream launchers.
# Keep their original arguments, GPU settings, option parser and MPC here-document.
launcher=$(mktemp)
trap 'rm -f "$launcher"' EXIT
awk '
  /^python main_graph[.]py / {
    ++graph
    print "run_stage " (graph == 1 ? "local" : "fusion") " " $0
    next
  }
  /^cd aby3$/ { ++enter; print "if [[ $stage == all || $stage == mpc || $stage == threshold ]]; then"; print; next }
  /^\.\/Eval\/test_lr[.]sh$/ { ++mpc; print "run_stage mpc " $0; next }
  /^python3 - "\$MPC_LOGIT_THRESHOLD"/ { ++threshold; print "run_stage threshold " $0; next }
  /^cd \.\.$/ { ++leave; print; print "fi"; next }
  { print }
  END { if (graph != 2 || enter != 1 || mpc != 1 || threshold != 1 || leave != 1) exit 1 }
' main_graph.sh > "$launcher" || {
  echo 'The local main_graph.sh does not match the published four-stage layout. Check it before running.' >&2
  exit 2
}
bash -n "$launcher"

mkdir -p logs
log_dir=$(mktemp -d "$PWD/logs/$(date +%Y%m%d_%H%M%S)_${stage}_XXXXXX")
echo "Logs: $log_dir"
digest=$(sha256sum main_graph.py)
case "${digest%% *}" in
  228f27c1c573412cc88c888d57c58e97ba2ba32305f7368b8ffb3b327743871a) version='2ca6b23 / 7260d98 (3-class graph)' ;;
  9d879d54882124208724ccffbc756ae13359d1d93d729b2234b4d906074ef1ad) version='6351866 / 0e93efe (binary graph)' ;;
  1d375ea62696044e3738b65e79d15948ff17d1ac9e43c19987b5255f05c7e3cd) version='ecc78ff (3-class graph by default)' ;;
  061058a7fb600e445b34c365eafe07fdd787be40020a4351e2eb5e369268d3d0) version='41f88e1 (3-column prefix by default)' ;;
  18411bc3e34ed7e633b4a5ee9ff5a5838790eff9bd5496680668dbb56d4aef4f) version='0939db1 / a61fe30 (8-column prefix by default)' ;;
  *) version='custom or unrecognized' ;;
esac
echo "main_graph.py: $version" | tee "$log_dir/run.info"
{
  printf 'cwd=%s\nstage=%s\n' "$PWD" "$stage"
  printf 'command: bash run_stages.sh %q' "$stage"
  for arg in "$@"; do printf ' %q' "$arg"; done
  printf '\n'
  sha256sum main_graph.sh main_graph.py
} >> "$log_dir/run.info"
export PYTHONUNBUFFERED=1

run_stage() {
  local name=$1 file start status
  shift
  [[ $stage == all || $stage == "$name" ]] || return 0
  case "$name" in
    local)     file=01_local.log; set -- "$@" --evaluate True ;;
    mpc)       file=02_mpc.log ;;
    threshold) file=03_threshold.log ;;
    fusion)    file=04_fusion_test.log ;;
  esac
  file="$log_dir/$file"
  start=$SECONDS
  printf '[%s] start %s\n' "$(date -Is)" "$name" | tee "$file"
  if "$@" 2>&1 | tee -a "$file"; then status=0; else status=$?; fi
  printf '[%s] end %s, exit=%s, elapsed=%ss\n' "$(date -Is)" "$name" "$status" "$((SECONDS - start))" | tee -a "$file"

  if [[ $name == local ]]; then
    # Keep the complete local log. Create metric extracts only for observed lines.
    awk -v dir="$log_dir" '
      /^Epoch .*Train_Loss|^train (Precision|Recall)/ { print > (dir "/01_train.log") }
      /^Epoch .*Val_Loss|^val (Precision|Recall)|^Selected local threshold/ { print > (dir "/01_val.log") }
      /^test_Loss|^test (Precision|Recall)|^prefix local predictor:/ { print > (dir "/01_local_test.log") }
    ' "$file"
  fi
  return "$status"
}

source "$launcher" "$@"
