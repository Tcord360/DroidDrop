#!/bin/bash
# DropDroid sleep helper
# HELPER_VERSION=3
#
# Runs as root (installed as a LaunchDaemon by the DropDroid app after the user
# enters their password once). While "Receive while asleep" is on, it:
#   1. schedules the Mac to wake on a fixed timetable (every N minutes, on the clock),
#   2. after such a wake with the lid closed, keeps the Mac awake for a short window
#      so the phone can deliver photos, then puts it straight back to sleep.
# It never leaves the Mac in "can't sleep" mode: that is undone on exit, on start,
# when the window ends, and as soon as someone uses the Mac.
#
# After each wake it looks for the paired phones on the network (3 tries); if none
# is there it goes straight back to sleep, and with "skipsession" on it stops waking
# until someone uses the Mac again.
#
# A phone that has finished (or chooses not to sync, e.g. because it isn't charging)
# says so through the release file, and the Mac goes back to sleep right away.
#
# Arguments: <config> <activity> <phones> <release>   (files written by the DropDroid app)

CONF="$1"
ACT="$2"
PHONES="$3"
RELEASE="$4"
PMSET="${PMSET:-/usr/bin/pmset}"
IOREG="${IOREG:-/usr/sbin/ioreg}"
PING="${PING:-/sbin/ping}"
ROUTE="${ROUTE:-/sbin/route}"
FIND_GAP="${FIND_GAP:-10}"
skipping=0
TICK="${TICK:-3}"
scheduled=""

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*"; }
num() { [[ "$1" =~ ^[0-9]{1,12}$ ]] && echo "$1" || echo "$2"; }

allow_sleep() { "$PMSET" -a disablesleep 0 >/dev/null 2>&1; }

unschedule() {
    if [ -n "$scheduled" ]; then
        "$PMSET" schedule cancel wake "$scheduled" >/dev/null 2>&1
        scheduled=""
    fi
}

cleanup() { allow_sleep; unschedule; log "stopped"; exit 0; }
trap cleanup TERM INT HUP

readconf() {
    enabled=0; interval=60; window=240; minbattery=20; skipsession=0; requireac=0
    [ -r "$CONF" ] || return
    while IFS='=' read -r key value; do
        case "$key" in
            enabled)    enabled=$(num "$value" 0) ;;
            interval)   interval=$(num "$value" 60) ;;
            window)     window=$(num "$value" 240) ;;
            minbattery) minbattery=$(num "$value" 20) ;;
            skipsession) skipsession=$(num "$value" 0) ;;
            requireac) requireac=$(num "$value" 0) ;;
        esac
    done < "$CONF"
    (( interval < 15 )) && interval=15
    (( interval > 720 )) && interval=720
    (( window < 60 )) && window=60
    (( window > 900 )) && window=900
}

lid_closed()   { "$IOREG" -r -k AppleClamshellState -d 4 2>/dev/null | grep -q '"AppleClamshellState" = Yes'; }
battery_pct()  { "$PMSET" -g batt 2>/dev/null | grep -Eo '[0-9]+%' | head -1 | tr -d '%'; }
on_ac()        { "$PMSET" -g batt 2>/dev/null | grep -q "AC Power"; }
# Seconds since the last keyboard/mouse/trackpad input.
idle_seconds() {
    local ns
    ns=$("$IOREG" -c IOHIDSystem 2>/dev/null | awk '/HIDIdleTime/ {print $NF; exit}')
    ns=$(num "$ns" 999999999999)
    echo $(( ns / 1000000000 ))
}

# Next wake on a fixed clock grid, so the phone can work out the same times.
schedule_next() {
    local now step next when
    now=$(date +%s)
    step=$(( interval * 60 ))
    next=$(( (now / step + 1) * step ))
    (( next - now < 60 )) && next=$(( next + step ))
    when=$(date -r "$next" "+%m/%d/%y %H:%M:%S")
    if [ "$when" != "$scheduled" ]; then
        unschedule
        if "$PMSET" schedule wake "$when" >/dev/null 2>&1; then
            scheduled="$when"
            log "next wake $when"
        fi
    fi
}

# Last known IPv4 addresses of the paired phones (one per line, validated).
phone_ips() {
    [ -r "$PHONES" ] || return
    grep -E '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' "$PHONES" | head -20
}

network_up() { "$ROUTE" -n get default >/dev/null 2>&1; }

# 0 = a phone answered (or already connected), 1 = none found, 2 = can't tell.
find_phone() {
    local start=$1 ips ip try waited=0
    ips=$(phone_ips)
    [ -z "$ips" ] && return 2
    while ! network_up && (( waited < 30 )); do sleep 2; waited=$(( waited + 2 )); done
    for try in 1 2 3; do
        (( $(num "$(head -c 20 "$ACT" 2>/dev/null)" 0) >= start )) && return 0
        for ip in $ips; do
            if "$PING" -c 1 -t 3 "$ip" >/dev/null 2>&1; then
                log "phone found at $ip (try $try)"
                return 0
            fi
        done
        log "phone not found (try $try of 3)"
        (( try < 3 )) && sleep "$FIND_GAP"
    done
    return 1
}

# Keep the Mac awake with the lid closed until the phone is done (or the cap).
receive_window() {
    local start now last
    start=$(date +%s)
    log "window open (max ${window}s)"
    "$PMSET" -a disablesleep 1 >/dev/null 2>&1

    find_phone "$start"
    if (( $? == 1 )); then
        allow_sleep
        if (( skipsession )); then
            skipping=1
            unschedule
            log "no phone: staying asleep until the Mac is used again"
        else
            schedule_next
            log "no phone: back to sleep"
        fi
        "$PMSET" sleepnow >/dev/null 2>&1
        return
    fi

    while :; do
        sleep "$TICK"
        now=$(date +%s)
        last=$(num "$(head -c 20 "$ACT" 2>/dev/null)" 0)
        if ! lid_closed || (( $(idle_seconds) < 30 )); then
            log "someone is using the Mac; handing back"
            allow_sleep
            return
        fi
        (( now - start >= window )) && break
        # The phone said it's done and the Mac finished adding to Photos.
        (( $(num "$(head -c 20 "$RELEASE" 2>/dev/null)" 0) >= start )) && { log "phone done"; break; }
        (( now - start >= 90 && now - last > 60 )) && break
    done
    allow_sleep
    schedule_next
    log "window closed after $(( $(date +%s) - start ))s; sleeping"
    "$PMSET" sleepnow >/dev/null 2>&1
}

allow_sleep
log "started"
last_tick=$(date +%s)
while :; do
    readconf
    now=$(date +%s)
    gap=$(( now - last_tick ))
    last_tick=$now
    if (( enabled && skipping )); then
        # Resume the timetable once someone opens the lid or uses the Mac.
        if ! lid_closed || (( $(idle_seconds) < 30 )); then
            skipping=0
            log "Mac in use again: wake-ups resume"
        else
            unschedule
        fi
    fi
    if (( enabled && !skipping )); then
        schedule_next
        # A jump in wall-clock time means the Mac was asleep and has just woken.
        if (( gap > 45 )) && lid_closed && (( $(idle_seconds) >= 30 )); then
            pct=$(num "$(battery_pct)" 100)
            if (( requireac )) && ! on_ac; then
                log "not on the charger: skipping, back to sleep"
                "$PMSET" sleepnow >/dev/null 2>&1
            elif on_ac || (( pct >= minbattery )); then
                receive_window
            else
                log "battery at ${pct}%: skipping, back to sleep"
                "$PMSET" sleepnow >/dev/null 2>&1
            fi
            last_tick=$(date +%s)
        fi
    elif (( !enabled )); then
        skipping=0
        unschedule
    fi
    [ -n "$ONE_SHOT" ] && exit 0
    sleep "$TICK"
done
