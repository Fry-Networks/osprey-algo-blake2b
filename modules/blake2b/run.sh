#!/bin/bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Fry Networks
# Osprey BLAKE2b miner entrypoint.
#
# WHY THIS FILE EXISTS SEPARATELY FROM startblake2b.sh
# ---------------------------------------------------
# The web UI's "START" button (Page=setDracaenaMiner) REGENERATES
# /opt/blake2b/startblake2b.sh from a template every time it is pressed, so
# anything we write there is destroyed on first use. The generated script ends
# with the `run_command` string from /var/www/html/libraries.json, with its %s
# placeholders filled from the POSTed form fields named by `run_args`. That
# run_command points here, so this file is the first thing we control that the
# vendor will not overwrite.
#
# The generated wrapper has already done the parts we must not repeat:
#   - stopped xvc_server_{1,2,3} (they hold the JTAG cores)
#   - run `sudo /opt/blake2b/loadallblake2b` to program the FPGA
# so this script must NOT re-run the loader; doing so would reprogram the part
# underneath a running miner.
#
# There is no SSH to this device. This script is therefore the only thing that
# can report a failure happening BEFORE the miner's main() runs -- a missing
# file, a bad bitstream md5, or an "Exec format error" from a wrong-architecture
# build. Everything it does goes to a file under the web root:
#
#   curl http://<device>/blake2b/boot.log
#   curl http://<device>/blake2b/status.json
#
# Args are always passed as --key=value (never bare positionals) because an
# empty UI field expands %s to nothing; with positionals that would silently
# shift every later argument by one.

WEB=/var/www/html/blake2b
LOG=$WEB/boot.log

mkdir -p "$WEB"
chmod 777 "$WEB" 2>/dev/null

exec >"$LOG" 2>&1

# Argument parsing runs with tracing OFF, deliberately.
#
# boot.log is served over HTTP with no authentication. xtrace prints assignments
# with the value already expanded, so tracing this loop wrote
# "+ WALLET=osprey:<password>" straight into a world-readable file. Tracing
# starts only after the credential is parked in a variable, and is disabled
# again before anything touches it.
POOL=
WALLET=
# The vendor CGI's `info_miner` field arrives here via --worker=, set by
# whatever the operator typed into the dashboard's miner-name box. Only the GBT
# `shift<N>` path (below) reads it, to inflate the bring-up target -- it is
# dead on the stratum path, which derives the pool worker name from $WALLET's
# own POOL_WORKER instead. Still echoed to boot.log either way for diagnostics.
WORKER=
# Block rewards land here. The vendor UI has no field for a payout address, so
# it is a constant rather than an argument; the miner validates the bech32
# checksum before it will build a coinbase, because a typo here burns the
# reward rather than failing loudly.
PAYOUT_ADDRESS=bc1qztsz84mn408vfklya05sgf8v4j2wtfrscszene
for a in "$@"; do
    case "$a" in
        --pool=*)   POOL=${a#--pool=}   ;;
        --wallet=*) WALLET=${a#--wallet=} ;;
        --worker=*) WORKER=${a#--worker=} ;;
        --payout=*) PAYOUT_ADDRESS=${a#--payout=} ;;
    esac
done

set -x

echo "=== blake2b run $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
echo "pool=[$POOL] worker=[$WORKER]"   # wallet deliberately not echoed
uname -a
cat /proc/device-tree/model 2>/dev/null; echo

# --- what actually landed on the device ---
# The filename is not cosmetic. The loader reads the JTAG IDCODE and derives the
# path from it: 4b71093 (plain VU35P, this board) -> bits/e335_v3.bit, whereas
# 4b77093 (VU35P_CIV) -> bits/e335c_v3.bit. Ship it under the wrong one and the
# loader never looks at it, falls through to wget-ing the vendor zip, and -- since
# that wget fails cert verification on this Ubuntu 16.04 image -- leaves the FPGA
# unprogrammed and silent.
ls -l /opt/blake2b/ /opt/blake2b/bits/ 2>&1
md5sum /opt/blake2b/bits/e335_v3.bit 2>&1
cat /opt/blake2b/bits/e335_v3.bit.md5sum 2>&1

# --- the UIO devices we depend on ---
# uio8 is the AXI UartLite for FPGA board 0 (serial@42c00000, bound
# "generic-uio" so there is no /dev/ttyUL*); uio1-3 are the axi_jtag cores the
# loader bit-bangs.
ls -l /dev/uio* 2>&1
for u in /sys/class/uio/uio*/name; do echo "$u = $(cat "$u" 2>/dev/null)"; done 2>&1
for u in /sys/class/uio/uio*/maps/map0/addr; do echo "$u = $(cat "$u" 2>/dev/null)"; done 2>&1

# --- nothing else may hold the UART or reprogram the FPGA underneath us ---
# The web UI stops the previously-selected algo, but a stale unit left enabled by
# an earlier firmware update can still come back on its own timer.
for svc in tari_os tari_aft astrix ironfish wala hoohash cryptix verus pyrin \
           nexell odo_os tari_anonymous ironfish_tari_os vecno_os; do
    systemctl stop "$svc".service 2>/dev/null
done
sleep 2
fuser -v /dev/uio8 2>&1

chmod +x /opt/blake2b/blake2b 2>/dev/null

# --- what the vendor actually generated ---
# setDracaenaMiner rewrites startblake2b.sh from its template every START, so
# the only way to know what really ran is to publish the generated copy.
# REDACTED copy. Value-keyed, not shape-keyed: the generated script carries
# the credential in more than one shape (--wallet=<user>:<password>, and the
# trailing #{...} config comment's "u":"<user>:<password>"), and matching by
# field name/shape is exactly how the first attempt at this still leaked --
# any slot the value lands in that this file's author did not anticipate
# passes through unredacted. Matching on the literal value of $WALLET instead
# catches it wherever it appears, in any field, any shape, any number of times
# per line. awk's index() does a plain substring search, so a value containing
# regex metacharacters (/, &, .) is not a hazard the way it would be for sed.
# This destination is served over HTTP with no authentication.
redact() { awk -v s="$WALLET" '{ line=$0; out="";
    if (length(s)>0) { while ((p=index(line,s))>0) {
        out = out substr(line,1,p-1) "<REDACTED>"; line = substr(line,p+length(s)) } }
    print out line }'; }

redact < /opt/blake2b/startblake2b.sh > "$WEB/generated-start.sh" 2>/dev/null
chmod 666 "$WEB/generated-start.sh" 2>/dev/null

# The generated wrapper's loader line has NO output redirection (only the
# ironfish_tari variant redirects to ~/loadbit_log.txt), so its output goes to
# the unit's journal, which is invisible over HTTP. Pull it in.
echo "=== journal for previous run (loader output lands here) ==="
# Same redaction: the journal contains sudo's record of the full run.sh command
# line, credential included, and this output lands in the web-served boot.log.
journalctl -u blake2b.service -n 400 --no-pager 2>&1 | redact | tail -120

# Run the loader again ourselves, capturing it this time. FPGA configuration is
# volatile and idempotent -- the vendor reprograms on every start -- so a second
# pass costs nothing and is the only way to see whether the bitstream actually
# takes, which is the difference between "our RTL is wrong" and "our RTL never
# got loaded".
echo "=== loader (captured) ==="
/opt/blake2b/loadallblake2b 2>&1
echo "loader exit=$?"

echo "=== post-loader state ==="
cat ~/loadbit_log.txt 2>/dev/null | tail -40
dmesg 2>/dev/null | tail -20

# --- BEGIN vccint persistence -------------------------------------------------
# VCCINT does not survive a power cycle. The board comes up at ~645 mV and
# NOTHING in this repo or the vendor deploy path sets it -- a case-insensitive
# search for vccint|voltage|setvoltage across every file, the four ARM binaries
# included, returns zero hits. Nominal for this -2E part is 850 mV. So after any
# power cycle blake2b.service auto-starts and the FPGA is clocked below the
# voltage its timing closed at, computing WRONG HASHES SILENTLY, with no human
# anywhere in that loop. This script runs on every start before the miner, so
# this is where the setpoint gets restored.
#
# This is NOT an overclock. 850 mV is nominal and is what the board has been
# running at continuously; this makes the live operating point survive a reboot.
#
# --clk was never the knob (run.sh no longer even accepts it): the mining clock
# is an RTL constant baked into the bitstream.
#
# Placed AFTER the captured loader (no rail ramp concurrent with a JTAG
# configuration sequence) and BEFORE the selftests (a loopback PASS taken at
# 645 mV is meaningless, and a FAIL there sends someone chasing an RTL bug that
# does not exist).
#
# The only mechanism reachable without SSH is the vendor CGI on localhost. That
# CGI binds POST parameters POSITIONALLY -- right names in the wrong order once
# shifted every value one slot and cost a physical power cycle. The field order
# below is verbatim from set_voltage() in /var/www/html/N203dashboard.html and
# must not be reordered, trimmed or extended.
#
# FAILS OPEN. Nothing here can stop the miner starting: no exit, no set -e,
# every step time-bounded, and the outcome is PUBLISHED to voltage.json rather
# than acted on. A bad verdict is the operator's abort signal, not this
# script's -- it cannot reboot, and refusing to mine would be a self-inflicted
# outage.
VCCINT_TARGET_MV=850
VCCINT_TOL_MV=15
VOLT_JSON=$WEB/voltage.json
VOLT_STAMP=/run/blake2b_voltage.stamp
CGI_PATH=/cgi-bin/qcmap_web_cgi.cgi

# Tracing off for this whole block: getDracaenaBoxInfo is harmless, but xtrace
# prints expanded values and everything traced here lands in boot.log, which is
# served over unauthenticated HTTP with directory listing enabled.
set +x

cgi_post() {
    # $1 = urlencoded body. curl and python are NOT assumed to exist on this
    # Ubuntu 16.04 image; wget is (the loader shells it out). bash /dev/tcp is
    # the floor, and this script is already bash.
    local body=$1 resp= line= n=0
    if command -v wget >/dev/null 2>&1; then
        wget -q -O - -T 8 -t 1 --post-data="$body" "http://127.0.0.1$CGI_PATH" 2>/dev/null
        return 0
    fi
    if command -v curl >/dev/null 2>&1; then
        curl -s -m 8 --data "$body" "http://127.0.0.1$CGI_PATH" 2>/dev/null
        return 0
    fi
    exec 9<>/dev/tcp/127.0.0.1/80 2>/dev/null || return 1
    printf 'POST %s HTTP/1.0\r\nHost: 127.0.0.1\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' \
           "$CGI_PATH" "${#body}" "$body" >&9 2>/dev/null
    # Bounded twice -- per-read timeout AND a line cap -- so a half-open socket
    # or a slow drip cannot hold the miner off the wire.
    while IFS= read -r -t 8 line <&9; do
        resp="$resp$line"
        n=$((n+1)); [ "$n" -ge 300 ] && break
    done
    exec 9<&- 2>/dev/null; exec 9>&- 2>/dev/null
    printf '%s' "$resp"
}

volt_field() {
    # $1 = text, $2 = key. First numeric value, bounded so the pattern cannot
    # run past its own field into the next one.
    printf '%s' "$1" | grep -oE "\"$2\"[^0-9-]{0,8}-?[0-9]+" | head -1 | grep -oE '\-?[0-9]+$'
}

volt_report() {
    # $1 result, $2 before, $3 after. Voltages and a verdict -- no credential
    # is in scope here and none must ever be added.
    printf '{"ts":"%s","target_mv":%d,"tol_mv":%d,"before_mv":%s,"after_mv":%s,"board_id":%s,"vcchbm_mv":%s,"src":"%s","result":"%s"}\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$VCCINT_TARGET_MV" "$VCCINT_TOL_MV" \
        "${2:-null}" "${3:-null}" "${VOLT_BOARD:-null}" "${VOLT_HBM:-null}" \
        "${VOLT_SRC:-none}" "$1" > "$VOLT_JSON" 2>/dev/null
    chmod 666 "$VOLT_JSON" 2>/dev/null
    echo "voltage: result=$1 before=${2:-?} after=${3:-?} target=$VCCINT_TARGET_MV board=${VOLT_BOARD:-?} hbm=${VOLT_HBM:-?}"
}

volt_fix() {
    local info= rec= before= after= i=0 age=0

    # blake2b.service is Restart=always, so a crashlooping miner re-enters this
    # script every few seconds. Never drive the VRM more than once per 5 min.
    # /run is tmpfs, so a power cycle clears the stamp and the first start after
    # a power cycle -- the one that matters -- always runs.
    if [ -f "$VOLT_STAMP" ]; then
        age=$(( $(date +%s) - $(stat -c %Y "$VOLT_STAMP" 2>/dev/null || echo 0) ))
        [ "$age" -lt 300 ] && { volt_report RATE_LIMITED; return 0; }
    fi

    # apache2 is ordered before this unit, but webserver.service (which backs
    # the CGI) is not, so retry rather than judging on one cold miss.
    while [ "$i" -lt 3 ]; do
        info=$(cgi_post 'Page=getDracaenaBoxInfo')
        [ -n "$info" ] && break
        i=$((i+1)); sleep 5
    done

    # Pick the FPGA record that is actually on, rather than assuming index 0.
    rec=$(printf '%s' "$info" | sed 's/},[[:space:]]*{/}\n{/g' \
            | grep -E '"status"[^0-9]{0,4}1' | head -1)
    if [ -n "$rec" ]; then VOLT_SRC=record; else VOLT_SRC=first; rec=$info; fi

    before=$(volt_field "$rec" voltage_vccint)
    VOLT_HBM=$(volt_field "$rec" voltage_hbm)
    VOLT_BOARD=$(volt_field "$rec" boardId)
    [ -n "$VOLT_BOARD" ] || VOLT_BOARD=0

    # Cannot read => cannot build a SAFE write. setDracaenaSetvoltage needs
    # voltage_hbm in the same POST, and the dashboard turns an empty field into
    # 0 -- 0 mV on HBM is not a recoverable mistake. Report loudly, guess never.
    if [ -z "$before" ] || [ -z "$VOLT_HBM" ]; then
        volt_report UNREADABLE "$before" ""; return 0
    fi

    # Already there: the common warm-restart case. No VRM churn, no 25s wait.
    if [ "$before" -ge $((VCCINT_TARGET_MV - VCCINT_TOL_MV)) ] \
    && [ "$before" -le $((VCCINT_TARGET_MV + VCCINT_TOL_MV)) ]; then
        volt_report ALREADY_OK "$before" "$before"; return 0
    fi

    # Same limits set_voltage() enforces client-side. REFUSED, not clamped: a
    # clamp quietly applies a voltage nobody asked for.
    if [ "$VCCINT_TARGET_MV" -lt 600 ] || [ "$VCCINT_TARGET_MV" -gt 950 ] \
    || [ "$VOLT_HBM" -lt 1000 ] || [ "$VOLT_HBM" -gt 1300 ]; then
        volt_report OUT_OF_RANGE "$before" ""; return 0
    fi

    : > "$VOLT_STAMP" 2>/dev/null

    # FIELD ORDER IS LOAD-BEARING. voltage_hbm is echoed back at its CURRENT
    # value, never left empty.
    cgi_post "Page=setDracaenaSetvoltage&voltage_vccint=$VCCINT_TARGET_MV&voltage_hbm=$VOLT_HBM&board_id=$VOLT_BOARD&ip_address=127.0.0.1" >/dev/null 2>&1

    # The reply says SUCCESS for anything it managed to parse, so it proves
    # nothing. The dashboard tells the user the FPGA syncs in about 20 seconds.
    # Wait that out and re-read the only value that matters.
    sleep 25
    after=$(volt_field "$(cgi_post 'Page=getDracaenaBoxInfo')" voltage_vccint)
    if [ -z "$after" ]; then
        volt_report VERIFY_UNREADABLE "$before" ""
    elif [ "$after" -ge $((VCCINT_TARGET_MV - VCCINT_TOL_MV)) ] \
      && [ "$after" -le $((VCCINT_TARGET_MV + VCCINT_TOL_MV)) ]; then
        volt_report OK "$before" "$after"
    else
        volt_report MISMATCH "$before" "$after"
    fi
    return 0
}

echo "=== vccint persistence ==="
volt_fix
set -x
# --- END vccint persistence ---------------------------------------------------

# --- prove the binary runs at all before trusting the mining loop ---
echo "=== selftest vectors ==="
/opt/blake2b/blake2b --selftest vectors --status "$WEB/status.json" --log "$WEB/miner.log"
echo "vectors exit=$?"

echo "=== selftest uart ==="
/opt/blake2b/blake2b --uart /dev/uio8 --selftest uart --status "$WEB/status.json" --log "$WEB/miner.log"
echo "uart exit=$?"

# Raw RX dump. Cheap (5s) and it is the only thing that distinguishes "the FPGA
# is emitting well-formed frames we are reading at the wrong offset" from "the
# bytes on the wire are garbage", which need completely different fixes.
echo "=== selftest rxdump ==="
/opt/blake2b/blake2b --uart /dev/uio8 --selftest rxdump --status "$WEB/status.json" --log "$WEB/miner.log"
echo "rxdump exit=$?"

# Loopback runs unconditionally again. It used to walk up to 168 byte phases at
# ~3s each -- 8.4 minutes to fail, on a Restart=always loop -- which is why it
# was gated behind a marker file. It now frames on the 17-byte period in one
# pass and is bounded at about 8 seconds, and it is the only check that proves
# the datapath end to end: it recomputes the FPGA's reported hash in software.
echo "=== selftest loopback ==="
/opt/blake2b/blake2b --uart /dev/uio8 --selftest loopback --status "$WEB/status.json" --log "$WEB/miner.log"
echo "loopback exit=$?"

chmod 666 "$WEB"/* 2>/dev/null

# --- mine ---
# With no pool configured this runs SYNTHETIC work at an inflated target, which
# is the Phase E bring-up mode: no RPC credentials have to reach the device (so
# no secret can end up in the deploy repo), and the metric is the
# verified-candidate rate -- each candidate the FPGA returns is recomputed in
# software and must match. That proves loader + UIO UART + framing + BLAKE2b end
# to end.
#
# It is NOT real mining: no pool is configured, so the work is SYNTHETIC and
# the target is deliberately inflated (see "$WORKER" above) purely to make a
# candidate frequent enough to grade in a bring-up run -- there is no real
# chain job behind it, no matter how correct the on-chip compare is. (The
# bitstream's own prefilter used to compare the wrong digest word, H[0]
# instead of Bitcoin's H[3]; that RTL bug was fixed and does not bear on why
# this mode's candidates are not real solutions.) Real getblocktemplate mining
# turns on by setting the pool field to host:port, which takes the branch
# below instead.
echo "=== miner ==="
# setDracaenaMiner silently rejects a START whose pool or wallet field is empty
# -- it returns an empty body instead of {"result":"SUCCESS"} -- so "no pool" has
# to be spelled with a sentinel rather than left blank.
#
# "synthetic:N" also sets the target shift, which is worth being able to change
# from the web form because getting it wrong is not a subtle failure.
#
# At the real mainnet shift of 22, TargetTop64 for nBits 0x1903c2d4 is
# 0x00f0b500, about 1.6e7, so the prefilter passes roughly 8.6e-13 of hashes:
# one candidate per ~78 minutes at 250 MHz. That is simply normal difficulty for
# one chip, and it is far too rare to measure a bring-up rate against.
#
# Each +1 of shift doubles the target. 40 gives TargetTop64 ~2^41.9, about one
# hash in 4.4 million, which measured out at ~50 verified candidates/s -- prompt,
# and only a few percent of the 677 frame/s the link can carry.
#
# Both earlier guesses were wrong in instructive ways. 64 makes nearly every
# nonce a candidate: the part transmitted flat out at 89% of line rate with no
# gap to frame on. 16 is HARDER than mainnet and produced nothing at all. The
# value only became computable once the target was actually being read, since
# before that no shift changed anything.
SHIFT=40
case "$POOL" in
    synthetic:*) SHIFT=${POOL#synthetic:}; POOL= ;;
    synthetic|none|-|'')                   POOL= ;;
esac

# Which work source? The device has exactly ONE pool field, and until now it was
# always handed to the getblocktemplate client -- which is why pointing it at a
# real pool produced "rpc connect failed" while the box looked healthy.
#
#   stratum+tcp://host:port  -> pool mining, explicitly
#   a NON-numeric host       -> pool mining (a Knots RPC endpoint has to be a
#                               numeric IPv4 anyway; the miner uses inet_pton,
#                               not getaddrinfo, so a hostname here could only
#                               ever have been a pool)
#   a numeric host:port      -> getblocktemplate, exactly as before
USE_STRATUM=
case "$POOL" in
    stratum+tcp://*) POOL=${POOL#stratum+tcp://}; USE_STRATUM=1 ;;
    stratum://*)     POOL=${POOL#stratum://};     USE_STRATUM=1 ;;
esac
if [ -z "$USE_STRATUM" ] && [ -n "$POOL" ]; then
    _host=${POOL%%:*}
    case "$_host" in
        *[!0-9.]*) USE_STRATUM=1 ;;
    esac
fi

if [ -n "$USE_STRATUM" ]; then
    # Pool mining. The vendor form gives us pool / wallet / worker; on a pool the
    # "wallet" field is the worker name (for example rig42.7788), and an optional
    # ":password" suffix follows the same convention the GBT path already uses
    # for rpcuser:rpcpassword.
    #
    # set +x BEFORE touching WALLET, for the same reason as the GBT branch: xtrace
    # prints assignments with the value already expanded, and everything traced
    # here lands in boot.log, which is served over unauthenticated HTTP.
    set +x

    POOL_WORKER=${WALLET%%:*}
    case "$WALLET" in
        *:*) POOL_PASS=${WALLET#*:} ;;
        *)   POOL_PASS=x ;;
    esac

    echo "stratum mode: pool=$POOL worker=$POOL_WORKER"

    export OSPREY_POOL_PASS="$POOL_PASS"
    unset POOL_PASS WALLET
    exec /opt/blake2b/blake2b \
        --uart /dev/uio8 \
        --stratum "$POOL" \
        --worker "$POOL_WORKER" \
        --pool-pass-env OSPREY_POOL_PASS \
        --submit \
        --status "$WEB/status.json" \
        --log "$WEB/miner.log"
fi

if [ -n "$POOL" ]; then
    # Real getblocktemplate mining.
    #   pool   = host:port of the Knots RPC (must be a NUMERIC IPv4 -- the miner
    #            uses inet_pton, not getaddrinfo, because a -static glibc build
    #            cannot do NSS lookups against the device's older runtime)
    #   wallet = rpcuser:rpcpassword
    #   worker = "shift<N>" to inflate the target for a measurable bring-up run;
    #            anything else leaves the miner on the mainnet default of 22
    #
    # The credential deliberately arrives through the vendor form rather than the
    # repo: this repo is PUBLIC, so no secret may ever be committed to it. The
    # cost is that the vendor's getDracaMinerStatus endpoint echoes the config
    # back over unauthenticated HTTP on the LAN, which is exactly why the account
    # it carries is whitelisted to getblocktemplate and nothing else.
    # set +x BEFORE touching WALLET. xtrace prints assignments with the value
    # already expanded, so `RPC_PASS=${WALLET#*:}` would print the password
    # verbatim -- and everything traced here lands in boot.log, which is served
    # over HTTP. Tracing must be off for the whole credential-handling section,
    # not merely for the exec line.
    set +x

    RPC_HOST=${POOL%%:*}
    RPC_PORT=${POOL##*:}
    [ "$RPC_PORT" = "$POOL" ] && RPC_PORT=8332
    RPC_USER=${WALLET%%:*}
    RPC_PASS=${WALLET#*:}

    case "$WORKER" in
        shift[0-9]*) SHIFT_ARG="--target-shift ${WORKER#shift}" ;;
        *)           SHIFT_ARG= ;;
    esac

    echo "gbt mode: rpc=$RPC_HOST:$RPC_PORT user=$RPC_USER shift_arg=[$SHIFT_ARG]"

    # Hand the password over the environment, not argv. /proc/<pid>/cmdline is
    # world-readable and this box serves an unauthenticated status surface, so
    # --rpc-pass would publish the RPC password to anyone who can run ps.
    export OSPREY_RPC_PASS="$RPC_PASS"
    unset RPC_PASS WALLET
    exec /opt/blake2b/blake2b \
        --uart /dev/uio8 \
        --rpc-host "$RPC_HOST" \
        --rpc-port "$RPC_PORT" \
        --rpc-user "$RPC_USER" \
        --rpc-pass-env OSPREY_RPC_PASS \
        --payout-address "$PAYOUT_ADDRESS" \
        --submit \
        $SHIFT_ARG \
        --status "$WEB/status.json" \
        --log "$WEB/miner.log"
else
    exec /opt/blake2b/blake2b \
        --uart /dev/uio8 \
        --synthetic-work \
        --target-shift "$SHIFT" \
        --status "$WEB/status.json" \
        --log "$WEB/miner.log"
fi
