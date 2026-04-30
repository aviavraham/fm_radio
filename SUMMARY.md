# FM Radio Scanner — Project Summary

## Goal

Build a CLI tool to scan the FM broadcast band using an RTL-SDR dongle, detect active stations, and report signal strength and RDS metadata.

## What We Built

### `fm_scan.sh`

A bash script that scans the FM spectrum (87.5–108 MHz) and produces a ranked report of stations.

### How It Works

1. **Power scan** — Uses `rtl_power` to sweep the FM band in 50 kHz steps over ~2 minutes, measuring signal power at each frequency. Groups adjacent strong bins into stations and filters out weak signals (below -30 dB).

2. **RDS probe** — If `redsea` is installed, tunes into each detected station for ~15 seconds using `rtl_fm` and decodes RDS data to extract station name (PS) and alternative frequencies (AF).

3. **Duplicate detection** — When a station reports AFs, those frequencies are marked so they get skipped if they also appear as separate detected stations. Avoids redundant probing.

4. **AF ranking** — Cross-references each station's alternative frequencies against the power scan data and ranks them by signal strength. Flags any AF that has a stronger signal than the current frequency.

### Usage

```bash
./fm_scan.sh [start_freq] [end_freq] [gain]

# Examples
./fm_scan.sh                    # Full FM band, default gain
./fm_scan.sh 88M 107M 40       # Custom range and gain
```

### Dependencies

| Package   | Required | Purpose                          | Install                          |
|-----------|----------|----------------------------------|----------------------------------|
| rtl-sdr   | Yes      | `rtl_power` and `rtl_fm` tools   | `sudo apt install rtl-sdr`       |
| redsea    | No       | RDS decoding (station names, AF) | Build from source (see script)   |

### Sample Output

```
=== FM Stations Found ===

Frequency     Station             Strength    Signal
---------     -------             --------    ------
101.5 MHz     GLZ FM              -8.2        ###############################
99.3 MHz      KAN BET             -12.1       #########################
104.7 MHz     RADIUS 100          -15.4       ####################

=== Alternative Frequencies (ranked by signal strength) ===

101.5 MHz     GLZ FM
  Frequency   Strength
  ---------   --------
  101.5       -8.2       (current)
  97.8        -6.1       << stronger
  93.0        -14.3
```
