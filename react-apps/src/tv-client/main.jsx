import React, { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";

function TvClientApp() {
  const [info, setInfo] = useState({
    ip: "127.0.0.1",
    port: 8080,
    code: "------",
    streaming: false,
    locked: false,
    status: "Idle - Ready to start Screen Guard",
    timerText: "No limit active",
    aiScore: 100,
    aiSummary: "AI Guard ready (Eye-strain, Bedtime & Safety Score)",
    message: "Messages from parent phone will appear here."
  });

  useEffect(() => {
    const syncFromNative = () => {
      if (window.AndroidBridge && window.AndroidBridge.getStateJson) {
        try {
          const parsed = JSON.parse(window.AndroidBridge.getStateJson());
          setInfo((prev) => ({ ...prev, ...parsed }));
        } catch (_) {}
      }
    };
    window.__updateTvState = (jsonStr) => {
      try {
        const parsed = typeof jsonStr === "string" ? JSON.parse(jsonStr) : jsonStr;
        setInfo((prev) => ({ ...prev, ...parsed }));
      } catch (_) {}
    };
    syncFromNative();
    const id = setInterval(syncFromNative, 1500);
    return () => clearInterval(id);
  }, []);

  const handleStart = () => {
    if (window.AndroidBridge && window.AndroidBridge.startCasting) {
      window.AndroidBridge.startCasting();
    } else {
      setInfo((p) => ({ ...p, streaming: true, status: "Preview mode active" }));
    }
  };

  const handleStop = () => {
    if (window.AndroidBridge && window.AndroidBridge.stopCasting) {
      window.AndroidBridge.stopCasting();
    } else {
      setInfo((p) => ({ ...p, streaming: false, status: "Stopped - Idle" }));
    }
  };

  const badgeClass = info.locked ? "badge locked" : info.streaming ? "badge" : "badge idle";
  const badgeText = info.locked ? "LOCKED" : info.streaming ? "LIVE" : "IDLE";

  return (
    <div className="container">
      <div className="header">
        <div>
          <h1 style={{ fontSize: "24px", fontWeight: 800 }}>KidsTVGuard TV</h1>
          <p style={{ color: "#94a3b8", fontSize: "13px" }}>
            React UI • Virtual Screen Cast • On-Device AI Safety
          </p>
        </div>
        <span className={badgeClass}>{badgeText}</span>
      </div>

      <div className="card">
        <div className="stat-label">Stream Endpoint (Enter on Parent Phone)</div>
        <div className="endpoint">http://{info.ip}:{info.port}</div>
        <div style={{ marginTop: "12px" }} className="stat-label">Pairing Code</div>
        <div className="code">{info.code}</div>
        <div style={{ color: info.locked ? "#f87171" : "#4ade80", fontWeight: 600, fontSize: "14px" }}>
          {info.status}
        </div>
      </div>

      <div className="card">
        <div className="stat-label">On-Device AI Safety Guard</div>
        <div className="grid">
          <div className="stat">
            <div className="stat-label">Safety Score</div>
            <div className="stat-val" style={{ color: info.aiScore >= 70 ? "#4ade80" : "#fbbf24" }}>
              {info.aiScore}/100
            </div>
          </div>
          <div className="stat">
            <div className="stat-label">TV Timer</div>
            <div className="stat-val" style={{ color: "#fbbf24", fontSize: "15px" }}>
              {info.timerText}
            </div>
          </div>
          <div className="stat">
            <div className="stat-label">Network</div>
            <div className="stat-val" style={{ color: "#38bdf8", fontSize: "15px" }}>
              Port {info.port}
            </div>
          </div>
        </div>
        <p style={{ marginTop: "12px", color: "#cbd5e1", fontSize: "13px" }}>{info.aiSummary}</p>
      </div>

      <div className="btn-row">
        <button className="btn-start" onClick={handleStart}>
          Start Screen Guard
        </button>
        <button className="btn-stop" onClick={handleStop}>
          Stop Screen Guard
        </button>
      </div>

      <div style={{ marginTop: "14px" }} className={info.locked ? "msg-box locked" : "msg-box"}>
        <strong>Parent Message:</strong> {info.message}
      </div>
    </div>
  );
}

createRoot(document.getElementById("root")).render(<TvClientApp />);
