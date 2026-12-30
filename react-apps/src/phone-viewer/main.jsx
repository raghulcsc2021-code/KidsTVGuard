import React, { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";

function PhoneViewerApp() {
  const [url, setUrl] = useState("http://192.168.1.50:8080");
  const [connected, setConnected] = useState(false);
  const [status, setStatus] = useState({
    safetyScore: 100,
    locked: false,
    brightnessPct: 0,
    blueLightPct: 0,
    timerRemainingSec: 0,
    summary: "Connect to TV to view live AI safety insights."
  });
  const [customMsg, setCustomMsg] = useState("Eye break time! Rest eyes for 5 minutes.");
  const [log, setLog] = useState("Ready.");

  const base = url.trim().replace(/\/+$/, "");

  useEffect(() => {
    if (!connected || !base) return;
    let active = true;
    const poll = async () => {
      try {
        const res = await fetch(`${base}/status`);
        const json = await res.json();
        if (active) setStatus((prev) => ({ ...prev, ...json }));
      } catch (_) {}
    };
    poll();
    const id = setInterval(poll, 2500);
    return () => {
      active = false;
      clearInterval(id);
    };
  }, [connected, base]);

  const sendCommand = async (query, okMsg) => {
    try {
      const res = await fetch(`${base}/command?${query}`);
      setLog(res.ok ? okMsg : `Command failed (HTTP ${res.status})`);
    } catch (e) {
      setLog(`Connection error: ${e.message}`);
    }
  };

  const remMin = Math.floor((status.timerRemainingSec || 0) / 60);
  const remSec = (status.timerRemainingSec || 0) % 60;

  return (
    <div className="container">
      <h1>KidsTVGuard Parent</h1>
      <p className="sub">React UI • Remote Live View • AI Safety Dashboard • TV Timer</p>

      <div className="card">
        <input
          type="text"
          value={url}
          onChange={(e) => setUrl(e.target.value)}
          placeholder="http://<TV-IP>:8080 or HTTPS relay URL"
        />
        <div className="row">
          <button
            className="blue"
            onClick={() => {
              setConnected(true);
              setLog(`Connecting to ${base}/stream`);
            }}
          >
            Connect Live
          </button>
          <button
            className="gray"
            onClick={() => {
              setConnected(false);
              setLog("Disconnected.");
            }}
          >
            Disconnect
          </button>
        </div>
      </div>

      <div className="card">
        <div className="stream-box">
          {connected ? (
            <img src={`${base}/stream`} alt="Live Android TV Screen Stream" />
          ) : (
            <span>Tap "Connect Live" to view TV screen stream</span>
          )}
        </div>
      </div>

      <div className="card">
        <div className={status.locked ? "score locked" : "score"}>
          AI Safety Score: {status.safetyScore} / 100 {status.locked ? "(LOCKED)" : ""}
        </div>
        <p style={{ fontSize: "13px", color: "#cbd5e1", marginTop: "4px" }}>
          {status.summary}
        </p>
        <div className="metrics">
          <span className="pill">Brightness: {status.brightnessPct}%</span>
          <span className="pill">Blue-light: {status.blueLightPct}%</span>
          {status.timerRemainingSec > 0 && (
            <span className="pill" style={{ color: "#fbbf24" }}>
              Timer: {remMin}m {remSec}s
            </span>
          )}
        </div>
      </div>

      <div className="card">
        <div style={{ fontSize: "13px", fontWeight: 700, marginBottom: "8px", color: "#e2e8f0" }}>
          TV Timer & Remote Controls
        </div>
        <div className="row" style={{ marginBottom: "8px" }}>
          <button
            className="amber"
            onClick={() => sendCommand("action=timer&minutes=15", "15m timer sent to TV.")}
          >
            15m Timer
          </button>
          <button
            className="amber"
            onClick={() => sendCommand("action=timer&minutes=30", "30m timer sent to TV.")}
          >
            30m Timer
          </button>
          <button
            className="red"
            onClick={() => sendCommand("action=stop", "Stop / Lock command sent.")}
          >
            Stop TV
          </button>
        </div>
        <div className="row" style={{ marginBottom: "10px" }}>
          <button
            className="green"
            onClick={() => sendCommand("action=start", "Start / Unlock command sent.")}
          >
            Start / Unlock TV
          </button>
          <button
            className="purple"
            onClick={() =>
              sendCommand(
                `action=message&text=${encodeURIComponent(customMsg)}`,
                "Break alert sent to TV."
              )
            }
          >
            Send Break Alert
          </button>
        </div>
        <input
          type="text"
          value={customMsg}
          onChange={(e) => setCustomMsg(e.target.value)}
          placeholder="Message to display on TV screen"
          style={{ marginBottom: 0 }}
        />
        <div className="log">{log}</div>
      </div>
    </div>
  );
}

createRoot(document.getElementById("root")).render(<PhoneViewerApp />);
