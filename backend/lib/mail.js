/**
 * Sends email through Resend's HTTP API (https://resend.com). Railway, like
 * many hosts, blocks outgoing SMTP, so an HTTP API is the dependable route.
 * Without RESEND_API_KEY the message is printed to the log instead, which is
 * enough to try verification and resets locally.
 */
export async function sendMail({ to, subject, text, html }) {
  const key = process.env.RESEND_API_KEY;
  if (!key) {
    console.log(`[mail not configured] to=${to} subject="${subject}"\n${text}`);
    return;
  }
  const res = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { authorization: `Bearer ${key}`, 'content-type': 'application/json' },
    body: JSON.stringify({ from: process.env.MAIL_FROM || 'Swoopsy <onboarding@resend.dev>', to: [to], subject, text, html }),
    signal: AbortSignal.timeout(10_000),
  });
  if (!res.ok) throw new Error(`mail send failed: ${res.status} ${(await res.text()).slice(0, 200)}`);
}

const esc = (s) => String(s).replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

function layout(title, body, link, button) {
  return `<!doctype html><html><body style="font-family:-apple-system,Segoe UI,Roboto,sans-serif;background:#f6f5fb;padding:32px">
<div style="max-width:480px;margin:auto;background:#fff;border-radius:20px;padding:32px">
<h1 style="font-size:22px;margin:0 0 12px">${esc(title)}</h1>
<p style="font-size:15px;line-height:1.5;color:#444">${body}</p>
<p style="margin:28px 0"><a href="${esc(link)}" style="background:#6b4eff;color:#fff;text-decoration:none;padding:12px 22px;border-radius:999px;font-weight:600">${esc(button)}</a></p>
<p style="font-size:13px;color:#888">If the button does not work, open this link:<br>${esc(link)}</p>
</div></body></html>`;
}

export function verifyEmail(name, link) {
  const hi = name ? `Hi ${name}, ` : '';
  return {
    subject: 'Confirm your email for Swoopsy',
    text: `${hi}confirm your email for Swoopsy by opening this link:\n\n${link}\n\nIf you did not sign up, ignore this email.`,
    html: layout('Confirm your email', `${esc(hi)}tap the button to confirm this is your email. If you did not sign up for Swoopsy, ignore this email.`, link, 'Confirm email'),
  };
}

export function resetEmail(link) {
  return {
    subject: 'Reset your Swoopsy password',
    text: `Someone asked to reset the password of your Swoopsy account. To choose a new one, open this link within an hour:\n\n${link}\n\nIf it was not you, ignore this email: your password stays the same.`,
    html: layout('Reset your password', 'Someone asked to reset your Swoopsy password. The link works for one hour. If it was not you, ignore this email: your password stays the same.', link, 'Choose a new password'),
  };
}
