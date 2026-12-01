// Single place for backend access.
//
// The original code called http://localhost:5050 from the browser, which only
// works on the developer's own machine. The UI now calls a relative "/api"
// path: in containers/Kubernetes the frontend's nginx proxies /api to the
// backend Service, and in local development the CRA dev server proxies it
// (see "proxy" in package.json). REACT_APP_API_BASE can override it at build time.
const API_BASE = (process.env.REACT_APP_API_BASE || "/api").replace(/\/$/, "");

export async function apiFetch(path, options = {}) {
  const response = await fetch(`${API_BASE}${path}`, {
    ...options,
    headers: { "Content-Type": "application/json", ...(options.headers || {}) },
  });

  if (!response.ok) {
    let message = `${response.status} ${response.statusText}`;
    try {
      const body = await response.json();
      if (body?.error) message = body.details ? `${body.error}: ${body.details.join(", ")}` : body.error;
    } catch {
      /* non-JSON error body */
    }
    const error = new Error(message);
    error.status = response.status;
    throw error;
  }

  if (response.status === 204) return null;
  return response.json();
}
