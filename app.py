"""PaaS Proxmox : interface web et API."""
import base64
import hmac
import ipaddress
import json
import os
import re
import ssl
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

from flask import Flask, Response, jsonify, request, send_from_directory

from deploy import Deployer

BASE = Path(__file__).resolve().parent

FRAMEWORKS = {
    "django": "Django",
    "flask": "Flask",
    "node": "Node.js",
    "laravel": "Laravel",
    "static": "Site statique",
}

MACHINE_TYPES = {
    "vm": "Machine virtuelle (VM)",
    "lxc": "Conteneur LXC",
}

SIZES = {
    "small": {"label": "Petite — 1 vCPU / 1 Go / 10 Go", "cores": 1, "memory": 1024, "disk": 10},
    "medium": {"label": "Moyenne — 2 vCPU / 2 Go / 20 Go", "cores": 2, "memory": 2048, "disk": 20},
    "large": {"label": "Grande — 4 vCPU / 4 Go / 40 Go", "cores": 4, "memory": 4096, "disk": 40},
}

NAME_RE = re.compile(r"^[a-z][a-z0-9-]{2,23}$")
REPO_RE = re.compile(r"^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
BRANCH_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/-]{0,59}$")


def env(name, default=""):
    value = os.environ.get(name)
    return default if not value else value


class ConfigError(RuntimeError):
    pass


class Config:
    def __init__(self):
        self.host = env("PAAS_HOST", "127.0.0.1")
        self.port = int(env("PAAS_PORT", "5000"))
        self.auth_user = env("PAAS_AUTH_USER")
        self.auth_password = env("PAAS_AUTH_PASSWORD")

        self.endpoint = env("PROXMOX_ENDPOINT", "https://192.168.111.157:8006/")
        self.api_token = env("PROXMOX_API_TOKEN")
        self.insecure = env("PROXMOX_INSECURE", "1") == "1"
        self.node = env("PROXMOX_NODE", "pve")
        self.storage = env("PVE_STORAGE", "local-lvm")
        self.vm_template_id = int(env("PVE_VM_TEMPLATE_ID", "9000"))
        self.lxc_storage = env("PVE_LXC_STORAGE", "local-lvm")
        self.lxc_template = env(
            "PVE_LXC_TEMPLATE", "local:vztmpl/ubuntu-24.04-paas_amd64.tar.zst"
        )
        # Ubuntu 24.04 (systemd-networkd) ne monte pas eth0 sur PVE 9 sans
        # nesting : l'IP ne serait jamais appliquée. PAAS_LXC_NESTING=0 le coupe.
        self.lxc_nesting = env("PAAS_LXC_NESTING", "1") != "0"

        self.bridge = env("PVE_BRIDGE", "vmbr0")
        self.gateway = env("PVE_GATEWAY", "192.168.111.1")
        self.dns = env("PVE_DNS", "192.168.111.1")
        self.cidr = int(env("PVE_CIDR", "24"))
        self.ip_pool = env("PAAS_IP_POOL", "192.168.111.100-192.168.111.127")

        self.ssh_user = env("PVE_SSH_USER", "ubuntu")
        self.ssh_public_key = env("PVE_SSH_PUBLIC_KEY")
        self.ssh_private_key = env("PVE_SSH_PRIVATE_KEY")

        self.terraform_bin = env("TERRAFORM_BIN", "terraform")
        self.data_dir = Path(env("PAAS_DATA_DIR", str(BASE / "data"))).resolve()
        self.templates_dir = BASE / "terraform"
        self.static_dir = BASE / "static"
        self.scripts_dir = self.templates_dir / "scripts"

    def require_runtime(self):
        missing = [
            name
            for name, value in (
                ("PROXMOX_API_TOKEN", self.api_token),
                ("PVE_SSH_PUBLIC_KEY", self.ssh_public_key),
                ("PVE_SSH_PRIVATE_KEY", self.ssh_private_key),
            )
            if not value
        ]
        if missing:
            raise ConfigError("variables manquantes : " + ", ".join(missing))
        for path in (self.ssh_public_key, self.ssh_private_key):
            if not Path(path).expanduser().is_file():
                raise ConfigError(f"clé SSH introuvable : {path}")

    def public_dict(self):
        return {
            "node": self.node,
            "storage": self.storage,
            "bridge": self.bridge,
            "ip_pool": self.ip_pool,
            "endpoint": self.endpoint,
        }


def _ssl_context(cfg):
    if not cfg.insecure:
        return None
    context = ssl.create_default_context()
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    return context


def proxmox_get(cfg, path, timeout=8):
    """GET /api2/json<path> avec le jeton du .env."""
    url = cfg.endpoint.rstrip("/") + "/api2/json" + path
    request = urllib.request.Request(
        url, headers={"Authorization": f"PVEAPIToken={cfg.api_token}"}
    )
    with urllib.request.urlopen(
        request, timeout=timeout, context=_ssl_context(cfg)
    ) as response:
        return json.loads(response.read().decode("utf-8")).get("data")


TOKEN_RE = re.compile(r"^[^@\s]+@[^!\s]+![^=\s]+=.+$")


def preflight(cfg):
    """Vérifie endpoint, jeton, nœud et templates avant tout Terraform.

    Sans ce contrôle, un jeton refusé ou un template absent se lisaient comme
    une erreur Terraform ; ici chaque point est nommé avec le correctif.
    """
    checks = []

    def add(label, ok, detail="", scope="common"):
        checks.append(
            {"label": label, "ok": bool(ok), "detail": detail, "scope": scope}
        )
        return bool(ok)

    well_formed = bool(TOKEN_RE.match(cfg.api_token))
    if not add(
        "Jeton au bon format",
        well_formed,
        "user@realm!tokenid=secret"
        if well_formed
        else "attendu user@realm!tokenid=secret — bash setup-proxmox.sh",
    ):
        return {"ok": False, "checks": checks}

    try:
        version = proxmox_get(cfg, "/version") or {}
    except urllib.error.HTTPError as exc:
        reason = "jeton refusé" if exc.code in (401, 403) else f"HTTP {exc.code}"
        add("Endpoint et jeton", False, f"{cfg.endpoint} — {reason}")
        return {"ok": False, "checks": checks}
    except Exception as exc:
        add("Endpoint joignable", False, f"{cfg.endpoint} — {exc}")
        return {"ok": False, "checks": checks}
    add("Endpoint et jeton", True, f"Proxmox VE {version.get('version', '?')}")

    try:
        nodes = [item.get("node") for item in proxmox_get(cfg, "/nodes") or []]
    except Exception as exc:
        add("Nœuds lisibles", False, str(exc))
        return {"ok": False, "checks": checks}
    if not add(f"Nœud {cfg.node}", cfg.node in nodes, "nœuds : " + ", ".join(nodes)):
        return {"ok": False, "checks": checks}

    try:
        images = proxmox_get(cfg, f"/nodes/{cfg.node}/qemu") or []
    except Exception as exc:
        add("Template VM", False, f"liste des VM illisible — {exc}", "vm")
    else:
        template = next(
            (item for item in images if item.get("vmid") == cfg.vm_template_id), None
        )
        if template is None:
            add(
                "Template VM",
                False,
                f"VMID {cfg.vm_template_id} absent — bash terraform/scripts/build_vm_template.sh",
                "vm",
            )
        elif not template.get("template"):
            add(
                "Template VM",
                False,
                f"VMID {cfg.vm_template_id} n'est pas un template — qm template {cfg.vm_template_id}",
                "vm",
            )
        else:
            add("Template VM", True, f"VMID {cfg.vm_template_id}", "vm")

    storage, _, _ = cfg.lxc_template.partition(":")
    try:
        contents = (
            proxmox_get(
                cfg, f"/nodes/{cfg.node}/storage/{storage}/content?content=vztmpl"
            )
            or []
        )
    except Exception as exc:
        add("Template LXC", False, f"{storage} illisible — {exc}", "lxc")
    else:
        volumes = [item.get("volid") for item in contents]
        found = cfg.lxc_template in volumes
        add(
            "Template LXC",
            found,
            cfg.lxc_template
            if found
            else f"{cfg.lxc_template} absent — bash terraform/scripts/build_lxc_template.sh",
            "lxc",
        )

    try:
        stores = [
            item.get("storage")
            for item in proxmox_get(cfg, f"/nodes/{cfg.node}/storage") or []
        ]
        if cfg.lxc_storage not in stores:
            add(
                "Stockage LXC",
                False,
                f"{cfg.lxc_storage} absent (storage : {', '.join(stores)})",
                "lxc",
            )
        else:
            status = (
                proxmox_get(cfg, f"/nodes/{cfg.node}/storage/{cfg.lxc_storage}/status")
                or {}
            )
            free = int(status.get("avail") or 0) // (1024**3)
            add(
                "Stockage LXC",
                free >= 10,
                f"{cfg.lxc_storage} : {free} Go libres",
                "lxc",
            )
    except Exception as exc:
        add("Stockage LXC", False, str(exc), "lxc")

    return {"ok": all(item["ok"] for item in checks), "checks": checks}


class ValidationError(ValueError):
    def __init__(self, message, field=None):
        super().__init__(message)
        self.field = field


def _required(data, key):
    value = data.get(key)
    if not isinstance(value, str) or not value.strip():
        raise ValidationError(f"Le champ « {key} » est obligatoire.", key)
    return value.strip()


def validate(data):
    name = _required(data, "name")
    if not NAME_RE.match(name):
        raise ValidationError(
            "Nom invalide : 3 à 24 caractères, minuscules, chiffres et tirets, "
            "commençant par une lettre.",
            "name",
        )

    repo = _required(data, "repo").rstrip("/")
    if repo.endswith(".git"):
        repo = repo[:-4]
    if not REPO_RE.match(repo):
        raise ValidationError(
            "URL invalide : seule la forme https://github.com/utilisateur/projet est acceptée.",
            "repo",
        )

    branch = (data.get("branch") or "main").strip()
    if not BRANCH_RE.match(branch) or ".." in branch:
        raise ValidationError("Nom de branche invalide.", "branch")

    framework = (data.get("framework") or "").strip().lower()
    if framework not in FRAMEWORKS:
        raise ValidationError("Framework inconnu : " + ", ".join(sorted(FRAMEWORKS)), "framework")

    machine_type = (data.get("machine_type") or "").strip().lower()
    if machine_type not in MACHINE_TYPES:
        raise ValidationError("Type de machine inconnu (vm ou lxc).", "machine_type")

    size = (data.get("size") or "small").strip().lower()
    if size not in SIZES:
        raise ValidationError("Taille inconnue (small, medium, large).", "size")

    profile = SIZES[size]
    return {
        "name": name,
        "repo": repo,
        "branch": branch,
        "framework": framework,
        "machine_type": machine_type,
        "size": size,
        "cores": profile["cores"],
        "memory": profile["memory"],
        "disk": profile["disk"],
    }


class Store:
    def __init__(self, path):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.lock = threading.RLock()
        if not self.path.is_file():
            self.write({"deployments": {}})

    def read(self):
        try:
            with self.path.open("r", encoding="utf-8") as handle:
                data = json.load(handle)
        except (FileNotFoundError, json.JSONDecodeError):
            data = {"deployments": {}}
        data.setdefault("deployments", {})
        return data

    def write(self, data):
        tmp = self.path.with_suffix(".tmp")
        with tmp.open("w", encoding="utf-8") as handle:
            json.dump(data, handle, indent=2, ensure_ascii=False)
        os.replace(tmp, self.path)

    def create(self, payload, ip):
        with self.lock:
            data = self.read()
            dep_id = uuid.uuid4().hex[:10]
            now = time.time()
            dep = {
                "id": dep_id,
                **payload,
                "ip": ip,
                "status": "pending",
                "url": "",
                "error": "",
                "created_at": now,
                "updated_at": now,
            }
            data["deployments"][dep_id] = dep
            self.write(data)
            return dep

    def get(self, dep_id):
        with self.lock:
            return self.read()["deployments"].get(dep_id)

    def update(self, dep_id, **fields):
        with self.lock:
            data = self.read()
            dep = data["deployments"].get(dep_id)
            if dep is None:
                return None
            dep.update(fields)
            dep["updated_at"] = time.time()
            self.write(data)
            return dep

    def list(self):
        with self.lock:
            items = [d for d in self.read()["deployments"].values() if d["status"] != "deleted"]
        return sorted(items, key=lambda item: item["created_at"], reverse=True)

    def used_ips(self):
        return {dep["ip"] for dep in self.list() if dep.get("ip")}


class PoolExhausted(RuntimeError):
    pass


def allocate_ip(cfg, store):
    start, _, end = cfg.ip_pool.partition("-")
    first = ipaddress.IPv4Address(start.strip())
    last = ipaddress.IPv4Address(end.strip() or start.strip())
    used = store.used_ips()
    for value in range(int(first), int(last) + 1):
        address = str(ipaddress.IPv4Address(value))
        if address not in used and address not in {cfg.gateway, cfg.dns}:
            return address
    raise PoolExhausted(f"Plus aucune adresse libre dans le pool {cfg.ip_pool}.")


cfg = Config()
store = Store(cfg.data_dir / "deployments.json")
deployer = Deployer(cfg, store)

app = Flask(__name__, static_folder=None)
app.json.sort_keys = False


@app.before_request
def require_auth():
    if not cfg.auth_user:
        return None
    header = request.headers.get("Authorization", "")
    if header.startswith("Basic "):
        try:
            decoded = base64.b64decode(header[6:]).decode("utf-8")
        except Exception:
            decoded = ""
        user, _, password = decoded.partition(":")
        if hmac.compare_digest(user, cfg.auth_user) and hmac.compare_digest(
            password, cfg.auth_password
        ):
            return None
    return Response(
        "Authentification requise",
        401,
        {"WWW-Authenticate": 'Basic realm="PaaS Proxmox"'},
    )


@app.get("/")
def index():
    return send_from_directory(cfg.static_dir, "index.html")


@app.get("/app.js")
def frontend_js():
    return send_from_directory(cfg.static_dir, "app.js")


@app.get("/styles.css")
def frontend_css():
    return send_from_directory(cfg.static_dir, "styles.css")


@app.get("/api/config")
def api_config():
    return jsonify(
        {
            "frameworks": [{"value": k, "label": v} for k, v in FRAMEWORKS.items()],
            "machine_types": [{"value": k, "label": v} for k, v in MACHINE_TYPES.items()],
            "sizes": [{"value": k, "label": v["label"]} for k, v in SIZES.items()],
            "cluster": cfg.public_dict(),
        }
    )


@app.get("/api/preflight")
def api_preflight():
    return jsonify(preflight(cfg))


@app.get("/api/health")
def api_health():
    deployments = store.list()
    busy = sum(1 for dep in deployments if deployer.is_busy(dep["id"]))
    return jsonify({"ok": True, "deployments": len(deployments), "running": busy})


@app.post("/api/deploy")
def api_deploy():
    payload = request.get_json(silent=True)
    try:
        clean = validate(payload if isinstance(payload, dict) else {})
    except ValidationError as exc:
        return jsonify({"error": str(exc), "field": exc.field}), 400

    if any(dep["name"] == clean["name"] for dep in store.list()):
        return jsonify({"error": f"Un déploiement nommé « {clean['name']} » existe déjà."}), 409

    # Le nœud est vérifié avant de réserver une IP : l'erreur est nommée ici
    # plutôt que d'apparaître plus tard comme un échec Terraform dans le journal.
    state = preflight(cfg)
    blocking = [
        item
        for item in state["checks"]
        if not item["ok"] and item["scope"] in ("common", clean["machine_type"])
    ]
    if blocking:
        return (
            jsonify(
                {
                    "error": "Nœud Proxmox non prêt : "
                    + " ; ".join(
                        f"{item['label']} — {item['detail']}" for item in blocking
                    ),
                    "preflight": state,
                }
            ),
            400,
        )

    try:
        ip = allocate_ip(cfg, store)
    except PoolExhausted as exc:
        return jsonify({"error": str(exc)}), 507

    dep = store.create(clean, ip)
    deployer.start(dep["id"])
    return jsonify(dep), 202


@app.get("/api/deployments")
def api_deployments():
    return jsonify({"deployments": store.list()})


@app.get("/api/deployments/<dep_id>")
def api_deployment(dep_id):
    dep = store.get(dep_id)
    if dep is None:
        return jsonify({"error": "Déploiement inconnu."}), 404
    return jsonify(dep)


@app.get("/api/deployments/<dep_id>/logs")
def api_logs(dep_id):
    if store.get(dep_id) is None:
        return jsonify({"error": "Déploiement inconnu."}), 404
    try:
        lines = min(max(int(request.args.get("lines", 200)), 10), 2000)
    except ValueError:
        lines = 200
    return jsonify({"id": dep_id, "log": deployer.read_log(dep_id, lines)})


@app.delete("/api/deployments/<dep_id>")
def api_delete(dep_id):
    dep = store.get(dep_id)
    if dep is None or dep["status"] == "deleted":
        return jsonify({"error": "Déploiement inconnu."}), 404
    if deployer.is_busy(dep_id) or dep["status"] in {"pending", "provisioning", "destroying"}:
        return jsonify({"error": "Déploiement en cours : réessayez une fois terminé."}), 409
    deployer.destroy_async(dep_id)
    return jsonify({"id": dep_id, "status": "destroying"}), 202


def main():
    try:
        cfg.require_runtime()
    except ConfigError as exc:
        print(f"Configuration incomplète : {exc}", file=sys.stderr)
        print("Renseignez le .env (voir README).", file=sys.stderr)
        return 2
    cfg.data_dir.mkdir(parents=True, exist_ok=True)
    print(f"PaaS Proxmox — {cfg.endpoint} (noeud {cfg.node}) — http://{cfg.host}:{cfg.port}")
    state = preflight(cfg)
    print("==> Vérification du nœud Proxmox")
    for item in state["checks"]:
        mark = "ok" if item["ok"] else "ÉCHEC"
        print(f"    [{mark}] {item['label']} — {item['detail']}", flush=True)
    if not state["ok"]:
        print(
            "    Les déploiements seront refusés tant que ces points ne sont pas corrigés.",
            file=sys.stderr,
        )
    app.run(host=cfg.host, port=cfg.port, debug=False, threaded=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
