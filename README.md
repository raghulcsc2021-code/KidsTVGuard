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

## Android 10 TV Box (Non-Rooted) — Silent Background Cast & On-Demand Streaming
To run `tv-client` (`com.kidstvguard.tv`) automatically in the background without tapping **"Start now?"** every time and encode video only when your phone viewer connects:

1. Install the latest `tv-client-debug.apk` on your Android 10 TV Box.
2. Enable **Developer Options → USB / Network Debugging** on the TV box.
3. Run the one-time setup script from your computer:
   ```bash
   chmod +x scripts/setup-android10-box.sh
   ./scripts/setup-android10-box.sh <TV-BOX-IP>
   ```
   This script:
   - Grants `PROJECT_MEDIA allow` via `appops` (skips the "Start now?" dialog on most Android 10 TV boxes).
   - Adds `com.kidstvguard.tv` to the Doze/battery optimization whitelist so the service stays alive.
   - Enables the `AutoCastAccessibilityService` fallback (only clicks "Start now" when KidsTVGuard itself explicitly requests capture).
   - Launches the app once in auto-cast mode.

### How On-Demand Streaming Works
- On boot, `BootReceiver` starts `ScreenCastService` in lightweight standby mode on port `8080`.
- JPEG frame encoding is skipped whenever `activeViewers == 0` so the box stays idle.
- When you open the phone viewer and connect to `http://<TV-BOX-IP>:8080/stream`, live encoding starts automatically and stops again as soon as you close the viewer.
- Check `http://<TV-BOX-IP>:8080/status` to inspect `serverRunning`, `projectionActive`, and `activeViewers`.

