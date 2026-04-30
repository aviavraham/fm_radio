# FM Radio Streamer — Design Spec

## Overview

A system to receive FM radio broadcasts via RTL-SDR on Ubuntu and stream them to devices on the home LAN. Includes a web UI for station control, preset management, and FM band scanning with RDS metadata decoding.

## Architecture

Three components running on the Ubuntu host:

1. **Audio Pipeline** — `rtl_fm` demodulates FM → piped to `ffmpeg` for MP3 encoding → fed into Icecast
2. **Icecast Server** — receives encoded audio and serves it as an HTTP stream to LAN clients
3. **Control App** (Python/FastAPI) — web UI, REST API, process management for the audio pipeline

```
┌─────────────┐    raw PCM      ┌────────┐    MP3 stream    ┌─────────┐
│   rtl_fm    │ ──────────────► │ ffmpeg │ ──────────────► │ Icecast │
│ (demodulate)│      pipe       │(encode)│      pipe       │ (serve) │
└─────────────┘                 └────────┘                  └────┬────┘
                                                                 │
                                                          HTTP stream
                                                                 │
┌──────────────────┐                                    ┌────────▼────────┐
│  Control App     │ ── manages rtl_fm/ffmpeg ──►       │   Listeners     │
│  (FastAPI)       │                                    │ (browser, VLC,  │
│  - Web UI        │                                    │  HA, etc.)      │
│  - REST API      │                                    └─────────────────┘
│  - Presets       │
└──────────────────┘
```

## Audio Pipeline

- `rtl_fm` with `-M wbfm` for wideband FM (stereo) demodulation
- Output: raw PCM audio piped to `ffmpeg`
- `ffmpeg` encodes to MP3 (128kbps) and sends to Icecast via libshout/ezstream or ffmpeg's Icecast output (`-f mp3 icecast://...`)
- Switching stations kills the current `rtl_fm`/`ffmpeg` pipeline and restarts with the new frequency (~1-2 second gap)

## Station Presets

Stored in a JSON file (`stations.json`):

```json
{
  "presets": [
    {"name": "Galgalatz", "frequency": 91.8},
    {"name": "GLZ", "frequency": 102.3},
    {"name": "Kan Bet", "frequency": 95.5},
    {"name": "99FM", "frequency": 99.0}
  ],
  "default_station": "Galgalatz"
}
```

- Initial frequencies are center-region (Israel) best guesses
- User verifies and adjusts via the scan feature
- Editable through the web UI and REST API

## FM Band Scan with RDS

A dedicated scan mode that pauses the current stream and sweeps 87.5–108 MHz.

**Process:**
1. Stop current audio pipeline
2. Step through the FM band, dwelling on each detected signal
3. For each signal above the noise threshold, decode RDS data using `redsea`
4. Collect: frequency, signal strength, RDS PS (station name), PI (station ID), AF (alternative frequencies), RT (radio text)
5. Save results to `scan_results.json`
6. Resume the previously playing station (or stay stopped if nothing was playing)

**RDS fields captured:**
- PS (Programme Service) — station name (e.g., "GLGLTZ")
- PI (Programme Identification) — unique station ID
- AF (Alternative Frequencies) — other frequencies for the same station
- RT (Radio Text) — song/program info

**Duration:** ~2-3 minutes for a full sweep (longer than a signal-only scan due to RDS dwell time).

**Scan results stored in `scan_results.json`:**

```json
{
  "last_scan": "2026-04-28T18:30:00",
  "results": [
    {
      "frequency": 91.8,
      "signal_strength": -28.5,
      "rds": {
        "ps": "GLGLTZ",
        "pi": "1234",
        "af": [92.3, 97.2],
        "rt": "Now Playing: ..."
      }
    }
  ]
}
```

Users can review scan results in the web UI and add discovered stations to their presets.

## Web UI

Single-page app served by FastAPI. Plain HTML/CSS/JS, no framework.

**Layout:**

```
┌──────────────────────────────────────┐
│          FM Radio Streamer           │
├──────────────────────────────────────┤
│                                      │
│  Now Playing: Galgalatz (91.8 MHz)   │
│  Status: ● Streaming                 │
│                                      │
├──────────────────────────────────────┤
│  Presets:                            │
│  ┌────────────┐ ┌────────────┐       │
│  │ Galgalatz  │ │    GLZ     │       │
│  │  91.8 MHz  │ │ 102.3 MHz  │       │
│  └────────────┘ └────────────┘       │
│  ┌────────────┐ ┌────────────┐       │
│  │  Kan Bet   │ │   99FM     │       │
│  │  95.5 MHz  │ │  99.0 MHz  │       │
│  └────────────┘ └────────────┘       │
├──────────────────────────────────────┤
│  [Listen in Browser]                 │
│                                      │
│  [Scan FM Band]                      │
├──────────────────────────────────────┤
│  Manual Tune: [___.__] MHz  [Tune]   │
└──────────────────────────────────────┘
```

**Features:**
- Preset buttons — click to switch station, active one highlighted
- "Listen in Browser" — HTML5 `<audio>` element playing the Icecast stream
- "Scan FM Band" — triggers scan, shows results with signal strength and RDS info, option to save as preset
- Manual tune — enter any frequency
- Status indicator — current station, streaming state

## REST API

| Method | Endpoint | Description |
|--------|----------|-------------|
| `GET` | `/api/status` | Current station, frequency, streaming state |
| `GET` | `/api/presets` | List all preset stations |
| `POST` | `/api/presets` | Add a new preset |
| `DELETE` | `/api/presets/{name}` | Remove a preset |
| `POST` | `/api/tune` | Switch to a frequency `{"frequency": 91.8}` |
| `POST` | `/api/tune/{preset_name}` | Switch to a preset by name |
| `POST` | `/api/scan` | Start FM band scan with RDS decoding |
| `GET` | `/api/scan/results` | Get last scan results |
| `GET` | `/api/stream` | Redirect to Icecast stream URL |

## Storage

JSON files only, no database:
- `stations.json` — preset stations and default
- `scan_results.json` — last scan results with RDS data

## Deployment

- **Icecast:** installed via `apt install icecast2`, runs as its own systemd service
- **Control App + Pipeline:** custom systemd service (`fm-radio.service`), depends on Icecast
- Both start on boot, restart on failure
- LAN-only access (no internet-facing configuration)

## Dependencies

System packages:
- `rtl-sdr` — RTL-SDR drivers and `rtl_fm` tool
- `ffmpeg` — audio encoding
- `icecast2` — streaming server
- `redsea` — RDS decoder (installed from GitHub, built with cmake)

Python packages:
- `fastapi` — web framework
- `uvicorn` — ASGI server
- `pydantic` — data validation

## Israel-Specific Notes

- FM band: 87.5–108 MHz (standard)
- Stereo broadcast: use `rtl_fm -M wbfm`
- Initial preset frequencies based on center-region (Tel Aviv/Gush Dan) transmitters
- Actual best frequencies determined by user via scan feature
- RDS is broadcast by major Israeli stations
