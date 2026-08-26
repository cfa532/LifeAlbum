"use strict";

const sections = ["loading", "claim", "configure", "progress", "local-ready", "complete"];
const state = { claimed: false, status: null, poll: null };

function show(id) {
  for (const name of sections) document.getElementById(name).classList.toggle("hidden", name !== id);
}

function message(text) {
  const element = document.getElementById("message");
  element.textContent = text || "";
  element.classList.toggle("hidden", !text);
}

async function api(url, options = {}) {
  const response = await fetch(url, {
    ...options,
    headers: { "Content-Type": "application/json", ...(options.headers || {}) },
    credentials: "same-origin",
  });
  const reply = await response.json().catch(() => null);
  if (!response.ok || !reply?.success) {
    const error = new Error(reply?.error?.code || "lifedrive.setup.unavailable");
    error.code = reply?.error?.code;
    throw error;
  }
  return reply.data;
}

const friendly = {
  "lifedrive.setup.invalid_code": "That setup code was not accepted. Check the device label and try again.",
  "lifedrive.setup.too_many_attempts": "Too many attempts. Wait a few minutes, then try again.",
  "inoku.registry.invalid_username": "Use lowercase letters, numbers, or hyphens for your LifeDrive name.",
  "inoku.registry.enrollment_required": "Enter the registration code provided with your LifeDrive.",
  "lifedrive.setup.claim_required": "This setup session ended. Enter the one-time device code again.",
};

function explain(error) {
  return friendly[error?.code] || "LifeDrive could not complete that request. Please try again.";
}

function render(status) {
  state.status = status;
  if (status.claimed) state.claimed = true;
  message("");
  if (status.public_ready) {
    show("complete");
    const url = `https://${status.domain}/`;
    document.getElementById("open-drive").href = url;
    document.getElementById("drive-address").textContent = url;
    stopPolling();
    return;
  }
  if (status.phase === "running") {
    show("progress");
    const order = ["publishing", "creating_owner", "registering_address"];
    const current = order.indexOf(status.step);
    document.querySelectorAll(".steps li").forEach((item, index) => {
      item.classList.toggle("active", index === current);
      item.classList.toggle("done", current > index);
    });
    startPolling();
    return;
  }
  stopPolling();
  if (!state.claimed) return show("claim");
  if (status.local_ready && status.last_error) {
    show("local-ready");
    document.getElementById("local-error").textContent = status.last_error.message || "Your local drive is ready. The public address can be retried later.";
    return;
  }
  show("configure");
  document.getElementById("password-label").classList.toggle("hidden", !status.needs_password);
  document.getElementById("password-hint").classList.toggle("hidden", !status.needs_password);
  document.getElementById("registration-label").classList.toggle("hidden", status.registration_code_preloaded);
  if (status.owner_name) document.getElementById("username").value ||= status.username || status.owner_name;
}

async function refresh() {
  try { render(await api("/api/status")); }
  catch (error) { message(explain(error)); }
}

function startPolling() {
  if (!state.poll) state.poll = window.setInterval(refresh, 1200);
}

function stopPolling() {
  if (state.poll) window.clearInterval(state.poll);
  state.poll = null;
}

document.getElementById("claim-form").addEventListener("submit", async event => {
  event.preventDefault();
  message("");
  const button = event.currentTarget.querySelector("button");
  button.disabled = true;
  try {
    const status = await api("/api/claim", { method: "POST", body: JSON.stringify({ code: document.getElementById("setup-code").value.trim() }) });
    state.claimed = true;
    render(status);
  } catch (error) { message(explain(error)); }
  finally { button.disabled = false; }
});

document.getElementById("setup-form").addEventListener("submit", async event => {
  event.preventDefault();
  message("");
  const button = event.currentTarget.querySelector("button");
  button.disabled = true;
  try {
    const status = await api("/api/setup/start", {
      method: "POST",
      body: JSON.stringify({
        username: document.getElementById("username").value.trim().toLowerCase(),
        password: document.getElementById("password").value,
        registration_code: document.getElementById("registration-code").value.trim(),
      }),
    });
    document.getElementById("password").value = "";
    document.getElementById("registration-code").value = "";
    render(status);
  } catch (error) { message(explain(error)); }
  finally { button.disabled = false; }
});

document.getElementById("retry-address").addEventListener("click", () => {
  const status = { ...state.status, last_error: null };
  render(status);
});

refresh();
