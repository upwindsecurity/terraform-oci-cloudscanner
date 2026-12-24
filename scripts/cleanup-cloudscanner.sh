#!/usr/bin/env bash
#
# Removes an abandoned Upwind CloudScanner deployment from an OCI tenancy when
# `terraform destroy` is not available.
#
# Nothing is deleted unless --execute is given AND the scanner ID is typed back
# at the prompt. Resources are selected by the tags Upwind puts on them
# (UpwindComponent=CloudScanner and UpwindScannerId=<scanner id>), never by a
# loose name match. A network that Upwind did not create is never touched.
#
# Requires: oci CLI (authenticated) and jq. OCI Cloud Shell has both.

set -euo pipefail

export PYTHONWARNINGS="${PYTHONWARNINGS:-ignore}" # keeps Python notices out of the CLI output

POLL_SECONDS="${POLL_SECONDS:-15}"
MAX_WAIT_SECONDS="${MAX_WAIT_SECONDS:-1800}"
DELETE_ATTEMPTS="${DELETE_ATTEMPTS:-20}"

SCANNER_ID=""
COMPARTMENT_ID=""
REGION=""
TENANCY_ID="${OCI_TENANCY:-}"
PROFILE=""
EXECUTE=false
DISCOVER=false
FAILURES=0

usage() {
  cat <<'EOF'
Usage:
  1. Find the scanners in your tenancy (read-only):
       cleanup-cloudscanner.sh --discover [--region REGION | --tenancy-id OCID]

  2. Show what would be deleted for one scanner (read-only, the default):
       cleanup-cloudscanner.sh --scanner-id ID --compartment-id OCID --region REGION

  3. Delete it, after typing the scanner ID to confirm:
       cleanup-cloudscanner.sh --scanner-id ID --compartment-id OCID --region REGION --execute

Options:
  --discover             List scanner IDs with their compartment and region. Checks
                         every subscribed region when the tenancy OCID is known
                         (automatic in Cloud Shell), unless --region is given.
  --scanner-id ID        Scanner ID, for example ucsc-1a2b3c4d5e6f7a8b
  --compartment-id OCID  Compartment the scanner was deployed into
  --region REGION        Region the scanner was deployed into
  --tenancy-id OCID      Tenancy OCID, used by --discover
  --profile NAME         OCI CLI config profile
  --execute              Delete the resources (asks for confirmation)
  -h, --help             Show this help
EOF
}

log() { printf '%s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

need_value() { [[ $# -ge 2 && -n "$2" ]] || die "$1 needs a value"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --discover) DISCOVER=true; shift ;;
    --scanner-id) need_value "$@"; SCANNER_ID="$2"; shift 2 ;;
    --compartment-id) need_value "$@"; COMPARTMENT_ID="$2"; shift 2 ;;
    --region) need_value "$@"; REGION="$2"; shift 2 ;;
    --tenancy-id) need_value "$@"; TENANCY_ID="$2"; shift 2 ;;
    --profile) need_value "$@"; PROFILE="$2"; shift 2 ;;
    --execute) EXECUTE=true; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done

command -v oci >/dev/null || die "the oci CLI is required"
command -v jq >/dev/null || die "jq is required"

# --- OCI helpers ------------------------------------------------------------

oci_cmd() {
  # stdin is closed so a CLI prompt can never swallow a loop's input.
  if [[ -n "$PROFILE" ]]; then set -- "$@" --profile "$PROFILE"; fi
  if [[ -n "$REGION" ]]; then set -- "$@" --region "$REGION"; fi
  oci "$@" --output json </dev/null
}

# Prints a JSON array. The CLI prints nothing at all for an empty list. A failed
# call is an error, so missing permissions never look like "nothing to delete".
oci_list() {
  local out
  out="$(oci_cmd "$@")" || die "could not list: oci $1 $2 $3. Check your permissions, region and compartment."
  if [[ -z "$out" ]]; then echo '[]'; else jq -c '.data // []' <<<"$out"; fi
}

# Every resource in the region matching a structured query, following pages.
oci_search() {
  local query="$1" page="" out all='[]' items
  while :; do
    if [[ -n "$page" ]]; then
      out="$(oci_cmd search resource structured-search --query-text "$query" --limit 500 --page "$page")" || die "OCI Search failed"
    else
      out="$(oci_cmd search resource structured-search --query-text "$query" --limit 500)" || die "OCI Search failed"
    fi
    [[ -n "$out" ]] || break
    items="$(jq -c '.data.items // []' <<<"$out")"
    all="$(jq -cn --argjson a "$all" --argjson b "$items" '$a + $b')"
    page="$(jq -r '."opc-next-page" // empty' <<<"$out")"
    [[ -n "$page" ]] || break
  done
  printf '%s\n' "$all"
}

# --- Discovery of scanners --------------------------------------------------

discover() {
  local regions r found any=false
  if [[ -n "$REGION" ]]; then
    regions="$REGION"
  elif [[ -n "$TENANCY_ID" ]]; then
    regions="$(oci_list iam region-subscription list --tenancy-id "$TENANCY_ID" | jq -r '.[]."region-name"')"
    [[ -n "$regions" ]] || die "no subscribed regions returned"
  else
    die "--discover needs --region or --tenancy-id"
  fi

  for r in $regions; do
    REGION="$r"
    found="$(oci_search "query all resources where (freeformTags.key = 'UpwindComponent' && freeformTags.value = 'CloudScanner')" |
      jq -r --arg r "$r" '
        [.[] | select((."lifecycle-state" // "") | ascii_downcase | IN("terminated", "deleted") | not)
             | {s: (."freeform-tags".UpwindScannerId // "unknown" | ascii_downcase), c: ."compartment-id",
                home: (."resource-type" | IN("InstancePool", "Vcn"))}]
        | group_by([.s, .c])[]
        | "  \(.[0].s)\n    region:       \($r)\n    compartment:  \(.[0].c)\(if any(.home) then " (scanner compartment: use this one)" else "" end)"')"
    if [[ -n "$found" ]]; then any=true; log "$found"; fi
  done
  $any || log "No CloudScanner resources are visible to you in: ${regions//$'\n'/, }"
  log ""
  log "A scanner can appear under several compartments: its disk backups are stored next to the"
  log "disks it scanned. Entries without a marked compartment only have leftovers such as backups:"
  log "use the compartment the scanner was deployed into."
}

if $DISCOVER; then
  if $EXECUTE; then die "--discover is read-only and cannot be combined with --execute"; fi
  discover
  exit 0
fi

# --- Argument checks --------------------------------------------------------

[[ "$SCANNER_ID" =~ ^ucsc-[A-Za-z0-9]+$ ]] || die "--scanner-id must look like ucsc-1a2b3c4d5e6f7a8b"
[[ "$COMPARTMENT_ID" =~ ^ocid1\.(compartment|tenancy)\. ]] || die "--compartment-id must be a compartment or tenancy OCID"
[[ -n "$REGION" ]] || die "--region is required"

# --- Resource selection -----------------------------------------------------

# jq definitions shared by every filter. The scanner writes its tag values in
# lowercase and Terraform does not, so values are compared case-insensitively.
# shellcheck disable=SC2016 # $sid is a jq variable
JQ_DEFS='
  def tag($k): (."freeform-tags"[$k] // "") | ascii_downcase;
  def ours: tag("UpwindComponent") == "cloudscanner" and tag("UpwindScannerId") == ($sid | ascii_downcase);
  def scratch: ours and tag("UpwindJobId") != "";
  def live: (."lifecycle-state" // "" | ascii_downcase) | IN("terminated", "terminating", "deleted", "deleting") | not;
  # VMs launched by hand from the scanner instance configuration inherit its tags,
  # so an instance must also have a name that only the instance pool gives out.
  def worker: ours and ((."display-name" // "") | ascii_downcase | . as $n | ($sid | ascii_downcase) as $s
    | ($n | startswith("upwind-vm-\($s)-")) or (($n | startswith("inst-")) and ($n | endswith("-upwind-cs-asg-\($s)"))));
  def row: [.id, (."display-name" // "-")] | @tsv;
'
pick() { jq -r --arg sid "$SCANNER_ID" "$JQ_DEFS $1"; }

POOLS="" CONFIGS="" INSTANCES="" VOLUMES="" BOOT_VOLUMES="" BACKUPS="" BOOT_BACKUPS=""
VCNS="" SUBNETS="" ROUTE_TABLES="" SECURITY_LISTS="" NATS=""

find_compute() {
  local json pool_id members ours_json foreign
  json="$(oci_list compute-management instance-pool list --compartment-id "$COMPARTMENT_ID" --all)" || exit 1
  POOLS="$(pick '.[] | select(ours and live) | row' <<<"$json")" || exit 1

  # Releases before v1.3.1 did not tag the instance configuration. Its full name
  # contains the scanner ID, so an exact name match is accepted when untagged.
  json="$(oci_list compute-management instance-configuration list --compartment-id "$COMPARTMENT_ID" --all)" || exit 1
  # shellcheck disable=SC2016 # $sid is a jq variable
  CONFIGS="$(pick '.[] | select(ours or (tag("UpwindScannerId") == "" and ."display-name" == "\($sid)-cloudscanner-instance-configuration")) | row' <<<"$json")" || exit 1

  ours_json="$(oci_list compute instance list --compartment-id "$COMPARTMENT_ID" --all)" || exit 1
  INSTANCES="$(pick '.[] | select(worker and live) | row' <<<"$ours_json")" || exit 1
  foreign="$(pick '.[] | select(ours and live and (worker | not)) | "  \(."display-name" // "-") \(.id)"' <<<"$ours_json")" || exit 1
  [[ -z "$foreign" ]] || die "these instances carry the scanner's tags but were not created by its instance pool:
$foreign
They may be in use. Terminate them, or remove their UpwindScannerId tag, then run this again."

  # Terminating a pool terminates every member, including any instance someone
  # attached by hand, so refuse if a member is not a scanner instance.
  while IFS=$'\t' read -r pool_id _; do
    [[ -n "$pool_id" ]] || continue
    members="$(oci_list compute-management instance-pool list-instances --compartment-id "$COMPARTMENT_ID" --instance-pool-id "$pool_id" --all)" || exit 1
    foreign="$(jq -r --arg sid "$SCANNER_ID" --argjson members "$members" "$JQ_DEFS"'
      ([.[] | select(worker) | .id]) as $mine
      | $members[] | select((.state // "" | ascii_downcase) | IN("terminated", "terminating") | not)
      | select(.id as $id | $mine | index($id) | not) | .id' <<<"$ours_json")" || exit 1
    [[ -z "$foreign" ]] || die "instance pool $pool_id contains instances that are not scanner instances. Detach them first:
$foreign"
  done <<<"$POOLS"
}

# Reads each candidate again and keeps it only if its current tags still match.
# Search results can be stale, so they are never deleted from directly.
verify_backups() {
  local id out err
  err="$(mktemp)"
  while read -r id; do
    [[ -n "$id" ]] || continue
    if out="$(oci_cmd "$@" "$id" 2>"$err")"; then
      jq -c '.data' <<<"$out" | pick 'select(scratch and live) | row'
    elif ! grep -q '"status": 404' "$err"; then
      cat "$err" >&2
      rm -f "$err"
      die "could not read backup $id"
    else
      warn "skipping backup $id: already gone, or you cannot read it"
    fi
  done
  rm -f "$err"
}

# Volumes and backups the scanner makes while running. They are not in the
# Terraform state. Backups live in the compartment of the disk that was scanned,
# so they are looked up across the whole tenancy.
find_storage() {
  local json query ids
  json="$(oci_list bv volume list --compartment-id "$COMPARTMENT_ID" --all)" || exit 1
  VOLUMES="$(pick '.[] | select(scratch and live) | row' <<<"$json")" || exit 1
  json="$(oci_list bv boot-volume list --compartment-id "$COMPARTMENT_ID" --all)" || exit 1
  BOOT_VOLUMES="$(pick '.[] | select(scratch and live) | row' <<<"$json")" || exit 1

  query="where (freeformTags.key = 'UpwindScannerId' && freeformTags.value = '$SCANNER_ID')"
  # Search can lag behind recent changes, so the scanner compartment is also listed directly.
  json="$(oci_search "query volumebackup resources $query")" || exit 1
  ids="$(jq -r '.[].identifier' <<<"$json")" || exit 1
  json="$(oci_list bv backup list --compartment-id "$COMPARTMENT_ID" --all)" || exit 1
  ids="$ids"$'\n'"$(pick '.[] | select(scratch) | .id' <<<"$json")" || exit 1
  BACKUPS="$(sort -u <<<"$ids" | verify_backups bv backup get --volume-backup-id)" || exit 1

  json="$(oci_search "query bootvolumebackup resources $query")" || exit 1
  ids="$(jq -r '.[].identifier' <<<"$json")" || exit 1
  json="$(oci_list bv boot-volume-backup list --compartment-id "$COMPARTMENT_ID" --all)" || exit 1
  ids="$ids"$'\n'"$(pick '.[] | select(scratch) | .id' <<<"$json")" || exit 1
  BOOT_BACKUPS="$(sort -u <<<"$ids" | verify_backups bv boot-volume-backup get --boot-volume-backup-id)" || exit 1
}

# Only VCNs carrying this scanner's tags are considered. A deployment into an
# existing network has no such VCN, so this finds nothing and leaves it alone.
find_network() {
  local json vcn_id foreign kind rows defaults
  json="$(oci_list network vcn list --compartment-id "$COMPARTMENT_ID" --all)" || exit 1
  VCNS="$(pick '.[] | select(ours and live) | row' <<<"$json")" || exit 1
  SUBNETS="" ROUTE_TABLES="" SECURITY_LISTS="" NATS=""

  while IFS=$'\t' read -r vcn_id _; do
    [[ -n "$vcn_id" ]] || continue
    # OCI copies the VCN tags onto its default route table and security list. They
    # cannot be deleted on their own and go away with the VCN.
    defaults="$(jq -c --arg id "$vcn_id" '[.[] | select(.id == $id) | ."default-route-table-id", ."default-security-list-id"]' <<<"$json")" || exit 1
    foreign=""
    for kind in subnet route-table security-list nat-gateway internet-gateway service-gateway local-peering-gateway nsg; do
      local items
      items="$(oci_list network "$kind" list --compartment-id "$COMPARTMENT_ID" --vcn-id "$vcn_id" --all)" || exit 1
      items="$(jq -c --argjson defaults "$defaults" '[.[] | select(.id as $id | $defaults | index($id) | not)]' <<<"$items")" || exit 1
      rows="$(pick '.[] | select(ours and live) | row' <<<"$items")" || exit 1
      foreign+="$(jq -r --arg sid "$SCANNER_ID" --arg kind "$kind" "$JQ_DEFS"'
        .[] | select(live and (ours | not))
        | "  \($kind) \(."display-name" // "-") \(.id)\n"' <<<"$items")" || exit 1
      [[ -n "$rows" ]] || continue
      case "$kind" in
        subnet) SUBNETS+="$rows"$'\n' ;;
        route-table) ROUTE_TABLES+="$rows"$'\n' ;;
        security-list) SECURITY_LISTS+="$rows"$'\n' ;;
        nat-gateway) NATS+="$rows"$'\n' ;;
        *) foreign+="  $kind (unexpected in a scanner VCN) $rows"$'\n' ;;
      esac
    done
    [[ -z "$foreign" ]] || die "VCN $vcn_id contains resources Upwind did not create. The network was not touched.
Move or remove these first, then run this again:
$foreign"
  done <<<"$VCNS"
}

find_all() {
  find_compute
  find_storage
  find_network
}

show_group() {
  local title="$1" rows="$2" id name
  while IFS=$'\t' read -r id name; do
    [[ -n "$id" ]] || continue
    TOTAL=$((TOTAL + 1))
    printf '  %-24s %s\n  %-24s %s\n' "$title" "$name" "" "$id"
  done <<<"$rows"
}

show_all() {
  TOTAL=0
  show_group "Instance pool" "$POOLS"
  show_group "Instance" "$INSTANCES"
  show_group "Instance configuration" "$CONFIGS"
  show_group "Scan volume" "$VOLUMES"
  show_group "Scan boot volume" "$BOOT_VOLUMES"
  show_group "Scan backup" "$BACKUPS"
  show_group "Scan boot backup" "$BOOT_BACKUPS"
  show_group "Subnet" "$SUBNETS"
  show_group "Route table" "$ROUTE_TABLES"
  show_group "Security list" "$SECURITY_LISTS"
  show_group "NAT gateway" "$NATS"
  show_group "VCN" "$VCNS"
}

# --- Deletion ---------------------------------------------------------------

# remove <label> <id> <oci delete command...>
# Retries on 409, which OCI returns while a dependency is still going away. OCI
# also refuses this way to delete a volume or subnet that is still in use, and
# that refusal is never forced.
remove() {
  local label="$1" id="$2" err attempt
  shift 2
  err="$(mktemp)"
  for ((attempt = 1; attempt <= DELETE_ATTEMPTS; attempt++)); do
    if oci_cmd "$@" "$id" --force >/dev/null 2>"$err"; then
      log "  requested deletion: $label $id"
      rm -f "$err"
      return 0
    fi
    if grep -q '"status": 404' "$err"; then
      # OCI answers 404 for missing permission too. The final check settles which.
      warn "$label $id: not found, or no permission to delete it"
      rm -f "$err"
      return 0
    fi
    grep -q '"status": 409' "$err" || break
    if [[ $attempt -lt $DELETE_ATTEMPTS ]]; then sleep "$POLL_SECONDS"; fi
  done
  warn "could not delete $label $id:"
  cat "$err" >&2
  rm -f "$err"
  return 1
}

# wait_gone <id> <oci get command...>
wait_gone() {
  local id="$1" waited=0 out state err
  shift
  err="$(mktemp)"
  while :; do
    if out="$(oci_cmd "$@" "$id" 2>"$err")"; then
      state="$(jq -r '.data."lifecycle-state" // ""' <<<"$out")"
      case "$state" in
        TERMINATED | DELETED) rm -f "$err"; return 0 ;;
      esac
    elif grep -q '"status": 404' "$err"; then
      rm -f "$err"
      return 0
    fi
    if [[ $waited -ge $MAX_WAIT_SECONDS ]]; then
      warn "timed out waiting for $id"
      rm -f "$err"
      return 1
    fi
    sleep "$POLL_SECONDS"
    waited=$((waited + POLL_SECONDS))
  done
}

# remove_group <label> <rows> <oci delete command...>
remove_group() {
  local label="$1" rows="$2" id rc=0
  shift 2
  while IFS=$'\t' read -r id _; do
    [[ -n "$id" ]] || continue
    remove "$label" "$id" "$@" || { FAILURES=$((FAILURES + 1)); rc=1; }
  done <<<"$rows"
  return $rc
}

# wait_group <rows> <oci get command...>
wait_group() {
  local rows="$1" id rc=0
  shift
  while IFS=$'\t' read -r id _; do
    [[ -n "$id" ]] || continue
    wait_gone "$id" "$@" || { FAILURES=$((FAILURES + 1)); rc=1; }
  done <<<"$rows"
  return $rc
}

delete_compute() {
  remove_group "instance pool" "$POOLS" compute-management instance-pool terminate --instance-pool-id || return 1
  wait_group "$POOLS" compute-management instance-pool get --instance-pool-id || return 1
  # Normally the pool has taken its instances with it. This catches detached ones.
  find_compute
  remove_group "instance" "$INSTANCES" compute instance terminate --preserve-boot-volume false --instance-id || return 1
  wait_group "$INSTANCES" compute instance get --instance-id || return 1
  remove_group "instance configuration" "$CONFIGS" compute-management instance-configuration delete --instance-configuration-id
}

# Only waits when every delete in the group was accepted: waiting on a refused
# one would just run into the timeout. The final check reports what is left.
delete_storage() {
  if remove_group "scan volume" "$VOLUMES" bv volume delete --volume-id; then
    wait_group "$VOLUMES" bv volume get --volume-id || true
  fi
  if remove_group "scan boot volume" "$BOOT_VOLUMES" bv boot-volume delete --boot-volume-id; then
    wait_group "$BOOT_VOLUMES" bv boot-volume get --boot-volume-id || true
  fi
  if remove_group "scan backup" "$BACKUPS" bv backup delete --volume-backup-id; then
    wait_group "$BACKUPS" bv backup get --volume-backup-id || true
  fi
  if remove_group "scan boot backup" "$BOOT_BACKUPS" bv boot-volume-backup delete --boot-volume-backup-id; then
    wait_group "$BOOT_BACKUPS" bv boot-volume-backup get --boot-volume-backup-id || true
  fi
}

delete_network() {
  remove_group "subnet" "$SUBNETS" network subnet delete --subnet-id || return 1
  wait_group "$SUBNETS" network subnet get --subnet-id || return 1
  remove_group "route table" "$ROUTE_TABLES" network route-table delete --rt-id || return 1
  wait_group "$ROUTE_TABLES" network route-table get --rt-id || return 1
  remove_group "security list" "$SECURITY_LISTS" network security-list delete --security-list-id || return 1
  wait_group "$SECURITY_LISTS" network security-list get --security-list-id || return 1
  remove_group "NAT gateway" "$NATS" network nat-gateway delete --nat-gateway-id || return 1
  wait_group "$NATS" network nat-gateway get --nat-gateway-id || return 1
  remove_group "VCN" "$VCNS" network vcn delete --vcn-id || return 1
  wait_group "$VCNS" network vcn get --vcn-id
}

# --- Main -------------------------------------------------------------------

log "Scanner:      $SCANNER_ID"
log "Region:       $REGION"
log "Compartment:  $COMPARTMENT_ID"
log ""
log "Looking up resources..."
find_all
log ""
show_all

if [[ $TOTAL -eq 0 ]]; then
  log "Nothing found for this scanner. If you expected resources, check the region and"
  log "compartment with --discover, and that your user can inspect compute, volumes and networks."
  exit 0
fi

log ""
if [[ -z "$VCNS" ]]; then
  log "No Upwind-created VCN was found, so no network resources will be touched."
fi
log "$TOTAL resource(s) belong to this scanner."

if ! $EXECUTE; then
  log ""
  log "Dry run: nothing was deleted. Review the list, then run again with --execute."
  exit 0
fi

log ""
log "This permanently deletes everything listed above and cannot be undone. Scan volumes and"
log "backups this scanner creates before it stops are deleted too."
printf 'Type the scanner ID to continue: '
read -r answer || answer=""
[[ "$answer" == "$SCANNER_ID" ]] || die "confirmation did not match. Nothing was deleted."

log ""
log "Deleting compute..."
delete_compute || die "compute was not fully removed. Stopped before storage and network. It is safe to run this again."

# The scanner may have created more volumes and backups up to the moment it stopped.
log "Deleting scan volumes and backups..."
find_storage
delete_storage

log "Deleting network..."
find_network
delete_network || warn "the network was not fully removed"

log ""
log "Checking what is left..."
find_all
show_all
if [[ $TOTAL -gt 0 || $FAILURES -gt 0 ]]; then
  die "$TOTAL resource(s) left, $FAILURES failed step(s). It is safe to run this again."
fi
log "Done. No resources for $SCANNER_ID remain in $REGION."
