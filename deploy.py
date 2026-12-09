"""Application d'un déploiement : Terraform init/apply/destroy."""
import json
import os
import shlex
import shutil
import subprocess
import threading
import time
from pathlib import Path

INIT_TIMEOUT = 600
APPLY_TIMEOUT = 1800
DESTROY_TIMEOUT = 900


class TerraformError(RuntimeError):
    pass


class Deployer:
    def __init__(self, cfg, store):
        self.cfg = cfg
        self.store = store
        self.threads = {}
        self.guards = {}
        self.lock = threading.Lock()

    def workdir(self, dep_id):
        return self.cfg.data_dir / "deployments" / dep_id

    def logfile(self, dep_id):
        return self.workdir(dep_id) / "deploy.log"

    def read_log(self, dep_id, lines=200):
        path = self.logfile(dep_id)
        if not path.is_file():
            return ""
        text = path.read_text(encoding="utf-8", errors="replace").splitlines()
        return "\n".join(text[-lines:])

    def log(self, dep_id, message):
        path = self.logfile(dep_id)
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a", encoding="utf-8") as handle:
            handle.write(f"[{time.strftime('%H:%M:%S')}] {message}\n")

    def guard(self, dep_id):
        with self.lock:
            return self.guards.setdefault(dep_id, threading.Lock())

    def spawn(self, dep_id, target):
        thread = threading.Thread(target=target, args=(dep_id,), daemon=True, name=f"dep-{dep_id}")
        with self.lock:
            self.threads[dep_id] = thread
        thread.start()

    def start(self, dep_id):
        self.spawn(dep_id, self.deploy)

    def destroy_async(self, dep_id):
        self.spawn(dep_id, self.destroy)

    def is_busy(self, dep_id):
        thread = self.threads.get(dep_id)
        return bool(thread and thread.is_alive())

    def prepare(self, dep):
        workdir = self.workdir(dep["id"])
        template = self.cfg.templates_dir / dep["machine_type"]
        if not template.is_dir():
            raise TerraformError(f"template Terraform introuvable : {template}")
        workdir.mkdir(parents=True, exist_ok=True)
        for item in template.glob("*.tf"):
            shutil.copy2(item, workdir / item.name)

        variables = {
            "proxmox_endpoint": self.cfg.endpoint,
            "proxmox_insecure": self.cfg.insecure,
            "node_name": self.cfg.node,
            "bridge": self.cfg.bridge,
            "ip_address": dep["ip"],
            "cidr": self.cfg.cidr,
            "gateway": self.cfg.gateway,
            "dns": self.cfg.dns,
            "cores": dep["cores"],
            "memory": dep["memory"],
            "disk_size": dep["disk"],
            "app_name": dep["name"],
            "vm_name": f"paas-{dep['name']}",
            "ssh_public_key": Path(self.cfg.ssh_public_key).expanduser().read_text(encoding="utf-8").strip(),
            "ssh_private_key": str(Path(self.cfg.ssh_private_key).expanduser().resolve()),
            "scripts_dir": str(self.cfg.scripts_dir.resolve()),
            "framework": dep["framework"],
            "repo_url": dep["repo"],
            "branch": dep["branch"],
        }
        # Chaque modèle ne déclare que ses propres variables : en passer une
        # seule non déclarée ferait apparaître un avertissement dans le journal.
        if dep["machine_type"] == "vm":
            variables["template_vm_id"] = self.cfg.vm_template_id
            variables["storage"] = self.cfg.storage
            variables["ssh_user"] = self.cfg.ssh_user
        else:
            variables["template_file_id"] = self.cfg.lxc_template
            variables["lxc_storage"] = self.cfg.lxc_storage
            variables["lxc_nesting"] = self.cfg.lxc_nesting

        (workdir / "terraform.tfvars.json").write_text(
            json.dumps(variables, indent=2, ensure_ascii=False), encoding="utf-8"
        )
        return workdir

    def terraform_env(self):
        env = os.environ.copy()
        env["TF_IN_AUTOMATION"] = "1"
        env["TF_INPUT"] = "0"
        env["TF_VAR_proxmox_api_token"] = self.cfg.api_token
        cache = self.cfg.data_dir / "tf-plugin-cache"
        cache.mkdir(parents=True, exist_ok=True)
        env["TF_PLUGIN_CACHE_DIR"] = str(cache)
        return env

    def run(self, dep_id, args, timeout):
        workdir = self.workdir(dep_id)
        self.log(dep_id, f"$ terraform {' '.join(args)}")
        binary = self.cfg.terraform_bin.strip()
        if os.path.isfile(binary):
            command = [binary] + list(args)
        else:
            # posix=False : sinon les antislashs des chemins Windows disparaissent.
            parts = shlex.split(binary, posix=(os.name != "nt"))
            command = [part.strip("\"'") for part in parts] + list(args)
        process = subprocess.Popen(
            command,
            cwd=workdir,
            env=self.terraform_env(),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            encoding="utf-8",
            errors="replace",
            bufsize=1,
        )
        started = time.time()
        tail = []
        for line in process.stdout:
            text = line.rstrip()
            self.log(dep_id, text)
            if text.strip():
                tail = (tail + [text.strip()])[-5:]
            if time.time() - started > timeout:
                process.kill()
                raise TerraformError(f"terraform {args[0]} : délai dépassé ({timeout} s)")
        code = process.wait()
        if code != 0:
            raise TerraformError(
                f"terraform {args[0]} a échoué (code {code}) : " + " | ".join(tail[-3:])
            )

    def deploy(self, dep_id):
        with self.guard(dep_id):
            dep = self.store.get(dep_id)
            if dep is None:
                return
            try:
                self.store.update(dep_id, status="provisioning", error="")
                self.prepare(dep)
                self.log(
                    dep_id,
                    f"Déploiement de {dep['name']} ({dep['machine_type']}, {dep['framework']}) "
                    f"sur {self.cfg.node} — IP {dep['ip']}",
                )
                self.run(dep_id, ["init", "-input=false", "-no-color"], INIT_TIMEOUT)
                self.run(dep_id, ["apply", "-auto-approve", "-input=false", "-no-color"], APPLY_TIMEOUT)
                self.store.update(dep_id, status="online", url=f"http://{dep['ip']}")
                self.log(dep_id, f"Application en ligne : http://{dep['ip']}")
            except Exception as exc:
                message = str(exc) or exc.__class__.__name__
                self.log(dep_id, f"ÉCHEC : {message}")
                self.store.update(dep_id, status="failed", error=message)

    def destroy(self, dep_id):
        with self.guard(dep_id):
            dep = self.store.get(dep_id)
            if dep is None:
                return
            try:
                self.store.update(dep_id, status="destroying")
                if (self.workdir(dep_id) / "terraform.tfstate").is_file():
                    self.log(dep_id, "Destruction de l'infrastructure…")
                    self.run(dep_id, ["destroy", "-auto-approve", "-input=false", "-no-color"], DESTROY_TIMEOUT)
                else:
                    self.log(dep_id, "Aucune infrastructure créée : rien à détruire.")
                shutil.rmtree(self.workdir(dep_id) / ".terraform", ignore_errors=True)
                self.store.update(dep_id, status="deleted", ip="", url="", error="")
                self.log(dep_id, "Machine détruite, adresse IP libérée.")
            except Exception as exc:
                message = str(exc) or exc.__class__.__name__
                self.log(dep_id, f"ÉCHEC de la destruction : {message}")
                self.store.update(dep_id, status="failed", error=message)
