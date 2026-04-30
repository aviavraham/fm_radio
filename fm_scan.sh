#!/bin/bash
# fm_scan.sh — Scan the FM broadcast band and find radio stations
#
# What it does:
#   1. Power scan — sweeps 87.5-108 MHz using rtl_power, measures signal
#      strength at each frequency, and identifies active stations by grouping
#      adjacent strong frequency bins.
#   2. RDS probe (optional, requires redsea) — tunes into each detected station
#      for ~15 seconds using rtl_fm, pipes the FM baseband through redsea to
#      decode RDS metadata: station name (PS) and alternative frequencies (AF).
#   3. Duplicate detection — if a station's RDS reports alternative frequencies
#      that also appear as detected stations, those are skipped during probing
#      to save time and avoid redundant dongle usage.
#   4. AF ranking — cross-references each station's alternative frequencies
#      against the power scan data and ranks them by signal strength, marking
#      any that are stronger than the current frequency.
#
# Usage: ./fm_scan.sh [start_freq] [end_freq] [gain]
#   start_freq  — lower bound (default: 87.5M)
#   end_freq    — upper bound (default: 108M)
#   gain        — tuner gain in dB (default: 50)
#
# Preconditions:
#   - RTL-SDR dongle connected and accessible (check with: rtl_test -t)
#   - rtl-sdr package installed (provides rtl_power, rtl_fm)
#       sudo apt install rtl-sdr
#   - (Optional) redsea for RDS decoding — station names, alternative frequencies
#       sudo apt install libsndfile1-dev libliquid-dev
#       git clone https://github.com/windytan/redsea.git
#       cd redsea && meson setup build && cd build && meson compile && sudo meson install
#   - No other process using the dongle while scanning (only one consumer at a time)

SCAN_FILE=$(mktemp /tmp/fm_scan.XXXXXX.csv)
STATIONS_FILE=$(mktemp /tmp/fm_stations.XXXXXX.txt)
POWER_INDEX=$(mktemp /tmp/fm_power_index.XXXXXX.txt)
RESULTS_CSV="$HOME/fm_stations_$(date +%Y%m%d_%H%M%S).csv"
FREQ_START="${1:-87.5M}"
FREQ_END="${2:-108M}"
BIN_SIZE="50k"
GAIN="${3:-50}"
DURATION="2m"
INTERVAL="10"
RDS_TIMEOUT=15
HAS_REDSEA=false

if command -v redsea &>/dev/null; then
    HAS_REDSEA=true
fi

echo "Scanning FM band ${FREQ_START} - ${FREQ_END} (gain: ${GAIN}, duration: ${DURATION})..."
if $HAS_REDSEA; then
    echo "RDS decoding enabled (redsea found)"
else
    echo "RDS decoding disabled (install redsea for station names)"
fi
echo "This takes about 2 minutes for power scan. Please wait."
echo ""

rtl_power -f "${FREQ_START}:${FREQ_END}:${BIN_SIZE}" -g "$GAIN" -i "$INTERVAL" -e "$DURATION" "$SCAN_FILE" 2>/dev/null

if [[ ! -s "$SCAN_FILE" ]]; then
    echo "Error: scan produced no data. Is the RTL-SDR dongle connected?"
    rm -f "$SCAN_FILE" "$STATIONS_FILE" "$POWER_INDEX"
    exit 1
fi

# Extract stations: average power per frequency bin, group adjacent bins, filter weak signals
awk -F',' '
{
    freq_start = $3 + 0
    bin_size = $5 + 0
    for (i = 7; i <= NF; i++) {
        freq = freq_start + (i - 7) * bin_size
        bin_freq = sprintf("%.1f", freq / 1000000)
        power = $i + 0
        sum[bin_freq] += power
        count[bin_freq]++
    }
}
END {
    for (f in sum) {
        avg = sum[f] / count[f]
        print f, avg
    }
}' "$SCAN_FILE" | sort -k1 -n | awk '
{
    freqs[NR] = $1
    powers[NR] = $2
    n = NR
}
END {
    for (i = 1; i <= n; i++) {
        if (powers[i] < -10) continue
        is_peak = 1
        for (j = 1; j <= n; j++) {
            if (j == i) continue
            diff = freqs[j] - freqs[i]
            if (diff < 0) diff = -diff
            if (diff < 0.25 && powers[j] > powers[i]) {
                is_peak = 0
                break
            }
        }
        if (is_peak) print freqs[i], powers[i]
    }
}' > "$STATIONS_FILE"

# Build a power index: average dB for every 0.1 MHz bin across the full scan
# Used later to look up signal strength of alternative frequencies
awk -F',' '
{
    freq_start = $3 + 0
    bin_size = $5 + 0
    for (i = 7; i <= NF; i++) {
        freq = freq_start + (i - 7) * bin_size
        bin_freq = sprintf("%.1f", freq / 1000000)
        sum[bin_freq] += ($i + 0)
        count[bin_freq]++
    }
}
END {
    for (f in sum) print f, sum[f] / count[f]
}' "$SCAN_FILE" > "$POWER_INDEX"

STATION_COUNT=$(wc -l < "$STATIONS_FILE")

if [[ "$STATION_COUNT" -eq 0 ]]; then
    echo "No stations found."
    rm -f "$SCAN_FILE" "$STATIONS_FILE" "$POWER_INDEX"
    exit 0
fi

echo "Found ${STATION_COUNT} stations in power scan."

# Grab RDS metadata for each station
declare -A rds_ps rds_af

if $HAS_REDSEA; then
    echo "Probing each station for RDS data (~${RDS_TIMEOUT}s per station)..."
    echo ""

    declare -A probed_freqs

    while read -r freq power; do
        if [[ -n "${probed_freqs[$freq]}" ]]; then
            printf "  Skipping %s MHz (already identified as AF of %s)\n" "$freq" "${probed_freqs[$freq]}"
            continue
        fi

        freq_hz="${freq}M"
        printf "  Probing %s MHz for RDS... " "$freq"

        rds_json=$(timeout "${RDS_TIMEOUT}" bash -c \
            "rtl_fm -f ${freq_hz} -M fm -s 171000 -A std -l 0 2>/dev/null | redsea -r 171000 -p" \
            2>/dev/null)

        ps=$(echo "$rds_json" | grep -oP '"ps"\s*:\s*"\K[^"]+' | tail -1 | xargs)
        [[ -z "$ps" ]] && ps=$(echo "$rds_json" | grep -oP '"partial_ps"\s*:\s*"\K[^"]+' | tail -1 | xargs)
        af=$(echo "$rds_json" | grep -oP '"alt_freqs"\s*:\s*\[\K[^\]]+' | head -1 | tr -d ' ')

        if [[ -n "$ps" ]]; then
            rds_ps["$freq"]="$ps"
            [[ -n "$af" ]] && rds_af["$freq"]="$af"
            echo "$ps"

            # Mark all AFs of this station so we skip them if they appear as separate stations
            if [[ -n "$af" ]]; then
                IFS=',' read -ra af_list <<< "$af"
                for af_freq in "${af_list[@]}"; do
                    af_clean=$(echo "$af_freq" | tr -d ' ')
                    probed_freqs["$af_clean"]="$ps ($freq MHz)"
                done
            fi
        else
            echo "(no RDS)"
        fi
    done < "$STATIONS_FILE"

    echo ""
fi

# Display results
echo "=== FM Stations Found ==="
echo ""

if $HAS_REDSEA; then
    printf "%-12s  %-18s  %-10s  %s\n" "Frequency" "Station" "Strength" "Signal"
    printf "%-12s  %-18s  %-10s  %s\n" "---------" "-------" "--------" "------"
else
    printf "%-12s  %-10s  %s\n" "Frequency" "Strength" "Signal"
    printf "%-12s  %-10s  %s\n" "---------" "--------" "------"
fi

# Read stations, sort by power, and display
sort -k2 -rn "$STATIONS_FILE" | awk -v has_rds="$HAS_REDSEA" '
BEGIN {
    min_p = 999; max_p = -999
    n = 0
}
{
    n++
    freqs[n] = $1
    powers[n] = $2
    if ($2 < min_p) min_p = $2
    if ($2 > max_p) max_p = $2
}
END {
    range = max_p - min_p
    if (range == 0) range = 1
    for (i = 1; i <= n; i++) {
        bar_len = int(((powers[i] - min_p) / range) * 30) + 1
        bar = ""
        for (b = 0; b < bar_len; b++) bar = bar "#"
        print freqs[i], powers[i], bar
    }
}' | while read -r freq power bar; do
    if $HAS_REDSEA; then
        ps="${rds_ps[$freq]:-—}"
        printf "%-12s  %-18s  %-10.1f  %s\n" "${freq} MHz" "$ps" "$power" "$bar"
    else
        printf "%-12s  %-10.1f  %s\n" "${freq} MHz" "$power" "$bar"
    fi
done

echo ""
echo "Found ${STATION_COUNT} stations"

if $HAS_REDSEA; then
    has_af=false
    for freq in "${!rds_af[@]}"; do
        if [[ -n "${rds_af[$freq]}" ]]; then
            has_af=true
            break
        fi
    done
    if $has_af; then
        echo ""
        echo "=== Alternative Frequencies (ranked by signal strength) ==="
        for freq in $(echo "${!rds_af[@]}" | tr ' ' '\n' | sort -n); do
            if [[ -n "${rds_af[$freq]}" ]]; then
                ps="${rds_ps[$freq]:-unknown}"
                echo ""
                printf "%-12s  %s\n" "${freq} MHz" "$ps"

                # Look up current freq power
                current_power=$(awk -v f="$freq" '$1 == f {print $2}' "$POWER_INDEX")
                printf "  %-10s  %-10s  %s\n" "Frequency" "Strength" ""
                printf "  %-10s  %-10s  %s\n" "---------" "--------" ""
                printf "  %-10s  %-10.1f  %s\n" "${freq}" "${current_power:--99}" "(current)"

                # Rank each AF by its power from the scan
                IFS=',' read -ra af_list <<< "${rds_af[$freq]}"
                for af in "${af_list[@]}"; do
                    af_clean=$(echo "$af" | tr -d ' ')
                    af_power=$(awk -v f="$af_clean" '$1 == f {print $2}' "$POWER_INDEX")
                    if [[ -n "$af_power" ]]; then
                        echo "$af_clean $af_power"
                    else
                        echo "$af_clean -99"
                    fi
                done | sort -k2 -rn | while read -r af_freq af_pow; do
                    label=""
                    if [[ -n "$current_power" ]] && awk "BEGIN{exit !($af_pow > $current_power)}" 2>/dev/null; then
                        label="<< stronger"
                    elif [[ "$af_pow" == "-99" ]]; then
                        label="(not in scan range)"
                    fi
                    printf "  %-10s  %-10.1f  %s\n" "$af_freq" "$af_pow" "$label"
                done
            fi
        done
    fi
fi

# Save results to CSV
echo "frequency,strength_db,station_name,alt_frequencies" > "$RESULTS_CSV"
sort -k2 -rn "$STATIONS_FILE" | while read -r freq power; do
    ps="${rds_ps[$freq]}"
    af="${rds_af[$freq]}"
    printf "%s,%.1f,%s,%s\n" "$freq" "$power" "$ps" "$af"
done >> "$RESULTS_CSV"

echo ""
echo "Results saved to: ${RESULTS_CSV}"

rm -f "$SCAN_FILE" "$STATIONS_FILE" "$POWER_INDEX"
