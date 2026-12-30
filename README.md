# KidsTVGuard

Parental control & kids TV screen-monitoring suite with **two Android apps**:
1. **`tv-client`** (`com.kidstvguard.tv`) — Android TV / TV Box client app.
2. **`phone-viewer`** (`com.kidstvguard.phone`) — Android Phone parent dashboard app.

## Features
- **Live Virtual Screen Casting**: Uses Android `MediaProjection` to capture the TV screen and stream it live as MJPEG (`/stream`) over your network.
- **Any-Network Ready**: Connect directly over LAN (`http://<TV-IP>:8080`) or point to a secure HTTPS tunnel / relay URL (e.g. Cloudflare Tunnel, Tailscale, or WebRTC relay) to view from any Wi-Fi or mobile network.
- **TV Timer & Remote Control**:
  - `15m Timer` / `30m Timer` countdown with automatic lock on expiry.
  - `Stop TV` / `Start / Unlock TV` remote controls.
  - `Send Break Alert` to display friendly messages on the TV screen.
- **On-Device AI Guard Engine (`AiGuardEngine`)**:
  - **Safety Score (0–100)** computed locally without uploading private video frames.
  - **Eye-Strain Risk** estimation (brightness, blue-light ratio, and continuous watch duration).
  - **Bedtime Alert** (late-night viewing detection between 9 PM and 6 AM).
  - **Rapid Scene-Change Detector** (flags over-stimulating rapid flashes/cuts).

## Downloading APKs from GitHub Actions
Every push to `main` automatically runs [`.github/workflows/build-apk.yml`](.github/workflows/build-apk.yml) and uploads two downloadable artifacts:
- `kidstvguard-tv-client-apk` (`tv-client-debug.apk`)
- `kidstvguard-phone-viewer-apk` (`phone-viewer-debug.apk`)

Go to the **Actions** tab → click the latest workflow run → download both APKs from **Artifacts**.

## Build Locally
```bash
gradle :tv-client:assembleDebug :phone-viewer:assembleDebug --no-daemon
```
