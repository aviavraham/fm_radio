# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

FM radio scanner and streaming tool using RTL-SDR hardware on Ubuntu. The RTL-SDR dongle runs on a remote host (192.168.1.174, user: aviavraham), not the local development machine.

## Architecture

### fm_scan.sh — FM band scanner
1. Sweeps FM band (87.5–108 MHz) with `rtl_power` to detect stations by signal strength
2. Parses `rtl_power` CSV output — each row contains multiple power readings per frequency bin (not one per row)
3. Uses peak detection to find stations: local maxima above -10 dB within a 0.25 MHz window
4. Optionally probes each station with `rtl_fm` + `redsea` for RDS metadata (station name, alternative frequencies)
5. Deduplicates stations whose frequencies appear as AFs of already-probed stations
6. Saves results to a timestamped CSV file (`~/fm_stations_YYYYMMDD_HHMMSS.csv`)

### play_fm.sh — FM player (on remote host)
Plays a given FM frequency through the host's speakers using `rtl_fm` + `aplay`.

### rds_scan.sh — Brute-force RDS scanner (on remote host)
Steps through the FM band at 0.1 MHz (Israeli/ITU Region 1 standard), probing each frequency for RDS station names. Slower than `fm_scan.sh` but more reliable for RDS capture.

## Remote Host

- **Host:** 192.168.1.174
- **User:** aviavraham
- **Auth:** SSH key (no password)
- **RTL-SDR:** Realtek RTL2838UHIDIR
- **OS:** Ubuntu 25.10

## Dependencies (on the RTL-SDR host)

- **rtl-sdr** (required): provides `rtl_power`, `rtl_fm`, `rtl_test`
- **redsea** v1.3.1 (optional): RDS decoder, uses `-r 171000 -p` flags (not `--input-bits`/`--samplerate`)
- **sox** (optional): provides `play` command for audio playback

## Running

```bash
# Copy and run on remote host
scp fm_scan.sh aviavraham@192.168.1.174:~/
ssh aviavraham@192.168.1.174 './fm_scan.sh'

# Custom range and gain
./fm_scan.sh 88M 107M 40
```

## Known Issues

- RDS capture via `timeout` + command substitution is unreliable — `timeout` kills the pipeline before buffered output is flushed. The brute-force `rds_scan.sh` (line-by-line reading) works more reliably.
- Only one process can use the RTL-SDR dongle at a time. Stale `rtl_fm` processes cause `usb_claim_interface error -6`.
- FM frequencies use 0.1 MHz spacing (Israeli/ITU Region 1 standard).

No build step, no tests, no linting — standalone bash scripts.
