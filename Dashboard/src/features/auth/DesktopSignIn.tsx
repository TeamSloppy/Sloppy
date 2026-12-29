import React, { useState } from "react";
import type { CoreApi } from "../../shared/api/coreApi";
import { requestJson } from "../../shared/api/httpClient";

type Method = "Login" | "QR" | "Token";
type FormMode = "login" | "invite" | "recovery";
const methods: Method[] = ["Login", "QR", "Token"];

function sessionToken(session: { accessToken?: unknown } | null): string | null {
  const token = session?.accessToken;
  return typeof token === "string" && token.trim() ? token.trim() : null;
}

function pairingToken(link: string, server: string): string {
  const url = new URL(link.trim());
  if (url.protocol !== "sloppy:") throw new Error("Paste a Sloppy pairing link.");
  let target: string;
  let token: string | null;
  if (url.hostname === "pair") {
    const code = url.searchParams.get("code") || "";
    const payload = JSON.parse(new TextDecoder().decode(Uint8Array.from(
      atob(code.replace(/-/g, "+").replace(/_/g, "/")), (byte) => byte.charCodeAt(0)
    )));
    if (payload.version !== 1 || !(Date.parse(payload.expiresAt) > Date.now())) {
      throw new Error("This pairing link has expired. Get a new one in Settings → Connect Client.");
    }
    target = payload.url;
    token = payload.bootstrapToken;
  } else if (url.hostname === "connect") {
    const scheme = url.searchParams.get("scheme") || "http";
    const host = url.searchParams.get("host") || "";
    const port = url.searchParams.get("port") || "25101";
    target = `${scheme}://${host}:${port}`;
    token = url.searchParams.get("pairingToken");
  } else {
    throw new Error("Paste a Sloppy pairing link.");
  }
  if (new URL(target).origin !== new URL(server).origin) {
    throw new Error("This link belongs to another server. Choose that server first.");
  }
  if (typeof token !== "string" || !token.startsWith("slp_pair_")) throw new Error("Invalid pairing link.");
  return token;
}

export function DesktopSignIn({ api, server, identity, bootstrap, initialError, onAuthenticated }: {
  api: CoreApi;
  server: string;
  identity: boolean;
  bootstrap: boolean;
  initialError?: string;
  onAuthenticated: (token: string) => void;
}) {
  const [method, setMethod] = useState<Method>(identity ? "Login" : "Token");
  const [mode, setMode] = useState<FormMode>("login");
  const [error, setError] = useState(initialError || "");
  const [pending, setPending] = useState(false);
  const [canSubmit, setCanSubmit] = useState(false);
  const registering = bootstrap || mode === "invite";
  const recovery = method === "Login" && mode === "recovery" && !bootstrap;
  const title = method === "Login" && registering ? "Create Sloppy account" : recovery ? "Reset password" : "Sign in to Sloppy";

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (pending) return;
    const values = new FormData(event.currentTarget);
    const value = (key: string) => String(values.get(key) || "");
    const login = value("login").trim();
    const password = value("password");
    setError("");
    setPending(true);
    try {
      let token: string | null = null;
      if (method === "Token") {
        const supplied = value("token").trim();
        if (await api.validateDashboardAuthToken(supplied)) token = supplied;
      } else if (method === "QR") {
        const response = await requestJson<{ accessToken: string }>({
          path: "/v1/auth/device-pairing/redeem",
          method: "POST",
          body: { token: pairingToken(value("pairing"), server) }
        });
        if (response.ok) token = response.data?.accessToken || null;
      } else if (registering) {
        if (password !== value("confirmPassword")) throw new Error("Passwords don’t match.");
        const payload = { login, name: value("name").trim(), password };
        if (bootstrap) {
          token = sessionToken(await api.bootstrapIdentityAdmin(payload));
        } else {
          const response = await requestJson<{ accessToken: string }>({
            path: "/v1/auth/register", method: "POST", body: { ...payload, inviteToken: value("inviteToken").trim() }
          });
          if (response.ok) token = response.data?.accessToken || null;
        }
      } else if (recovery) {
        const code = value("recovery").trim();
        const secret = code.startsWith("slp_reset_") ? { resetToken: code } : { recoveryCode: code };
        token = sessionToken(await api.resetIdentityPassword({ login, newPassword: password, ...secret }));
      } else {
        token = sessionToken(await api.loginIdentityUser({ login, password }));
      }
      if (!token) throw new Error(method === "QR" ? "The pairing link was rejected or expired." : "Check your details and try again.");
      onAuthenticated(token);
    } catch (reason) {
      setError(reason instanceof URIError || reason instanceof SyntaxError || reason instanceof TypeError
        ? "Check the information you entered and try again."
        : reason instanceof Error ? reason.message : "Sign-in failed.");
    } finally {
      setPending(false);
    }
  }

  return <main className="desktop-auth-screen">
    <section className="desktop-auth-card" aria-labelledby="desktop-auth-title">
      <header>
        <span className="desktop-auth-logo" aria-hidden="true" />
        <h1 id="desktop-auth-title">{title}</h1>
        <p>{new URL(server).host}</p>
      </header>
      {!bootstrap && <div className="desktop-auth-methods" role="group" aria-label="Sign-in method">
        {methods.map((item) => <button key={item} type="button" aria-pressed={item === method} disabled={pending}
          onClick={() => {
            if (item === method && mode === "login") return;
            setMethod(item);
            setMode("login");
            setError("");
            setCanSubmit(false);
          }}>{item}</button>)}
      </div>}
      {bootstrap && <p className="desktop-auth-hint">Create the first Admin account for this Sloppy Core.</p>}
      <form onSubmit={submit} onInput={(event) => setCanSubmit(event.currentTarget.matches(":valid"))}>
        <fieldset disabled={pending} key={`${method}:${mode}`}>
          {method === "Token" ? <>
            <label><span className="visually-hidden">Dashboard access token</span>
              <input type="password" name="token" placeholder="Dashboard access token" autoComplete="off" required />
            </label>
            <p className="desktop-auth-hint">Use the dashboard token configured for this Sloppy Core.</p>
          </>
            : method === "QR" ? <>
              <p className="desktop-auth-hint">In Dashboard, open Settings → Connect Client and copy the short-lived link from the QR code.</p>
              <label><span className="visually-hidden">Pairing link</span>
                <input type="password" name="pairing" placeholder="Paste pairing link" spellCheck={false} autoComplete="off" required />
              </label>
            </> : <>
              {registering && <label>Name<input name="name" autoComplete="name" required /></label>}
              <label><span className="visually-hidden">Login</span><input name="login" placeholder="Login"
                autoComplete="username" autoCapitalize="none" spellCheck={false} required /></label>
              {recovery && <label>Recovery code or reset token<input type="password" name="recovery" autoComplete="off" required /></label>}
              <label><span className="visually-hidden">{recovery ? "New password" : "Password"}</span><input name="password"
                type="password" placeholder={recovery ? "New password" : "Password"}
                autoComplete={registering || recovery ? "new-password" : "current-password"} required /></label>
              {registering && <label>Confirm password<input name="confirmPassword" type="password" autoComplete="new-password" required /></label>}
              {mode === "invite" && <label>Invite token<input name="inviteToken" type="password" autoComplete="off" required /></label>}
            </>}
        </fieldset>
        {identity && method === "Login" && !bootstrap && <div className="desktop-auth-actions">
          {mode === "login" ? <>
            <button type="button" disabled={pending} onClick={() => { setMode("invite"); setError(""); setCanSubmit(false); }}>Create account with invite</button>
            <button type="button" disabled={pending} onClick={() => { setMode("recovery"); setError(""); setCanSubmit(false); }}>Reset password</button>
          </> : <button type="button" disabled={pending} onClick={() => { setMode("login"); setError(""); setCanSubmit(false); }}>Back to sign in</button>}
        </div>}
        {error && <p className="desktop-auth-error" role="alert">{error}</p>}
        <button className="desktop-auth-submit" type="submit" disabled={pending || !canSubmit}>
          {pending ? "Connecting…" : method === "Login" && registering ? "Create account" : recovery ? "Reset password" : "Sign in"}
        </button>
      </form>
      <button className="desktop-auth-change" type="button" onClick={() => window.sloppyDesktop?.chooseServer()}>
        Choose another server
      </button>
    </section>
  </main>;
}
