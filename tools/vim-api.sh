#!/bin/bash
# Talks to Virginia's Insurance Marketplace guest shopping flow (no account), the same calls its
# own web pages make. Development aid for OpenSeason's Virginia mode; the app makes these calls itself.
#
# Only ever contacts https://enroll.marketplace.virginia.gov. Takes no URLs as input.
#
# Usage:
#   tools/vim-api.sh environment                      Exchange settings (coverage year, flags)
#   tools/vim-api.sh savings  <household.json>        Federal/state savings for a household
#   tools/vim-api.sh plans    <household.json> [out]  Every plan for the household (JSON array)
#   tools/vim-api.sh doctors  <household.json> <plan HIOS id> <name>   In-network doctor search
#   tools/vim-api.sh counties <zip>                   Counties (FIPS codes) for a ZIP code
#   tools/vim-api.sh find-doctor <zip> <name> [year] [miles]  Provider search, no shopping session needed
#
# Household file (see tools/households/sample.json):
#   {"zipCode": "22102", "countyCode": "51059", "coverageYear": "2027", "householdIncome": 90000,
#    "members": [{"dateOfBirth": "MM/DD/YYYY", "relationship": "SELF" | "SPOUSE" | "CHILD"}, ...],
#    "doctors": ["Smith"], "drugs": ["metformin"]}      (optional; first match of each is used)
#
# Output goes to stdout, or to tools/out/ for the large plan list. Exit status is non-zero on failure.
set -euo pipefail

HOST="https://enroll.marketplace.virginia.gov"
UA="${VIM_API_UA:-OpenSeason/1.0 (macOS)}"
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$HERE/out"
JAR="$(mktemp)"
trap 'rm -f "$JAR"' EXIT

die() { echo "vim-api: $*" >&2; exit 1; }

# GET/POST against the marketplace host only. $1 = method, $2 = path (must start with "/"), rest = extra curl args.
call() {
    local method="$1" path="$2"; shift 2
    [[ "$path" == /* ]] || die "bad path: $path"
    curl -sS --fail-with-body --max-time 120 -A "$UA" -c "$JAR" -b "$JAR" \
        -H "Accept: application/json, text/plain, */*" -H "Origin: $HOST" -H "Referer: $HOST/prescreener/" \
        -X "$method" "$@" "$HOST$path"
}

# Pulls a value out of JSON on stdin with a Python expression over `d`.
json_get() { python3 -I -c "import json,sys; d=json.load(sys.stdin); print($1)"; }

household_file() {
    [[ -n "${1:-}" && -f "$1" ]] || die "household file not found: ${1:-<missing>}"
    echo "$1"
}

start_session() {
    call GET /prescreener/ -o /dev/null
    CSRF="$(call GET "/hix/ui/environment?stateCode=VA" | json_get 'd["csrfToken"]')"
    [[ -n "$CSRF" ]] || die "no csrf token from /hix/ui/environment"
}

# The prescreener's calculateSavings body, built from a household file.
savings_body() {
    python3 -I - "$1" <<'PY'
import json, sys
h = json.load(open(sys.argv[1]))
members = [{
    "dateOfBirth": m["dateOfBirth"], "isTobaccoUser": False, "isSeekingCoverage": m.get("seekingCoverage", True),
    "isNativeAmerican": False, "relationshipToPrimary": m["relationship"].upper(),
    "isPregnant": m.get("pregnant", False), "citizenshipStatus": "US_CITIZEN",
} for m in h["members"]]
print(json.dumps({
    "countyCode": h["countyCode"], "zipCode": h["zipCode"], "familySize": len(members),
    "coverageYear": str(h["coverageYear"]), "householdIncome": str(h["householdIncome"]), "stateCode": "VA",
    "members": members, "callToApiRequired": True, "showIncomeSection": True,
}))
PY
}

savings() {
    local file; file="$(household_file "${1:-}")"
    call POST /hix/calculateSavings -H "Content-Type: application/json" -H "csrftoken: $CSRF" \
        --data "$(savings_body "$file")"
}

# Runs the guest flow up to a shopping session; prints the shopping id.
shopping_session() {
    local file="$1" coverage_year saved lead sid
    coverage_year="$(json_get 'd["coverageYear"]' < "$file")"
    saved="$(savings "$file")"
    echo "$saved" | json_get '"" if d.get("status")=="success" else sys.exit("savings failed: "+str(d)[:300])' >/dev/null
    lead="$(echo "$saved" | json_get 'd["encryptedLeadId"]')"
    sid="$(call GET "/hix/pre-screener/populateShoppingId?leadId=$lead&coverageYear=$coverage_year&updateStage=true" \
        -H "csrftoken: $CSRF" | json_get 'd["shoppingId"] if d.get("success") else sys.exit("no shopping id: "+str(d)[:300])')"
    # The plan-display app loads these before listing plans; mirror it so the session is in the same state.
    call GET "/plandisplay/preferences/$sid" -o /dev/null
    call GET /plandisplay-api/plandisplay/environment -H "x-auth-type: keycloak" -o /dev/null
    local prefs
    prefs="$(call GET "/plandisplay-api/plandisplay/preferences/$sid" -H "x-auth-type: keycloak")"
    # Doctors and drugs from the household file are looked up and saved as preferences; the plan
    # list then reports each doctor's network status and each drug's coverage on every plan.
    local providers="[]" prescriptions="[]" name hit drug_id dosages
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        hit="$(call POST /plandisplay-api/plandisplay/doctors -H "Content-Type: application/json" -H "x-auth-type: keycloak" \
            --data "$(python3 -I -c 'import json,sys; h=json.load(open(sys.argv[1])); print(json.dumps({"searchKey": sys.argv[2], "userZip": h["zipCode"], "currentPage": 1, "pageSize": 25, "otherDistance": 5, "searchType": "doctor", "coverageYear": str(h["coverageYear"]), "bucket": "published", "services": [], "sortBy": "random", "sortOrder": "asc", "nextCursor": ""}))' "$file" "$name")")"
        providers="$(python3 -I -c '
import json, sys
found = (json.loads(sys.argv[2]).get("data") or {}).get("providers") or []
if not found: sys.exit("no doctor found for " + repr(sys.argv[3]))
doc = dict(found[0]); doc["bucket"] = "published"
print(json.dumps(json.loads(sys.argv[1]) + [doc]))' "$providers" "$hit" "$name")"
    done < <(json_get '"\n".join(d.get("doctors", []))' < "$file")
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        hit="$(call GET "/plandisplay-api/plandisplay/searchDrugByName?term=$(python3 -I -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))' "$name")" -H "x-auth-type: keycloak")"
        drug_id="$(python3 -I -c '
import json, sys
drugs = (json.loads(sys.argv[1]).get("data") or {}).get("drugs") or []
want = sys.argv[2].lower()
pick = next((d for d in drugs if d["drugName"].lower() == want), None) \
    or next((d for d in drugs if d["drugName"].lower() == want + " (oral pill)"), None) \
    or next((d for d in drugs if d["drugName"].lower().startswith(want + " (")), None) or (drugs[0] if drugs else None)
if not pick: sys.exit("no drug found for " + repr(sys.argv[2]))
print(json.dumps(pick))' "$hit" "$name")"
        dosages="$(call GET "/plandisplay-api/plandisplay/searchByDrugId?drugId=$(python3 -I -c 'import json,urllib.parse,sys; print(urllib.parse.quote_plus(json.loads(sys.argv[1])["drugID"]))' "$drug_id")" -H "x-auth-type: keycloak")"
        prescriptions="$(python3 -I -c '
import json, sys
drug = json.loads(sys.argv[2])
doses = (json.loads(sys.argv[3]).get("data") or {}).get("dosages") or []
if not doses: sys.exit("no dosages for " + drug["drugName"])
dose = next((d for d in doses if d.get("commonDosage")), doses[0])
print(json.dumps(json.loads(sys.argv[1]) + [{"drugID": drug["drugID"], "drugName": drug["drugName"], "drugType": drug["drugType"],
    "drugDosage": dose["drugDosageName"], "drugRxCode": dose["drugRxCui"], "genericDosage": "", "genericName": ""}]))' \
            "$prescriptions" "$drug_id" "$dosages")"
    done < <(json_get '"\n".join(d.get("drugs", []))' < "$file")
    python3 -I -c '
import json, sys
p = json.loads(sys.argv[1])["data"]["pdPreferences"]
keep = ["medicalUse","prescriptionUse","benefits","pdHouseholdId","eligLeadId",
        "medicalCondition","medicalProcedure","zipCode","coverageYear"]
body = {k: p.get(k) for k in keep}
body.update(providers=json.loads(sys.argv[2]), prescriptions=json.loads(sys.argv[3]),
            providerSearchDisclaimer="N", searchCriteria={"services": []})
print(json.dumps({"householdId": p["pdHouseholdId"], "preferencesData": body}))
' "$prefs" "$providers" "$prescriptions" > "$JAR.prefs"
    call POST /plandisplay-api/plandisplay/savePreferences -H "Content-Type: application/json" \
        -H "x-auth-type: keycloak" --data @"$JAR.prefs" -o /dev/null
    rm -f "$JAR.prefs"
    call GET "/plandisplay-api/plandisplay/planSelection/$sid?insuranceType=HEALTH" -H "x-auth-type: keycloak" -o /dev/null
    echo "$sid"
}

cmd="${1:-}"; shift || true
case "$cmd" in
    environment)
        call GET "/hix/ui/environment?stateCode=VA" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
keys = ["stateCode","exchangeName","coverageYear","anonymous","tobaccoEnabled","stateSubsidyStartYear","buildDate"]
print(json.dumps({k: d.get(k) for k in keys}, indent=1))'
        ;;
    savings)
        start_session
        savings "${1:-}"
        ;;
    plans)
        file="$(household_file "${1:-}")"
        out="${2:-$OUT_DIR/plans.json}"
        mkdir -p "$(dirname "$out")"
        start_session
        sid="$(shopping_session "$file")"
        call POST /plandisplay-api/plandisplay/getIndividualPlans -H "Content-Type: application/json" \
            -H "x-auth-type: keycloak" \
            --data "{\"insuranceType\":\"HEALTH\",\"shoppingId\":\"$sid\",\"language\":\"en\"}" > "$out"
        python3 -I -c '
import json, sys, collections
d = json.load(open(sys.argv[1]))
plans = d.get("data") or []
if not plans: sys.exit("no plans returned: " + json.dumps(d)[:300])
print(f"{len(plans)} plans written to {sys.argv[1]}")
print("by level:", dict(collections.Counter(p["level"] for p in plans)))
print("by carrier:", dict(collections.Counter(p["issuer"] for p in plans)))' "$out"
        ;;
    doctors)
        file="$(household_file "${1:-}")"
        hios="${2:-}"; name="${3:-}"
        [[ "$hios" =~ ^[0-9]{5}VA[0-9]{7}$ ]] || die "plan HIOS id looks wrong: $hios (e.g. 24251VA0060025, without the -01 suffix)"
        [[ -n "$name" ]] || die "give a doctor name to search for"
        start_session
        shopping_session "$file" >/dev/null
        body="$(python3 -I -c '
import json, sys
h = json.load(open(sys.argv[1]))
print(json.dumps({"searchKey": sys.argv[3], "userZip": h["zipCode"], "page": 1, "type": "doctor", "radius": "10",
                  "perPage": 25, "coverageYear": int(h["coverageYear"]), "bucket": "published", "sortBy": "random",
                  "sortOrder": "asc", "nextCursor": None, "planHiosId": sys.argv[2]}))' "$file" "$hios" "$name")"
        call POST /plandisplay-api/plandisplay/provider/doctors/innetwork/search -H "Content-Type: application/json" \
            -H "x-auth-type: keycloak" --data "$body"
        ;;
    counties)
        zip="${1:-}"
        [[ "$zip" =~ ^[0-9]{5}$ ]] || die "give a 5-digit ZIP code"
        call POST /hix/iex/validateZip -F "zip=$zip"
        ;;
    find-doctor)
        zip="${1:-}"; name="${2:-}"; year="${3:-2027}"; miles="${4:-5}"
        [[ "$zip" =~ ^[0-9]{5}$ && -n "$name" && "$year" =~ ^[0-9]{4}$ && "$miles" =~ ^[0-9]{1,3}$ ]] \
            || die "usage: find-doctor <zip> <name> [year] [miles]"
        start_session
        body="$(python3 -I -c '
import json, sys
print(json.dumps({"searchKey": sys.argv[2], "userZip": sys.argv[1], "currentPage": 1, "pageSize": 25, "otherDistance": int(sys.argv[4]),
                  "searchType": "doctor", "coverageYear": sys.argv[3], "bucket": "published", "services": [],
                  "sortBy": "random", "sortOrder": "asc", "nextCursor": ""}))' "$zip" "$name" "$year" "$miles")"
        call POST /plandisplay-api/plandisplay/doctors -H "Content-Type: application/json" -H "x-auth-type: keycloak" --data "$body"
        ;;
    *)
        sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
        exit 2
        ;;
esac
