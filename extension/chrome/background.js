const NOTICE_ICON = 'icons/icon128.png';

function notify(title, message) {
  chrome.notifications.create({
    type: 'basic',
    iconUrl: NOTICE_ICON,
    title,
    message,
  });
}

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg || msg.type !== 'onenote-screenshot') {
    return false;
  }
  handleScreenshot(msg)
    .then(sendResponse)
    .catch((err) => {
      const message = err && err.message ? err.message : String(err);
      notify('onenote 截图剪藏失败', message);
      sendResponse({ ok: false, error: message });
    });
  return true;
});

async function handleScreenshot(msg) {
  const config = await chrome.storage.local.get(['clipPort', 'clipToken']);
  const port = Number(config.clipPort);
  const base = `http://127.0.0.1:${
    Number.isInteger(port) && port >= 1024 && port <= 65535 ? port : 41190
  }`;
  const response = await fetch(`${base}/screenshot`, {
    method: 'POST',
    headers: {
      'X-Clip-Token': typeof config.clipToken === 'string' ? config.clipToken : '',
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(msg.payload || {}),
    signal: AbortSignal.timeout(180000),
  });
  const text = await response.text();
  let payload = null;
  try {
    payload = text ? JSON.parse(text) : null;
  } catch (err) {
    payload = null;
  }
  if (!response.ok) {
    throw new Error(
      payload && payload.error ? payload.error : `应用返回 HTTP ${response.status}`
    );
  }
  if (payload && payload.cancelled) {
    return { ok: true, cancelled: true };
  }
  if (payload && payload.notebookId) {
    await chrome.storage.local.set({ lastNotebookId: payload.notebookId });
  }
  notify(
    'onenote 截图剪藏',
    `已存入「${msg.notebookName || '笔记本'}」：${(payload && payload.title) || '无标题'}`
  );
  return { ok: true, payload };
}