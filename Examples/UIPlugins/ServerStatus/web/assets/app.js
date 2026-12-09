(() => {
  const status = document.getElementById('status');
  const version = document.getElementById('version');
  const updated = document.getElementById('updated');
  const button = document.getElementById('refresh');
  const tokens = ['bg', 'fg', 'muted', 'border', 'accent'];
  let pending = null;

  function unavailable() {
    status.textContent = 'No connection to Core';
    version.textContent = '—';
    updated.textContent = '—';
  }

  function request(method) {
    if (pending) return;
    if (parent === window) {
      unavailable();
      return;
    }
    const id = Array.from(crypto.getRandomValues(new Uint32Array(4)), (n) => n.toString(16).padStart(8, "0")).join("");
    button.disabled = true;
    const timeout = setTimeout(() => {
      pending = null;
      button.disabled = false;
      unavailable();
    }, 5000);
    pending = { id, timeout };
    parent.postMessage({ type: 'sloppy.plugin.request', id, method }, '*');
  }

  window.addEventListener('message', ({ source, data }) => {
    if (source !== parent || parent === window || !data || typeof data !== 'object') return;
    if (data.type === 'sloppy.plugin.theme') {
      for (const token of tokens) {
        const value = data.tokens?.[token];
        if (typeof value === 'string' && /^#[\da-f]{6}$/i.test(value)) {
          document.documentElement.style.setProperty(`--plugin-${token}`, value);
        }
      }
      return;
    }
    if (data.type !== 'sloppy.plugin.response' || !pending || data.id !== pending.id) return;
    clearTimeout(pending.timeout);
    pending = null;
    button.disabled = false;
    const health = data.result;
    const snapshot = health?.snapshot ?? health;
    if (data.error || !health) {
      unavailable();
      return;
    }
    status.textContent = health.stale ? 'Snapshot is stale' : (['ok', 'running'].includes(snapshot.status) ? 'Core is online' : 'Core status unavailable');
    version.textContent = typeof snapshot.version === 'string' ? snapshot.version : '—';
    const date = typeof snapshot.updatedAt === 'string' ? new Date(snapshot.updatedAt) : null;
    updated.textContent = date && Number.isFinite(date.getTime()) ? date.toLocaleString() : '—';
  });

  button.addEventListener('click', () => request('health.refresh'));
  request('health.get');
})();
