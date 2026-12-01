import React, { useEffect, useState } from "react";
import { apiFetch } from "../api";

export default function HealthStatus() {
  const [status, setStatus] = useState(null);
  const [error, setError] = useState(null);

  useEffect(() => {
    apiFetch("/healthcheck/")
      .then((data) => setStatus(data))
      .catch((err) => setError(err.message));
  }, []);

  return (
    <div>
      <h3>API Status</h3>
      {error && <div className="alert alert-danger" role="alert">API unavailable: {error}</div>}
      {status && <pre data-testid="api-status">{JSON.stringify(status)}</pre>}
      {!status && !error && <p>Loading…</p>}
    </div>
  );
}
