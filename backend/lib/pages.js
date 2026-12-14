// The two pages people reach from links in emails. Plain server-rendered
// HTML, so they work in any mail app's browser without loading the web app.

const esc = (s) => String(s).replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

export function page(title, body) {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>${esc(title)} · Swoopsy</title>
<style>
body{margin:0;font-family:-apple-system,Segoe UI,Roboto,sans-serif;background:#f6f5fb;color:#1c1b1f;display:flex;min-height:100vh;align-items:center;justify-content:center}
main{background:#fff;border-radius:24px;padding:32px;max-width:400px;width:calc(100% - 48px);box-shadow:0 4px 24px #0000000d}
h1{font-size:24px;margin:0 0 10px}p{line-height:1.5;color:#555}
input{width:100%;box-sizing:border-box;font:inherit;padding:14px 16px;border:1px solid #ccc;border-radius:14px;margin:6px 0}
button{width:100%;font:inherit;font-weight:600;padding:14px;border:0;border-radius:999px;background:#6b4eff;color:#fff;margin-top:14px;cursor:pointer}
.err{color:#b3261e}
</style></head><body><main>${body}</main></body></html>`;
}

export const message = (title, text, error = false) =>
  page(title, `<h1>${esc(title)}</h1><p${error ? ' class="err"' : ''}>${esc(text)}</p>`);

export function resetForm(token, error = '') {
  return page('Choose a new password', `<h1>Choose a new password</h1>
<p>Pick one with at least 8 characters. Every device will be signed out, so sign in again with the new password.</p>
${error ? `<p class="err">${esc(error)}</p>` : ''}
<form method="post" action="/auth/reset" autocomplete="on">
<input type="hidden" name="token" value="${esc(token)}">
<input type="password" name="password" placeholder="New password" minlength="8" required autocomplete="new-password">
<input type="password" name="confirm" placeholder="Repeat new password" minlength="8" required autocomplete="new-password">
<button type="submit">Save new password</button>
</form>`);
}
