#!/bin/bash
# PhotoSync sleep helper
# HELPER_VERSION=1
#
# Runs as root (installed as a LaunchDaemon by the PhotoSync app after the user
# enters their password once). While "Receive while asleep" is on, it:
#   1. schedules the Mac to wake on a fixed timetable (every N minutes, on the clock),
#   2. after such a wake with the lid closed, keeps the Mac awake for a short window
#      so the phone can deliver photos, then puts it straight back to sleep.
# It never leaves the Mac in "can't sleep" mode: that is undone on exit, on start,
# when the window ends, and as soon as someone uses the Mac.
#
# Arguments: <config file> <activity file>   (both written by the PhotoSync app)

CONF="$1"
ACT="$2"
PMSET="${PMSET:-/usr/bin/pmset}"
IOREG="${IOREG:-/usr/sbin/ioreg}"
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
    enabled=0; interval=60; window=240; minbattery=20
    [ -r "$CONF" ] || return
    while IFS='=' read -r key value; do
        case "$key" in
            enabled)    enabled=$(num "$value" 0) ;;
            interval)   interval=$(num "$value" 60) ;;
            window)     window=$(num "$value" 240) ;;
            minbattery) minbattery=$(num "$value" 20) ;;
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

# Keep the Mac awake with the lid closed until the phone is done (or the cap).
receive_window() {
    local start now last
    start=$(date +%s)
    log "window open (max ${window}s)"
    "$PMSET" -a disablesleep 1 >/dev/null 2>&1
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
    if (( enabled )); then
        schedule_next
        # A jump in wall-clock time means the Mac was asleep and has just woken.
        if (( gap > 45 )) && lid_closed && (( $(idle_seconds) >= 30 )); then
            pct=$(num "$(battery_pct)" 100)
            if on_ac || (( pct >= minbattery )); then
                receive_window
            else
                log "battery at ${pct}%: skipping, back to sleep"
                "$PMSET" sleepnow >/dev/null 2>&1
            fi
            last_tick=$(date +%s)
        fi
    else
        unschedule
    fi
    [ -n "$ONE_SHOT" ] && exit 0
    sleep "$TICK"
done
