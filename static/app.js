"use strict";

const $ = (selector) => document.querySelector(selector);

const STATUS = {
  pending: "en attente",
  provisioning: "en cours",
  online: "en ligne",
  failed: "échec",
  destroying: "suppression",
};

const LABELS = {
  flask: "Flask",
  django: "Django",
  node: "Node.js",
  laravel: "Laravel",
  static: "Site statique",
  vm: "VM",
  lxc: "LXC",
};

let deployments = [];
let logId = null;
let logTimer = null;

function escapeHtml(value) {
  return String(value).replace(/[&<>"']/g, (char) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#39;",
  })[char]);
}

async function api(path, options = {}) {
  const response = await fetch(path, {
    headers: { "Content-Type": "application/json" },
    ...options,
  });
  const data = await response.json().catch(() => ({}));
  if (!response.ok) {
    const error = new Error(data.error || `Erreur HTTP ${response.status}`);
    error.field = data.field;
    throw error;
  }
  return data;
}

async function loadSizes() {
  try {
    const config = await api("/api/config");
    $("#size").innerHTML = config.sizes
      .map((size) => `<option value="${size.value}">${escapeHtml(size.label)}</option>`)
      .join("");
  } catch (error) {
    showError(error.message);
  }
}

async function refresh() {
  try {
    deployments = (await api("/api/deployments")).deployments;
    render();
  } catch (error) {
    showError(error.message);
  }
}

function render() {
  const list = $("#appsList");
  if (!deployments.length) {
    list.innerHTML = '<p class="empty">Aucun déploiement pour l\'instant.</p>';
    return;
  }
  list.innerHTML = deployments
    .map((dep) => {
      const status = STATUS[dep.status] ? dep.status : "pending";
      const address = dep.url
        ? `<a href="${escapeHtml(dep.url)}" target="_blank" rel="noreferrer">${escapeHtml(dep.url)}</a>`
        : "<span>adresse en attente</span>";
      const deletable = dep.status === "online" || dep.status === "failed";
      return `
        <article>
          <div>
            <h3>${escapeHtml(dep.name)} <span class="status ${status}">${STATUS[status]}</span></h3>
            <p>
              ${escapeHtml(LABELS[dep.framework] || dep.framework)} ·
              ${LABELS[dep.machine_type] || dep.machine_type} ·
              ${escapeHtml(dep.branch)} ·
              ${address}
            </p>
          </div>
          <div class="actions">
            <button type="button" data-logs="${dep.id}">Journal</button>
            <button type="button" data-delete="${dep.id}" ${deletable ? "" : "disabled"}>Supprimer</button>
          </div>
        </article>`;
    })
    .join("");
}

function showError(message) {
  const box = $("#formError");
  box.textContent = message;
  box.hidden = false;
}

async function deploy(event) {
  event.preventDefault();
  const button = $("#deployBtn");
  const box = $("#formError");
  box.hidden = true;
  button.disabled = true;
  try {
    const dep = await api("/api/deploy", {
      method: "POST",
      body: JSON.stringify({
        repo: $("#repo").value.trim(),
        branch: $("#branch").value.trim() || "main",
        framework: $("#framework").value,
        machine_type: $("#machineType").value,
        size: $("#size").value || "small",
        name: $("#name").value.trim(),
      }),
    });
    $("#deployForm").reset();
    $("#branch").value = "main";
    await refresh();
    openLogs(dep.id);
  } catch (error) {
    showError(error.message);
    if (error.field) {
      const ids = { name: "name", repo: "repo", branch: "branch", framework: "framework", machine_type: "machineType", size: "size" };
      const element = document.getElementById(ids[error.field]);
      if (element) element.focus();
    }
  } finally {
    button.disabled = false;
  }
}

async function remove(depId) {
  const dep = deployments.find((item) => item.id === depId);
  if (!dep || !confirm(`Supprimer « ${dep.name} » ? La machine sera détruite.`)) return;
  try {
    await api(`/api/deployments/${depId}`, { method: "DELETE" });
    await refresh();
  } catch (error) {
    showError(error.message);
  }
}

async function loadLogs() {
  if (!logId) return;
  try {
    const data = await api(`/api/deployments/${logId}/logs?lines=400`);
    const pre = $("#modalLog");
    const atBottom = pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 40;
    pre.textContent = data.log || "(journal vide pour l'instant)";
    if (atBottom) pre.scrollTop = pre.scrollHeight;
  } catch (error) {
    $("#modalLog").textContent = error.message;
  }
}

async function openLogs(depId) {
  logId = depId;
  const dep = deployments.find((item) => item.id === depId);
  $("#modalTitle").textContent = dep ? `Journal — ${dep.name}` : "Journal";
  $("#modal").hidden = false;
  await loadLogs();
  clearInterval(logTimer);
  logTimer = setInterval(loadLogs, 2000);
}

function closeLogs() {
  logId = null;
  clearInterval(logTimer);
  $("#modal").hidden = true;
}

$("#deployForm").addEventListener("submit", deploy);
$("#modalClose").addEventListener("click", closeLogs);
$("#modal").addEventListener("click", (event) => {
  if (event.target.id === "modal") closeLogs();
});
document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") closeLogs();
});
document.addEventListener("click", (event) => {
  const logs = event.target.closest("[data-logs]");
  if (logs) return openLogs(logs.dataset.logs);
  const del = event.target.closest("[data-delete]");
  if (del && !del.disabled) remove(del.dataset.delete);
});

loadSizes();
refresh();
setInterval(refresh, 3000);
